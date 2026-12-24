#+build-project-name !product
// Layer: program -- the HTML reader's T3 modes:
//
//   htmlshadowtest  the shadow Document: built without type resolution, revision
//                   and epoch carried, a freed shadow's address reused without a
//                   cache hit, images owned by the tab (no decode across swaps), and
//                   the one free site (close, reload, type change).
//   htmlsynctest    editor <-> preview through the source map, the double-click
//                   sync, and the capped line start on a 100 MB one-line page.
//   htmlreadertest  the shadow as the preview draws it: per block its kind, text and
//                   run styles against a hand-checked expectation (H1, H2, H3, H9
//                   among them), H4's fence state past the resync window, and the
//                   pane geometry of tab and shadow.
//   htmlfuzztest    (T4) generated documents against the converter's intent stream.
//   htmllinktest    (T5) links and anchors resolved in md_block_links (H5), the
//                   anchor scroll, and the read-only task toggle (H7).
//   htmlimagetest   (T5) images through H6: the image door, data: bytes jobs, the
//                   reader's formats, the tiny-image drop, nothing remote fetched.
//
// The reader ships (T9, v0.134.0): FILE_TYPES[.Html].reader is .Html in the
// product table, and every mode checks that first. Built dark until T9, each mode
// turned the reader on for itself; ht_reader_on still puts the row's value back at
// the end, so a mode that takes the reader OFF to test that side cannot leak it.
// The table is a mutable global; langs_write_row writes only the rows of language
// definitions, and Html is not one, and writes no `reader` field in any row.
//
// The dispatch arms are in test_modes.odin (modeguardtest and the sweep read them there).
package main

import "core:encoding/base64"
import "core:fmt"
import "core:math/rand"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:time"
import "core:unicode"
import "core:unicode/utf8"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	ht_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	// The reader as the product ships it. Returns the row's value to put back.
	ht_reader_on :: proc(bad: ^int) -> Reader_Kind {
		was := FILE_TYPES[.Html].reader
		ht_chk(bad, was == .Html, fmt.tprintf("the product ships the reader: FILE_TYPES[.Html].reader is %v", was))
		FILE_TYPES[.Html].reader = .Html
		return was
	}

	// A heap tab over `src`, built in place (no Document by value).
	ht_tab :: proc(src, path: string) -> ^Document {
		d := new(Document)
		doc_from_content_into(d, transmute([]u8)strings.clone(src), path, .UTF8)
		return d
	}

	ht_tab_close :: proc(d: ^Document) {
		doc_close(d)
		free(d)
	}

	// A hand-made converter result: the shadow text `md` and its map. For the cases
	// that need a shadow text the converter never writes (an image by a plain path
	// rather than an `nwt:N` token), or a map over a source it never read.
	@(private = "file")
	ht_out :: proc(md: string, pairs: []base.Html_Map = nil) -> ^base.Html_Out {
		o := new(base.Html_Out)
		append(&o.md, md)
		if len(pairs) == 0 {append(&o.smap, base.Html_Map{0, 0})} else {append(&o.smap, ..pairs)}
		return o
	}

	@(private = "file")
	ht_dir :: proc(name: string) -> string {
		dir := fmt.aprintf("%s\\newtpad-%s-%d", os.get_env("TEMP", context.temp_allocator), name, time.tick_now()._nsec % 1000000007)
		os.make_directory(dir)
		return dir
	}

	ht_settle :: proc(gfx: ^plat.Gfx) -> bool {
		trust_settle_for_test() // a picture on a share waits on its zone answer
		start := time.tick_now()
		for md_images_pending() {
			md_images_merge(gfx)
			if time.duration_seconds(time.tick_since(start)) > 5 {return false}
			time.sleep(2 * time.Millisecond)
		}
		md_images_merge(gfx)
		return true
	}

	// --- htmlshadowtest -------------------------------------------------------------

	html_shadow_test_run :: proc() -> int {
		bad := 0
		was := ht_reader_on(&bad)
		defer FILE_TYPES[.Html].reader = was
		h: Headless_Gpu
		if !headless_gpu_init(&h, 1000, 700, "htmlshadowtest") {
			ht_chk(&bad, false, "an offscreen device came up")
			return bad
		}
		defer headless_gpu_destroy(&h)
		dir := ht_dir("htmlshadowtest")
		defer delete(dir)
		at :: proc(dir, name: string) -> string {return fmt.tprintf("%s\\%s", dir, name)}
		// The image worker opens nothing outside this folder for the whole mode.
		md_img_test_root = strings.concatenate({dir, "\\"})
		defer {delete(md_img_test_root);md_img_test_root = ""}
		built0, freed0 := html_shadow_built, html_shadow_freed

		fmt.println("-- the constructor: Markdown, the tab's path, no type resolution --")
		{
			tab := ht_tab("<title>T</title><h1>Title</h1><p>Some <b>bold</b> text.</p>", at(dir, "page.html"))
			defer ht_tab_close(tab)
			ht_chk(&bad, doc_file_type(tab) == .Html && doc_reader(tab) == .Html, fmt.tprintf("the tab is Html with the Html reader (%v, %v)", doc_file_type(tab), doc_reader(tab)))
			n0 := doc_type_resolve_count
			ok := html_view_build_sync(tab)
			s := tab.html.shadow if tab.html != nil else nil
			ht_chk(&bad, ok && s != nil, "a shadow is built")
			if s != nil {
				ht_chk(&bad, doc_type_resolve_count == n0, fmt.tprintf("the constructor resolves no type (doc_type_resolve called %d times)", doc_type_resolve_count - n0))
				ht_chk(&bad, doc_file_type(s) == .Markdown && s.type_src == .Default, fmt.tprintf("the shadow is Markdown by default, not by its .html path (%v, %v)", doc_file_type(s), s.type_src))
				ht_chk(&bad, s.path == tab.path && raw_data(s.path) != raw_data(tab.path) && s.path_owned, "the shadow has the tab's path, in its own copy")
				ht_chk(&bad, s.html_out != nil && s.html_out.owner == rawptr(tab) && tab.html_out == nil, "html_out is on the shadow only, and names the tab as its owner")
				ht_chk(&bad, md_pdoc(tab) == s && md_pdoc(s) == s, "md_pdoc gives the tab's shadow, and a shadow itself")
				// The tab's message rows (a file deleted by another program) shorten the page too.
				was, mode := tab.note_h, tab.md_mode
				tab.note_h, tab.md_mode = was + 60, .Preview
				s.note_h = was // what a frame before the message left
				_, _, _, bot, _ := md_pane_box(tab, 1000, 700, 0.5)
				s.md_mode = tab.md_mode
				_, _, _, stale, _ := md_pane_box(s, 1000, 700, 0.5)
				ht_chk(&bad, stale != bot, "(the page of a shadow that was not told ends lower)")
				_, _, _, page, _ := md_pane_box(md_pdoc(tab), 1000, 700, 0.5)
				ht_chk(&bad, page == bot, "the page of an HTML file ends above the tab's messages")
				tab.note_h, tab.md_mode = was, mode
				ht_chk(&bad, md_img_owner(s) == rawptr(tab) && md_img_owner(tab) == rawptr(tab), "an image the shadow asks for is owned by the tab")
				ht_chk(&bad, s.idx.th == nil && s.lex_idx.th == nil, "no line index and no lex index run over the shadow")
				ht_chk(&bad, strings.contains(string(s.html_out.md[:]), "# Title"), fmt.tprintf("the shadow's text is the converter's (%q)", string(s.html_out.md[:])))
				ht_chk(&bad, raw_data(s.original) == raw_data(s.html_out.md) && !s.owned_orig, "the shadow's original IS html_out.md, owned by the Html_Out")
			}
		}

		fmt.println("-- revision and epoch across swaps; a reused address hits no cache --")
		{
			tab := ht_tab("<p>see the note</p>", at(dir, "aba.html"))
			defer ht_tab_close(tab)
			// A new shadow is allocated before the old one is freed (html_view_swap), so
			// the next shadow cannot land at the address just freed; the one after can.
			// Each round leaves both caches keyed on the current shadow, as a lookup
			// would, then swaps twice and asks whether a shadow at that address hits.
			html_view_build_sync(tab)
			reused, rise_bad, hit_bad, count_bad := 0, 0, 0, 0
			prev_rev, prev_ep, prev_gen := tab.html.shadow.revision, tab.html.shadow.offset_epoch, tab.html.gen
			for _ in 0 ..< 10 {
				primed := tab.html.shadow
				_, _ = md_cont_fn_number(primed, "x")
				_, _, _ = md_wiki_abs(primed, "Note")
				for _ in 0 ..< 2 {
					b, f := html_shadow_built, html_shadow_freed
					html_view_build_sync(tab)
					s := tab.html.shadow
					if html_shadow_built != b + 1 || html_shadow_freed != f + 1 {count_bad += 1}
					if s.revision <= prev_rev || s.offset_epoch <= prev_ep || tab.html.gen <= prev_gen {rise_bad += 1}
					prev_rev, prev_ep, prev_gen = s.revision, s.offset_epoch, tab.html.gen
					if s == primed {
						reused += 1
						fn, wiki := md_caches_would_hit_for_test(s)
						if fn || wiki {hit_bad += 1}
					}
				}
			}
			ht_chk(&bad, count_bad == 0, fmt.tprintf("each swap builds one shadow and frees the one before (%d wrong)", count_bad))
			ht_chk(&bad, rise_bad == 0, fmt.tprintf("revision, offset_epoch and gen rise at every swap (%d wrong)", rise_bad))
			ht_chk(&bad, reused > 0, fmt.tprintf("a primed shadow's address came back %d times in 10 rounds (else the next line proves nothing)", reused))
			ht_chk(&bad, hit_bad == 0, fmt.tprintf("a new shadow at a freed shadow's address hits neither g_md_fn nor md_wiki_cache (%d hits)", hit_bad))
		}

		fmt.println("-- images belong to the tab: ten swaps, no new decode --")
		{
			PNG := #load("../../tools/obsidian-ref/fixtures/img-small.png", []u8)
			_ = os.write_entire_file(at(dir, "pic.png"), PNG)
			defer os.remove(at(dir, "pic.png"))
			// The reader's key for the file (H6 asks with the reader's formats).
			abs := strings.clone(md_img_reader_key(at(dir, "pic.png")), context.temp_allocator)
			bytes0 := md_images_bytes()
			m := md_metrics(&h.text, 16)
			tab := ht_tab("<img src=\"pic.png\" alt=\"p\">", at(dir, "img.html"))
			html_view_build_sync(tab)
			_ = md_layout_ensure_for_test(&h.gfx, &h.text, tab.html.shadow, &m, 0, 700)
			ht_chk(&bad, ht_settle(&h.gfx), "the first decode lands")
			e := md_img_peek(abs)
			ht_chk(&bad, e != nil && e.state == .Ready && e.owner == rawptr(tab), fmt.tprintf("the image is Ready and owned by the tab (%v)", e.state if e != nil else Md_Img_State.Missing))
			d0 := sync.atomic_load(&md_img_test_decodes)
			ready := 0
			for _ in 0 ..< 10 {
				html_view_build_sync(tab)
				l := md_layout_ensure_for_test(&h.gfx, &h.text, tab.html.shadow, &m, 0, 700)
				ht_settle(&h.gfx)
				if l.img_key != "" && !l.img_wait {ready += 1}
			}
			d1 := sync.atomic_load(&md_img_test_decodes)
			ht_chk(&bad, d1 == d0, fmt.tprintf("ten swaps decode nothing again (%d new decodes)", d1 - d0))
			ht_chk(&bad, ready == 10, fmt.tprintf("each new shadow lays the image out Ready at once, never waiting (%d of 10)", ready))
			ht_tab_close(tab)
			ht_chk(&bad, md_img_peek(abs) == nil && md_images_bytes() == bytes0, fmt.tprintf("closing the tab forgets its images (bytes %d -> %d)", bytes0, md_images_bytes()))
		}

		fmt.println("-- one free site: a type change, a reload, a close --")
		{
			p := at(dir, "free.html")
			_ = os.write_entire_file(p, transmute([]u8)string("<p>on disk</p>"))
			defer os.remove(p)
			tab := new(Document)
			ok := doc_open_into(tab, p)
			ht_chk(&bad, ok, "the page opens")
			if ok {
				html_view_build_sync(tab)
				s := tab.html.shadow
				gen0 := tab.html.gen
				f := html_shadow_freed
				// The tab is in Split and the frame has synced: md_sync_top is a
				// SHADOW offset. Freeing the reader must not leave it for the tab.
				tab.md_mode = .Split
				tab.top, tab.md_sync_top = 0, 5
				doc_type_set(tab, .Plain, .User)
				ht_chk(&bad, tab.html == nil && html_shadow_freed == f + 1, "a type change away from Html frees the reader (doc.html nil, one shadow freed)")
				ht_chk(&bad, tab.md_sync_top == -1, fmt.tprintf("...and resets md_sync_top, so the next frame re-derives the preview's top (%d)", tab.md_sync_top))
				doc_type_set(tab, .Html, .User)
				html_view_build_sync(tab)
				s2 := tab.html.shadow
				// A Preview_Target taken before the free carries gen0: a new reader
				// must never reuse it, or the target would validate against it.
				ht_chk(&bad, s2 != nil && tab.html.gen > gen0, fmt.tprintf("a new reader after it never reuses a gen (%d after %d)", tab.html.gen, gen0))
				_ = s
				f = html_shadow_freed
				rok := doc_reload(tab)
				ht_chk(&bad, rok && tab.html == nil && html_shadow_freed == f + 1, fmt.tprintf("a reload frees the reader through doc_close (reloaded %v, html %p)", rok, tab.html))
				html_view_build_sync(tab)
				f = html_shadow_freed
				doc_close(tab)
				ht_chk(&bad, tab.html == nil && html_shadow_freed == f + 1, "a close frees the reader: doc.html is nil, one shadow freed")
			}
			free(tab)
		}
		ht_chk(&bad, html_shadow_built - built0 == html_shadow_freed - freed0, fmt.tprintf("every shadow built was freed once (%d built, %d freed)", html_shadow_built - built0, html_shadow_freed - freed0))
		os.remove(dir)
		return bad
	}

	// --- htmlsynctest ---------------------------------------------------------------

	@(private = "file")
	Ht_Count :: struct {
		bytes: []u8,
		n:     int,
	}

	@(private = "file")
	ht_count_read :: proc(impl: rawptr, off: int, dst: []u8, stream: bool) -> int {
		c := (^Ht_Count)(impl)
		n := copy(dst, c.bytes[off:])
		c.n += n
		return n
	}

	html_sync_test_run :: proc() -> int {
		bad := 0
		was := ht_reader_on(&bad)
		defer FILE_TYPES[.Html].reader = was
		W, H :: 1200, 800
		h: Headless_Gpu
		if !headless_gpu_init(&h, W, H, "htmlsynctest") {
			ht_chk(&bad, false, "an offscreen device came up")
			return bad
		}
		defer headless_gpu_destroy(&h)
		px := f32(16)
		SPLIT :: f32(0.5)
		rows := 10

		fmt.println("-- editor <-> preview through the source map --")
		{
			sb := strings.builder_make(context.temp_allocator)
			LONG :: "with enough words in it that each paragraph is longer than the converter's map gap, so every block of this page has a pair of its own in the source map and a sync lands on it exactly, never on an earlier block that shares a pair with it; the point of the fixture is the routing, not the map's coarseness"
			for k in 0 ..< 40 {fmt.sbprintf(&sb, "<p>paragraph %d %s</p>\n", k, LONG)}
			strings.write_string(&sb, "<h2>Target</h2>\n")
			for k in 0 ..< 40 {fmt.sbprintf(&sb, "<p>after %d %s</p>\n", k, LONG)}
			src := strings.to_string(sb)
			tab := ht_tab(src, "C:\\nowhere\\sync.html")
			defer ht_tab_close(tab)
			tab.md_mode = .Split
			html_view_build_sync(tab)
			s := tab.html.shadow
			md := string(s.html_out.md[:])
			h_src := strings.index(src, "<h2>")
			h_md := strings.index(md, "## Target")
			ht_chk(&bad, h_src > 0 && h_md > 0, "fixture: the heading is in both texts")
			// The heading's own pair is at its `<`: the line holding the heading
			// starts with its tag, so the editor's top line maps to the heading's
			// block and not to the paragraph before it.
			p_src := -1
			for m in s.html_out.smap {if int(m.md) == h_md {p_src = int(m.src);break}}
			ht_chk(&bad, p_src == h_src, fmt.tprintf("the heading's block has its own pair at its tag's `<` (source %d, want %d)", p_src, h_src))
			ht_chk(&bad, md_sync_to_preview(tab, h_src) == h_md, fmt.tprintf("editor -> preview: the heading's line start maps to its block (%d, want %d)", md_sync_to_preview(tab, h_src), h_md))
			ht_chk(&bad, md_sync_to_preview(tab, h_src + 8) == h_md, "...and a byte inside it to the same block")
			ht_chk(&bad, md_sync_to_preview(tab, h_src - 1) < h_md, "...and the byte before the line to the block before")
			e_src, e_html := md_sync_to_editor(tab, h_md)
			ht_chk(&bad, e_html && e_src == h_src, fmt.tprintf("preview -> editor: the block maps back to the heading's line (%d, want %d)", e_src, h_src))
			plain := ht_tab("# x\n", "C:\\nowhere\\plain.md")
			defer ht_tab_close(plain)
			q_src, q_html := md_sync_to_editor(plain, 2)
			ht_chk(&bad, !q_html && q_src == 2 && md_sync_to_preview(plain, 3) == 3 && md_pdoc(plain) == plain, "a Markdown document: both syncs are the identity, md_pdoc is the document")

			c, cok := md_scroll_ctx(&h.gfx, &h.text, md_pdoc(tab), px, W, H, SPLIT)
			ht_chk(&bad, cok && c.doc == s, "the scroll context is over the shadow")
			if cok {
				a := md_anchor_from_top(&c, md_sync_to_preview(tab, h_src))
				ht_chk(&bad, a.block == h_md, fmt.tprintf("the frame's sync anchors the preview on the heading's block (%d)", a.block))
				tab.top, tab.md_sync_top = 0, 0
				md_preview_scroll(tab, &c, &h.text, a, rows)
				ht_chk(&bad, s.md_top.block == h_md && tab.top == h_src && tab.md_sync_top == tab.top, fmt.tprintf("a preview scroll puts the anchor on the shadow and the editor on the heading's line (top %d, want %d)", tab.top, h_src))
				// The double-click sync: the block at the top of the preview pane.
				tab.top, tab.md_sync_top = 0, 0
				x0, x1, ytop, _, _ := md_pane_box(tab, W, H, SPLIT)
				ed_right := doc_editor_right(tab, W, SPLIT)
				my := ytop + 4
				blk, bok := md_block_at_y(&c, s.md_top, my)
				ht_chk(&bad, bok && blk == h_md, fmt.tprintf("fixture: the heading is the block under the press (%d)", blk))
				hit := md_split_click_sync(tab, &h.text, &c, true, 2, ed_right, (x0 + x1) * 0.5, my, rows)
				ht_chk(&bad, hit && tab.top == h_src, fmt.tprintf("a double click on the preview's block moves the editor to its source line (top %d, want %d)", tab.top, h_src))
			}
		}

		fmt.println("-- a 100 MB one-line page: the sync reads at most RENDER_LINE_CAP --")
		{
			N :: 100 * 1024 * 1024
			big := make([]u8, N)
			defer delete(big)
			for i in 0 ..< N {big[i] = 'a' + u8(i % 23)}
			cnt := Ht_Count{bytes = big}
			tab := new(Document)
			doc_new_into(tab)
			base.pt_destroy(&tab.pt)
			tab.pt = base.pt_init_src(base.Source{impl = &cnt, read = ht_count_read, len = N})
			tab.kind = .Text
			tab.md_mode = .Split
			tab.view_cols = 70 // what a frame sets: Split wraps, and wraps at the pane's width
			// A shadow over a source it never read: block k is at source k * 1 MB.
			msb := strings.builder_make(context.temp_allocator)
			pairs := make([dynamic]base.Html_Map, context.temp_allocator)
			for k in 0 ..< 100 {
				append(&pairs, base.Html_Map{src = u32(k * 1024 * 1024), md = u32(strings.builder_len(msb))})
				fmt.sbprintf(&msb, "block %d\n\n", k)
			}
			md := strings.to_string(msb)
			html_view_swap(tab, ht_out(md, pairs[:]), {rev = tab.revision})
			s := tab.html.shadow
			blk := strings.index(md, "block 50")
			c, cok := md_scroll_ctx(&h.gfx, &h.text, md_pdoc(tab), px, W, H, SPLIT)
			if cok {
				a := md_anchor_from_top(&c, blk)
				cnt.n = 0
				src, _ := md_sync_to_editor(tab, a.block)
				n_sync := cnt.n
				ht_chk(&bad, n_sync <= RENDER_LINE_CAP, fmt.tprintf("preview -> editor reads %d bytes of source (cap %d)", n_sync, RENDER_LINE_CAP))
				ht_chk(&bad, a.block == blk && src == 50 * 1024 * 1024 - RENDER_LINE_CAP, fmt.tprintf("...and, with no newline in reach, the top is the capped floor (block %d of %d, top %d)", a.block, blk, src))
				cnt.n = 0
				// doc_max_top is the editor's own clamp, not a sync site: on a wrapped one-line
				// page it walks rows forward from WRAP_START_CAP before the end (today's code,
				// any 100 MB line in Split). Measured alone and taken off, so what is checked
				// is what the sync itself reads.
				_ = doc_max_top(tab, &h.text, rows)
				dmt := cnt.n
				fmt.printfln("       (doc_max_top alone reads %d bytes)", dmt)
				cnt.n = 0
				md_preview_scroll(tab, &c, &h.text, md_scroll_px(&c, s.md_top, 3 * md_wheel_px(&c)), rows)
				ht_chk(&bad, cnt.n - dmt <= RENDER_LINE_CAP, fmt.tprintf("a wheel tick in the preview: the sync reads %d bytes of source", cnt.n - dmt))
				cnt.n = 0
				x0, x1, ytop, _, _ := md_pane_box(tab, W, H, SPLIT)
				tab.top, tab.md_sync_top = 0, 0
				_ = md_split_click_sync(tab, &h.text, &c, true, 2, doc_editor_right(tab, W, SPLIT), (x0 + x1) * 0.5, ytop + 4, rows)
				ht_chk(&bad, cnt.n - dmt <= RENDER_LINE_CAP, fmt.tprintf("a double-click sync reads %d bytes of source", cnt.n - dmt))
			} else {
				ht_chk(&bad, false, "the scroll context over the big shadow")
			}
			html_view_free(tab)
			base.pt_destroy(&tab.pt)
			tab.pt = {}
			free(tab)
		}
		return bad
	}

	// --- htmlreadertest -------------------------------------------------------------

	// One block as the test reads it: its kind (and heading level), then each run's
	// text with the style bits that mean something to a reader in braces, runs
	// separated by `^` (not `|`, which a table cell may hold). Blank blocks are
	// left out; Ext (a link's icon) and Label are decoration.
	@(private = "file")
	ht_dump :: proc(h: ^Headless_Gpu, d: ^Document) -> string {
		dump := md_dump_for_test(&h.gfx, &h.text, d, 16, 40, 960, 40, 100_000)
		sb := strings.builder_make(context.temp_allocator)
		LETTERS := [Md_Style]u8 {
			.Bold      = 'B',
			.Italic    = 'I',
			.Code      = 'C',
			.Link      = 'L',
			.Strike    = 'S',
			.Highlight = 'M',
			.Tag       = 'T',
			.Sup       = 'F',
			.Wiki      = 'W',
			.Under     = 'U',
			.Kbd       = 'K',
			.Sub       = 'b',
			.Math      = '$',
			.Ext       = 0,
			.HSup      = 'p',
			.Label     = 0,
			.Pill      = 0,
			.Allow     = 'A',
		}
		for b in dump.blocks {
			if b.kind == .Blank {continue}
			fmt.sbprintf(&sb, "%v", b.kind)
			if b.kind == .Heading {fmt.sbprintf(&sb, "%d", b.level)}
			if b.bullet != "" {fmt.sbprintf(&sb, "[%s]", b.bullet)}
			strings.write_string(&sb, ":")
			for r, i in b.runs {
				if i > 0 {strings.write_string(&sb, "^")}
				strings.write_string(&sb, r.text)
				st := ""
				for s in Md_Style {
					if s in r.style && LETTERS[s] != 0 {st = strings.concatenate({st, string([]u8{LETTERS[s]})}, context.temp_allocator)}
				}
				if st != "" {fmt.sbprintf(&sb, "{{%s}}", st)}
			}
			strings.write_string(&sb, "\n")
		}
		return strings.to_string(sb)
	}

	@(private = "file")
	Ht_Fixture :: struct {
		name, html, want: string,
	}

	html_reader_test_run :: proc() -> int {
		bad := 0
		was := ht_reader_on(&bad)
		defer FILE_TYPES[.Html].reader = was
		h: Headless_Gpu
		if !headless_gpu_init(&h, 1000, 800, "htmlreadertest") {
			ht_chk(&bad, false, "an offscreen device came up")
			return bad
		}
		defer headless_gpu_destroy(&h)
		saved_theme, saved_scale, saved_col := g_theme, UI_SCALE, g_md_column
		g_theme, UI_SCALE, g_md_column = theme_dark(), 1, .Full
		defer {g_theme, UI_SCALE, g_md_column = saved_theme, saved_scale, saved_col}

		fmt.println("-- fixtures: per block, kind, text and run styles --")
		for f in HT_FIXTURES {
			tab := ht_tab(f.html, "C:\\nowhere\\fixture.html")
			tab.md_mode = .Preview
			html_view_build_sync(tab)
			got := ht_dump(&h, md_pdoc(tab))
			ok := got == f.want
			ht_chk(&bad, ok, f.name)
			if !ok {
				fmt.printfln("       shadow: %q", string(tab.html.shadow.html_out.md[:]))
				fmt.printfln("       got:    %q", got)
				fmt.printfln("       want:   %q", f.want)
			}
			ht_tab_close(tab)
		}

		// The project notes: a page packed into a script shows one notice
		// on top, and no page in tests/html that is not packed shows it. Sabotage:
		// never set script_packed in html_to_md.
		fmt.println("-- tests/html: a page packed into a script starts with its notice; no other page does --")
		{
			Page :: struct {
				name:   string,
				html:   []u8,
				packed: bool,
			}
			pages := []Page {
				{"script-packed.html", #load("../../tests/html/script-packed.html", []u8), true},
				{"scripted-only.html", #load("../../tests/html/scripted-only.html", []u8), false},
				{"article-divsoup.html", #load("../../tests/html/article-divsoup.html", []u8), false},
				{"docs-reference.html", #load("../../tests/html/docs-reference.html", []u8), false},
				{"email-layout.html", #load("../../tests/html/email-layout.html", []u8), false},
				{"list-blocks.html", #load("../../tests/html/list-blocks.html", []u8), false},
				{"minified-oneline.html", #load("../../tests/html/minified-oneline.html", []u8), false},
				{"table-in-list.html", #load("../../tests/html/table-in-list.html", []u8), false},
			}
			for pg in pages {
				tab := ht_tab(string(pg.html), "C:\\nowhere\\page.html")
				tab.md_mode = .Preview
				html_view_build_sync(tab)
				got := ht_dump(&h, md_pdoc(tab))
				first := got[:max(0, strings.index_byte(got, '\n'))]
				o := tab.html.shadow.html_out
				ok := o.script_packed == pg.packed && strings.has_prefix(first, "Para:This page keeps its text inside scripts") == pg.packed
				ht_chk(&bad, ok, fmt.tprintf("%s: packed %v, want %v; first block %q", pg.name, o.script_packed, pg.packed, first))
				if pg.packed {
					ht_chk(&bad, strings.contains(got, "\nHeading1:Bundled Page\n") && strings.contains(got, "This page requires JavaScript to display.") && strings.count(got, "keeps its text") == 1, "...then the title and the page's own fallback text, and the notice once")
				}
				ht_tab_close(tab)
			}
		}

		fmt.println("-- H4: the fence state past the resync window comes from the converter --")
		{
			sb := strings.builder_make(context.temp_allocator)
			strings.write_string(&sb, "<p>before</p><pre class=\"language-python\">")
			for k in 0 ..< 4000 {fmt.sbprintf(&sb, "line %d of the code block\n", k)}
			strings.write_string(&sb, "</pre><p>after</p>")
			tab := ht_tab(strings.to_string(sb), "C:\\nowhere\\fence.html")
			defer ht_tab_close(tab)
			tab.md_mode = .Preview
			html_view_build_sync(tab)
			s := tab.html.shadow
			md := string(s.html_out.md[:])
			deep := strings.index(md, "line 3900 ")
			after := strings.index(md, "after")
			ht_chk(&bad, deep > LEX_RESYNC_WINDOW && after > deep, fmt.tprintf("fixture: a line %d bytes into the shadow, past the %d-byte window", deep, LEX_RESYNC_WINDOW))
			f, lex := md_fence_seed(s, deep)
			ht_chk(&bad, f.ch == '`' && f.n >= 3 && lex != nil, fmt.tprintf("deep inside the fence: in a ``` fence with python's lexer (%v, lexer %v)", f, lex != nil))
			ht_chk(&bad, md_fence_known(s, deep), "...and the state is known, not a guess")
			fa, _ := md_fence_seed(s, after)
			ht_chk(&bad, fa.n == 0, "after the fence: outside it")
			fo, _ := md_fence_seed(s, strings.index(md, "```"))
			ht_chk(&bad, fo.n == 0, "on the opener line: outside it (the walk reads the opener)")
		}

		fmt.println("-- the pane: tab and shadow have one box, the frame Ctrl+M changes the mode included --")
		{
			tab := ht_tab("<h1>a</h1><p>b</p>", "C:\\nowhere\\pane.html")
			defer ht_tab_close(tab)
			html_view_build_sync(tab)
			s := tab.html.shadow
			sizes := [3][2]f32{{1000, 700}, {1600, 1000}, {640, 480}}
			mism := 0
			for sz in sizes {
				for mode in ([]Md_Mode{.Preview, .Split}) {
					tab.md_mode = mode
					a0, a1, a2, a3, aok := md_pane_box(tab, sz[0], sz[1], 0.5)
					b0, b1, b2, b3, bok := md_pane_box(md_pdoc(tab), sz[0], sz[1], 0.5)
					if a0 != b0 || a1 != b1 || a2 != b2 || a3 != b3 || aok != bok || !aok {mism += 1}
				}
			}
			ht_chk(&bad, mism == 0, fmt.tprintf("Read and Split at three sizes: one box (%d differ)", mism))
			// Ctrl+M: the tab's mode moves, and the very next question is asked
			// through md_pdoc, with nothing in between to copy it.
			tab.md_mode = .Off
			_ = md_pdoc(tab)
			tab.md_mode = .Preview
			a0, _, _, _, aok := md_pane_box(tab, 1000, 700, 0.5)
			b0, _, _, _, bok := md_pane_box(md_pdoc(tab), 1000, 700, 0.5)
			ht_chk(&bad, aok && bok && a0 == b0 && s.md_mode == .Preview, fmt.tprintf("the frame Off -> Read: the shadow's pane is the tab's at once (%v %v)", aok, bok))
		}
		return bad
	}

	// --- htmllinktest --------------------------------------------------------------
	//
	// T5, spec, the design, the design. Links: every kind the converter makes resolves to
	// its real target in md_block_links (H5), so the underline, the hand cursor,
	// the Ctrl+click and the context menu read ONE list of hits; a relative path is
	// anchored to the page's folder and found (or not) through the same gate a
	// Markdown link's target is; `..`, a missing file, `javascript:` and
	// `file://host` give no link. Anchors: `#id` scrolls the preview, and in Split
	// the editor, to the element; an unknown id moves nothing. Read-only (H7): the
	// task toggle refuses an HTML tab by its click route and its palette route.

	html_link_test_run :: proc() -> int {
		bad := 0
		was := ht_reader_on(&bad)
		defer FILE_TYPES[.Html].reader = was
		W, H :: f32(1000), f32(800)
		h: Headless_Gpu
		if !headless_gpu_init(&h, i32(W), i32(H), "htmllinktest") {
			ht_chk(&bad, false, "an offscreen device came up")
			return bad
		}
		defer headless_gpu_destroy(&h)
		saved_theme, saved_scale, saved_col := g_theme, UI_SCALE, g_md_column
		g_theme, UI_SCALE, g_md_column = theme_dark(), 1, .Full
		defer {g_theme, UI_SCALE, g_md_column = saved_theme, saved_scale, saved_col}
		px := f32(16)
		rows := 30

		// The page lives in dir\inner; dir\up.html exists, so `../up.html` is refused
		// by the parent-walk rule and not because nothing is there.
		dir := ht_dir("htmllinktest")
		defer delete(dir)
		at :: proc(dir, name: string) -> string {return fmt.tprintf("%s\\%s", dir, name)}
		inner := at(dir, "inner")
		os.make_directory(inner)
		os.make_directory(at(inner, "sub"))
		files := []string{at(dir, "up.html"), at(inner, "page2.html"), at(inner, "photo.jpg"), at(inner, "sub\\a b.md")}
		for f in files {_ = os.write_entire_file(f, transmute([]u8)string("x"))}
		defer {
			for f in files {os.remove(f)}
			os.remove(at(inner, "sub"))
			os.remove(inner)
			os.remove(dir)
		}
		md_img_test_root = strings.concatenate({dir, "\\"})
		defer {delete(md_img_test_root);md_img_test_root = ""}

		fileurl, _ := strings.replace_all(at(inner, "page2.html"), "\\", "/", context.temp_allocator)
		sb := strings.builder_make(context.temp_allocator)
		strings.write_string(&sb, "<h1 id=top>Top</h1>\n")
		strings.write_string(&sb, "<p><a href=\"https://example.com/x\">ext</a> and <a href=\"mailto:a@b.co\">mail</a> and <a href=\"//host.example/p\">schemeless</a></p>\n")
		fmt.sbprintf(&sb, "<p><a href=\"page2.html\">rel</a> and <a href=\"sub/a%%20b.md\">space</a> and <a href=\"photo.jpg\">photo</a> and <a href=\"file:///%s\">abs</a></p>\n", fileurl)
		strings.write_string(&sb, "<p><a href=\"../up.html\">up</a> and <a href=\"missing.html\">gone</a> and <a href=\"javascript:alert(1)\">js</a> and <a href=\"file://host/x.txt\">unc</a></p>\n")
		strings.write_string(&sb, "<p><a href=\"#sec\">jump</a> and <a href=\"#nosuch\">nowhere</a></p>\n")
		for k in 0 ..< 80 {fmt.sbprintf(&sb, "<p>filler paragraph %d, long enough to take a line of its own in the pane</p>\n", k)}
		strings.write_string(&sb, "<h2 id=sec>Section</h2>\n")
		for k in 0 ..< 80 {fmt.sbprintf(&sb, "<p>after paragraph %d, so the heading can reach the top of the pane</p>\n", k)}
		src := strings.to_string(sb)
		tab := ht_tab(src, at(inner, "page.html"))
		defer ht_tab_close(tab)
		tab.md_mode = .Preview
		html_view_build_sync(tab)
		s := tab.html.shadow

		fmt.println("-- links: one resolution, read by the underline and the pointer alike --")
		hits := md_preview_links(&h.gfx, &h.text, md_pdoc(tab), px, W, H, 0.5)
		find :: proc(hits: []Md_Link_Hit, text, anchor: string) -> (Md_Link_Hit, bool) {
			for x in hits {if x.text == text && x.anchor == anchor {return x, true}}
			return {}, false
		}
		Want :: struct {
			label, text, anchor: string,
			kind:                Link_Kind,
			path:                string, // what a Ctrl+click opens: the resolved file
		}
		wants := []Want {
			{"https", "https://example.com/x", "", .URL, ""},
			{"mailto", "mailto:a@b.co", "", .URL, ""},
			{"//host -> https", "https://host.example/p", "", .URL, ""},
			{"relative", "page2.html", "", .Path, at(inner, "page2.html")},
			{"relative, %20 decoded, / -> \\", "sub\\a b.md", "", .Path, at(inner, "sub\\a b.md")},
			{"relative, not a text file (revealed, not run)", "photo.jpg", "", .Path, at(inner, "photo.jpg")},
			{"file:///", at(inner, "page2.html"), "", .Path, at(inner, "page2.html")},
			{"#sec", "#sec", "sec", .URL, ""},
			{"#nosuch (no such id: still a link, the click says so)", "#nosuch", "nosuch", .URL, ""},
		}
		under_bad := 0
		for w in wants {
			x, ok := find(hits, w.text, w.anchor)
			if !ok {
				ht_chk(&bad, false, fmt.tprintf("%s: a link with target %q", w.label, w.text))
				under_bad += 1
				continue
			}
			// The pointer: md_preview_link_at at the center of the drawn rectangle is
			// the hover cursor's and the Ctrl+click's producer.
			r := x.rect
			ptr, pok := md_preview_link_at(&h.gfx, &h.text, md_pdoc(tab), px, W, H, 0.5, r.pos.x + r.size.x * 0.5, r.pos.y + r.size.y * 0.5)
			same := pok && ptr.text == x.text && ptr.anchor == x.anchor && ptr.link == x.link
			if w.anchor != "" {
				ht_chk(&bad, same && x.link.len == 0, fmt.tprintf("%s: an anchor hit (%q), the same under the pointer (%v)", w.label, x.anchor, same))
				continue
			}
			ok2 := same && x.link.kind == w.kind
			msg := ""
			if w.kind == .Path {
				// What a Ctrl+click does: link_follow on the TAB (frame_link_follow is
				// handed the tab): no reveal-instead branch, link_resolve finds the file.
				_, reveal := link_bare_reveal_target(tab, x.text, x.link)
				t, rok := link_resolve(tab, x.text, x.link)
				ok2 = ok2 && !reveal && rok && t.path == w.path
				msg = fmt.tprintf(" -> %q", t.path)
			} else {
				t, rok := link_resolve(tab, x.text, x.link)
				ok2 = ok2 && rok && t.is_url && t.url == w.text
			}
			ht_chk(&bad, ok2, fmt.tprintf("%s: %v link %q%s, the same under the pointer (%v)", w.label, x.link.kind, x.text, msg, same))
		}
		for x in hits {
			if strings.contains(x.text, "up.html") || strings.contains(x.text, "missing") || strings.contains(x.text, "javascript") || strings.contains(x.text, "host/x") {
				ht_chk(&bad, false, fmt.tprintf("no link may be made for %q", x.text))
			}
		}
		ht_chk(&bad, len(hits) == len(wants), fmt.tprintf("`..` (refused), a missing file, javascript: and file://host make no link: %d hits, want %d", len(hits), len(wants)))
		{
			// The same target written as a Markdown link beside the page resolves to
			// the same file: "a click does what a Markdown link does".
			note := ht_tab("[rel](page2.html)\n", at(inner, "note.md"))
			defer ht_tab_close(note)
			note.md_mode = .Preview
			mh := md_preview_links(&h.gfx, &h.text, note, px, W, H, 0.5)
			x, xok := find(hits, "page2.html", "")
			mt: Link_Target
			mok := false
			if len(mh) == 1 {mt, mok = link_resolve(note, mh[0].text, mh[0].link)}
			ht_t, hok := link_resolve(tab, x.text, x.link)
			ht_chk(&bad, len(mh) == 1 && mok && xok && hok && mt.path == ht_t.path, fmt.tprintf("the HTML link and the Markdown link to page2.html open one file (%q, %q)", mt.path, ht_t.path))
		}

		fmt.println("-- anchors: #id scrolls the preview, and the editor in Split --")
		{
			tab.md_mode = .Split
			tab.top, tab.md_sync_top = 0, 0
			c, cok := md_scroll_ctx(&h.gfx, &h.text, md_pdoc(tab), px, W, H, 0.5)
			off, found := s.html_out.anchors["sec"]
			md := string(s.html_out.md[:])
			ht_chk(&bad, cok && found && strings.has_prefix(md[off:], "## Section"), fmt.tprintf("fixture: the anchor table names the heading's block (%d)", off))
			before := s.md_top
			ok := cok && html_anchor_scroll(tab, &c, &h.text, "sec", rows)
			src_h := strings.index(src, "<h2 id=sec>")
			ht_chk(&bad, ok && s.md_top.block == int(off), fmt.tprintf("#sec puts its block at the preview's top (block %d, want %d; was %d)", s.md_top.block, off, before.block))
			ht_chk(&bad, tab.top == src_h && tab.md_sync_top == tab.top, fmt.tprintf("...and the editor's top on the heading's source line (%d, want %d)", tab.top, src_h))
			now, top := s.md_top, tab.top
			miss := html_anchor_scroll(tab, &c, &h.text, "nosuch", rows)
			ht_chk(&bad, !miss && s.md_top == now && tab.top == top, "an unknown id moves nothing (the click shows a notice)")
			// The anchor hits, with the preview scrolled: still one producer.
			tab.md_mode = .Preview
		}

		fmt.println("-- read-only: the task toggle refuses an HTML tab (H7) --")
		{
			// The HTML SOURCE holds a task-shaped line; the shadow a real task box.
			hsrc := "- [ ] x\n<ul><li><input type=checkbox>task</li></ul>\n"
			a: App
			menu_init(&a.menu)
			d := new(Document)
			doc_from_content_into(d, transmute([]u8)strings.clone(hsrc), at(inner, "tasks.html"), .UTF8)
			d.md_mode = .Split
			app_activate(&a, app_add(&a, d))
			defer app_destroy(&a)
			html_view_build_sync(d)
			t: plat.Text
			bytes_of :: proc(d: ^Document) -> string {
				buf := make([]u8, d.pt.length, context.temp_allocator)
				n := base.pt_read(&d.pt, 0, buf)
				return string(buf[:n])
			}
			// The palette route: the caret's line, in Split.
			d.cursor, d.anchor = 0, 0
			g_md_task_click = -1
			command_dispatch(.Md_Toggle_Task, {}, &a, nil, &t, 10)
			ht_chk(&bad, bytes_of(d) == hsrc, fmt.tprintf("the palette's toggle on the caret's `- [ ]` line of the HTML source writes nothing (%q)", bytes_of(d)))
			// The click route, as if a box had been hit at byte 0.
			g_md_task_click, g_md_task_done = 0, false
			command_dispatch(.Md_Toggle_Task, {}, &a, nil, &t, 10)
			ht_chk(&bad, bytes_of(d) == hsrc, "a click's toggle writes nothing")
			// The shadow's own box is not clickable at all.
			sh := d.html.shadow
			x0, x1, ytop, ybot, _ := md_pane_box(sh, W, H, 0.5)
			dm := Md_Dump{blocks = make([dynamic]Md_Dump_Block, 0, 16, context.temp_allocator)}
			md_pass(&h.gfx, nil, &h.text, sh, px, x0, x1, ytop, ybot, sh.md_top, nil, nil, &dm)
			boxes, hit := 0, false
			for b in dm.blocks {
				if b.kind != .List || !b.task {continue}
				boxes += 1
				_, _, over := md_preview_task_at(&h.gfx, &h.text, sh, px, W, H, 0.5, b.marker[0] + b.marker[2] * 0.5, b.marker[1] + b.marker[3] * 0.5)
				hit = hit || over
			}
			ht_chk(&bad, boxes == 1 && !hit, fmt.tprintf("the shadow draws the task box and gives it no hit (%d boxes, hit %v)", boxes, hit))
			// The control: a Markdown note with the same line IS toggled by the same route.
			m := new(Document)
			doc_from_content_into(m, transmute([]u8)strings.clone("- [ ] x\n"), at(inner, "tasks.md"), .UTF8)
			m.md_mode = .Split
			app_activate(&a, app_add(&a, m))
			m.cursor, m.anchor = 0, 0
			g_md_task_click = -1
			command_dispatch(.Md_Toggle_Task, {}, &a, nil, &t, 10)
			ht_chk(&bad, bytes_of(m) == "- [x] x\n", fmt.tprintf("control: the same palette route toggles a Markdown note (%q)", bytes_of(m)))
		}
		return bad
	}

	// --- htmlimagetest -------------------------------------------------------------
	//
	// T5, spec (H6). Every image the reader shows goes through the existing
	// image door: a local file through md_img_request (plat.path_auto_readable
	// inside it) with the reader's formats, a `data:` payload as a bytes job keyed by
	// its hash, decoded on the worker. Only PNG, JPEG, GIF and WebP by their magic
	// bytes, with the built-in decoder; 2 x 2 px or less is dropped. A remote image
	// is never fetched: it waits for consent (T8 draws the action). The worker reads
	// nothing outside this mode's folder (md_img_test_root counts a foreign key and
	// skips it), so no case here can reach the network even with a door sabotaged.

	// An 8 x 8 grayscale TIFF, uncompressed: a real image WIC decodes, in a
	// container the reader does not allow.
	ht_tiff :: proc() -> []u8 {
		b := make([dynamic]u8, context.temp_allocator)
		le16 :: proc(b: ^[dynamic]u8, v: u16) {append(b, u8(v), u8(v >> 8))}
		le32 :: proc(b: ^[dynamic]u8, v: u32) {append(b, u8(v), u8(v >> 8), u8(v >> 16), u8(v >> 24))}
		append(&b, 'I', 'I', 42, 0)
		le32(&b, 8)
		Ent :: struct {
			tag, typ: u16,
			val:      u32,
		}
		ents := []Ent{{256, 3, 8}, {257, 3, 8}, {258, 3, 8}, {259, 3, 1}, {262, 3, 1}, {273, 4, 0}, {278, 3, 8}, {279, 4, 64}}
		data_at := u32(8 + 2 + len(ents) * 12 + 4)
		le16(&b, u16(len(ents)))
		for e in ents {
			le16(&b, e.tag)
			le16(&b, e.typ)
			le32(&b, 1)
			v := data_at if e.tag == 273 else e.val
			if e.typ == 3 {le16(&b, u16(v));le16(&b, 0)} else {le32(&b, v)}
		}
		le32(&b, 0)
		for i in 0 ..< 64 {append(&b, u8(i * 4))}
		return b[:]
	}

	html_image_test_run :: proc() -> int {
		bad := 0
		was := ht_reader_on(&bad)
		defer FILE_TYPES[.Html].reader = was
		h: Headless_Gpu
		if !headless_gpu_init(&h, 1000, 700, "htmlimagetest") {
			ht_chk(&bad, false, "an offscreen device came up")
			return bad
		}
		defer headless_gpu_destroy(&h)
		saved_theme, saved_scale, saved_col := g_theme, UI_SCALE, g_md_column
		g_theme, UI_SCALE, g_md_column = theme_dark(), 1, .Full
		defer {g_theme, UI_SCALE, g_md_column = saved_theme, saved_scale, saved_col}
		PNG := #load("../../tools/obsidian-ref/fixtures/img-small.png", []u8)
		JPG := #load("../../tools/obsidian-ref/fixtures/img-photo.jpg", []u8)
		GIF1 :: "R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7" // 1 x 1, transparent
		dir := ht_dir("htmlimagetest")
		defer delete(dir)
		at :: proc(dir, name: string) -> string {return fmt.tprintf("%s\\%s", dir, name)}
		_ = os.write_entire_file(at(dir, "pic.png"), PNG)
		_ = os.write_entire_file(at(dir, "photo.jpg"), JPG)
		defer {
			os.remove(at(dir, "pic.png"))
			os.remove(at(dir, "photo.jpg"))
			os.remove(dir)
		}
		md_img_test_root = strings.concatenate({dir, "\\"})
		defer {delete(md_img_test_root);md_img_test_root = ""}
		m := md_metrics(&h.text, 16)

		// One page holding one <img>: its block laid out, the worker settled, laid out
		// again. Returns the second layout, whether the first queued a job, and the
		// file reads and foreign keys the worker counted in between.
		Shot :: struct {
			l:              ^Md_Layout,
			queued:         bool,
			reads, alien:   int,
			md:             string,
		}
		shot :: proc(h: ^Headless_Gpu, m: ^Md_Metrics, tab: ^Document) -> (r: Shot) {
			r0, f0 := sync.atomic_load(&md_img_test_reads), sync.atomic_load(&md_img_test_foreign)
			html_view_build_sync(tab)
			s := tab.html.shadow
			r.md = string(s.html_out.md[:])
			p := max(0, strings.index(r.md, "!["))
			_ = md_layout_ensure_for_test(&h.gfx, &h.text, s, m, p, 700)
			r.queued = md_images_pending()
			ht_settle(&h.gfx)
			r.l = md_layout_ensure_for_test(&h.gfx, &h.text, s, m, p, 700)
			r.reads = sync.atomic_load(&md_img_test_reads) - r0
			r.alien = sync.atomic_load(&md_img_test_foreign) - f0
			return
		}
		page :: proc(dir, body: string) -> ^Document {
			t := ht_tab(body, fmt.tprintf("%s\\page.html", dir))
			t.md_mode = .Preview
			return t
		}
		b64 :: proc(b: []u8) -> string {
			s, _ := base64.encode(b, allocator = context.temp_allocator)
			return s
		}

		fmt.println("-- local images: beside the page, through the door, decoded by the reader's rules --")
		for c in ([]struct {
				src:  string,
				w, h: f32,
			}{{"pic.png", 120, 80}, {"photo.jpg", 0, 0}}) {
			tab := page(dir, fmt.tprintf("<p><img src=\"%s\" alt=\"a\"></p>", c.src))
			r := shot(&h, &m, tab)
			key := md_img_reader_key(at(dir, c.src))
			e := md_img_peek(key)
			ok := r.queued && r.reads == 1 && r.alien == 0 && e != nil && e.state == .Ready && e.owner == rawptr(tab) && r.l.img_key == key && !r.l.embed_msg
			if c.w > 0 {ok = ok && r.l.img_w == c.w && r.l.img_h == c.h}
			ht_chk(&bad, ok, fmt.tprintf("%s: read once, Ready, owned by the tab, keyed apart from Markdown's (%v, %v x %v, key %q)", c.src, e.state if e != nil else Md_Img_State.Missing, r.l.img_w, r.l.img_h, r.l.img_key))
			ht_chk(&bad, md_img_peek(at(dir, c.src)) == nil, fmt.tprintf("%s: no entry under the plain path a Markdown note would use", c.src))
			ht_tab_close(tab)
		}

		// The project notes: `/img/x.png` names the root of the site the page was saved
		// from: the page's folder or the nearest folder above it that holds the file.
		// Sabotage: html_image_path without its walk (the page's folder only): the
		// "two folders up" row fails. Sabotage: drop the cache: the stat count row fails.
		fmt.println("-- root-relative sources: the page's folder, or the nearest folder above it holding the file --")
		{
			site := at(dir, "site")
			posts := fmt.tprintf("%s\\posts", site)
			deep := fmt.tprintf("%s\\2026", posts)
			img := fmt.tprintf("%s\\img", site)
			for d in ([]string{site, posts, deep, img}) {os.make_directory(d)}
			_ = os.write_entire_file(fmt.tprintf("%s\\pic.png", img), PNG)
			_ = os.write_entire_file(fmt.tprintf("%s\\near.png", deep), PNG)
			defer {
				os.remove(fmt.tprintf("%s\\pic.png", img))
				os.remove(fmt.tprintf("%s\\near.png", deep))
				for d in ([]string{img, deep, posts, site}) {os.remove(d)}
			}
			Root :: struct {
				name, src, want: string, // want: the file read, "" for a notice
				note:            string,
			}
			rows := []Root {
				{"two folders up", "/img/pic.png", fmt.tprintf("%s\\pic.png", img), ""},
				{"the page's own folder first", "/near.png", fmt.tprintf("%s\\near.png", deep), ""},
				{"in no folder above: a notice", "/img/none-6fb.png", "", "could not be found"},
				{"a parent walk in the source is refused", "/../img/pic.png", "", "could not be found"},
				{"a drive in the source is refused", "/C:/img/pic.png", "", "could not be found"},
			}
			for c in rows {
				tab := ht_tab(fmt.tprintf("<p><img src=\"%s\" alt=\"r\"></p>", c.src), fmt.tprintf("%s\\page.html", deep))
				tab.md_mode = .Preview
				r := shot(&h, &m, tab)
				ok: bool
				if c.want != "" {
					e := md_img_peek(md_img_reader_key(c.want))
					ok = r.alien == 0 && e != nil && e.state == .Ready && r.l.img_key == md_img_reader_key(c.want) && !r.l.embed_msg
				} else {
					ok = r.alien == 0 && r.l.embed_msg && strings.contains(r.l.store, c.note)
				}
				ht_chk(&bad, ok, fmt.tprintf("%s: %s -> %q (key %q, notice %q, foreign %d)", c.name, c.src, c.want, r.l.img_key, r.l.store if r.l.embed_msg else "", r.alien))
				if c.name == "two folders up" {
					s := tab.html.shadow
					n0 := html_root_stats
					a1, _ := html_image_path(s, `\img\pic.png`)
					n1 := html_root_stats
					a2, _ := html_image_path(s, `\img\pic.png`)
					ht_chk(&bad, n1 == n0 && html_root_stats == n1 && a1 == a2 && a1 == c.want, fmt.tprintf("...asked again, the answer comes from the view's cache: no stat (%d, then %d)", n1 - n0, html_root_stats - n1))
				}
				ht_tab_close(tab)
			}
			// A page on a share never walks: the first candidate is not .Local, so
			// nothing is stat'd and the door alone judges it.
			{
				// A bare Document: only its path is read, so no file or share is opened.
				share := new(Document)
				defer free(share)
				share.path = `\\host.example\share\site\page.html`
				n0 := html_root_stats
				a, ok := html_image_path(share, `\img\pic.png`)
				ht_chk(&bad, ok && a == `\\host.example\share\site\img\pic.png` && html_root_stats == n0, fmt.tprintf("a page on a share: the page's folder, nothing stat'd (%q, %d stats)", a, html_root_stats - n0))
			}
		}

		fmt.println("-- data: images: a bytes job, no file read, the hash as the key --")
		{
			url := strings.concatenate({"data:image/png;base64,", b64(PNG)}, context.temp_allocator)
			tab := page(dir, fmt.tprintf("<p><img src=\"%s\" alt=\"d\"></p>", url))
			r := shot(&h, &m, tab)
			res := tab.html.shadow.html_out.res[0]
			key := fmt.tprintf("data|%x|%d", res.hash, len(res.url))
			e := md_img_peek(key)
			ht_chk(&bad, res.kind == .Image_Data && r.queued && r.reads == 0 && r.alien == 0, fmt.tprintf("a data: PNG is queued and no file is read (reads %d, foreign %d); there is no network code in this path", r.reads, r.alien))
			ht_chk(&bad, e != nil && e.state == .Ready && r.l.img_key == key && r.l.img_w == 120 && r.l.img_h == 80 && len(key) < 48, fmt.tprintf("...it shows at its natural size under a short hashed key (%q, %v x %v)", key, r.l.img_w, r.l.img_h))
			ht_tab_close(tab)
		}
		{
			tab := page(dir, "<p>a</p><img src=\"data:image/gif;base64," + GIF1 + "\" width=600><p>b</p>")
			r := shot(&h, &m, tab)
			e := md_img_peek(fmt.tprintf("data|%x|%d", tab.html.shadow.html_out.res[0].hash, len(tab.html.shadow.html_out.res[0].url)))
			ht_chk(&bad, e != nil && e.state == .Ready && e.w == 1 && e.h == 1, fmt.tprintf("fixture: the 1 x 1 GIF decodes (%v)", e.state if e != nil else Md_Img_State.Missing))
			ht_chk(&bad, r.l.h <= hairline() && r.l.img_key == "" && !r.l.embed_msg && r.l.img_drop, fmt.tprintf("a 1 x 1 data: GIF with width=600 draws nothing: a hairline's height (every block advances > 0), no image, no notice (h %v, key %q)", r.l.h, r.l.img_key))
			ht_tab_close(tab)
		}
		{
			tiff := ht_tiff()
			_, rd_err := plat.image_decode(tiff, MD_IMG_DECODE_CAP, plat.IMAGE_FORMATS_READER)
			ht_chk(&bad, rd_err == .Format, fmt.tprintf("the reader's decode refuses a TIFF (%v)", rd_err))
			fake := make([dynamic]u8, context.temp_allocator)
			append(&fake, ..PNG[:8])
			append(&fake, ..JPG)
			for c in ([]struct {
					name: string,
					b:    []u8,
				}{{"a data: TIFF", tiff}, {"a data: JPEG with a PNG header", fake[:]}}) {
				tab := page(dir, fmt.tprintf("<p><img src=\"data:image/png;base64,%s\" alt=\"t\"></p>", b64(c.b)))
				r := shot(&h, &m, tab)
				ht_chk(&bad, r.l.embed_msg && strings.contains(r.l.store, "could not be shown") && r.l.img_key == "", fmt.tprintf("%s -> %q", c.name, r.l.store if r.l.embed_msg else ""))
				ht_tab_close(tab)
			}
		}
		// A refused data: url says WHICH refusal (T9): not an image, or too large.
		// Sabotage: one message for both (the converter's bare "data:" at the 8 MB cut).
		{
			big := strings.concatenate({"<p><img src=\"data:image/png;base64,", strings.repeat("A", base.HTML_DATA_SRC_CAP + 16, context.temp_allocator), "\" alt=\"b\"></p>"}, context.temp_allocator)
			for c in ([]struct {
					name, body, want: string,
				}{{"a data: url that is not an image", "<p><img src=\"data:text/plain,hello\" alt=\"t\"></p>", "The image in this file could not be shown."}, {"a data: image over 8 MB", big, "The image in this file is too large to show."}}) {
				tab := page(dir, c.body)
				r := shot(&h, &m, tab)
				ht_chk(&bad, r.l.embed_msg && r.l.store == c.want && r.reads == 0, fmt.tprintf("%s says %q (%q)", c.name, c.want, r.l.store if r.l.embed_msg else ""))
				ht_tab_close(tab)
			}
		}

		fmt.println("-- what is never read: refused and remote sources, and a door that refuses --")
		Case :: struct {
			name, src, want: string,
		}
		cases := []Case {
			{"a pipe", `\\.\pipe\newtpad-htmlimagetest`, "on another computer"},
			{"a UNC share", `\\host.example\share\x.png`, "on another computer"},
			{"\\\\?\\", `\\?\C:\x.png`, "on another computer"},
			{"file://host", "file://host.example/x.png", "on another computer"},
			{"//host (scheme-relative: remote, waits for consent)", "//host.example/x.png", "Image from host.example: r"},
			{"%2F%2Fhost (decoded first: remote)", "%2F%2Fhost.example/x.png", "Image from host.example: r"},
			{"https (waits for consent)", "https://host.example/x.png", "Image from host.example: r"},
			{"http:// (refused)", "http://host.example/x.png", "host.example does not use a secure address"},
			{"https to a local host (refused)", "https://127.1/x.png", "is on this computer or network"},
			// A local-looking path the door refuses: a DOS device name, in a folder
			// outside this mode's root, so a sabotaged door is counted, never opened.
			{"file:/// naming a device (the door)", "file:///C:/newtpad-nowhere/COM1.png", "on another computer"},
		}
		for c in cases {
			tab := page(dir, fmt.tprintf("<p><img src=\"%s\" alt=\"r\"></p>", c.src))
			n0 := len(g_md_imgs)
			r := shot(&h, &m, tab)
			txt := r.l.store if r.l.embed_msg else ""
			ok := !r.queued && r.reads == 0 && r.alien == 0 && strings.contains(txt, c.want)
			ht_chk(&bad, ok, fmt.tprintf("%s: nothing queued (%v), nothing read (%d, foreign %d): %q", c.name, r.queued, r.reads, r.alien, txt))
			if strings.contains(c.want, "Image from") {
				ht_chk(&bad, len(g_md_imgs) == n0, "...and no cache entry is made for a remote url")
			}
			ht_tab_close(tab)
		}
		{
			// H6 never treats a destination that is not `nwt:N` as a path.
			tab := ht_tab("<p>x</p>", at(dir, "raw.html"))
			tab.md_mode = .Preview
			html_view_swap(tab, ht_out("![x](\\\\.\\pipe\\newtpad-htmlimagetest)\n"), {rev = tab.revision})
			f0 := sync.atomic_load(&md_img_test_foreign)
			l := md_layout_ensure_for_test(&h.gfx, &h.text, tab.html.shadow, &m, 0, 700)
			q := md_images_pending()
			ht_settle(&h.gfx)
			ht_chk(&bad, !q && sync.atomic_load(&md_img_test_foreign) == f0 && l.embed_msg, fmt.tprintf("a shadow image whose target is a raw device path: not queued, a notice (%q)", l.store if l.embed_msg else ""))
			ht_tab_close(tab)
		}
		return bad
	}

	// --- htmlfuzztest --------------------------------------------------------------
	//
	// Spec the design. Generated documents (base.html_fuzz_doc) and damaged fixtures go
	// through the converter and the preview; the preview's blocks and runs (md_dump)
	// are compared with the converter's INTENT STREAM, which it records from the
	// HTML events and not from the Markdown it writes: per block the kind (and a
	// heading's level, a text block's list and quote depth), per run the text and
	// style bits. Whitespace is compared collapsed (the preview wraps and trims), and
	// a table's text with no whitespace at all (cells are padded and joined).
	// Also per document: UTF-8, no CR, the line rules, the map, `nwt:N`, the fences.
	// Then the hostile corpus: each in its time budget, inside the caps.

	HF_SEED :: u64(0x68746d6c66757a7a)
	HF_DOCS :: 10_000 // fixed, so the sweep's run is deterministic
	HF_DOC_MS :: 50 // per document, debug build (the worst seen is under 1 ms)

	@(private = "file")
	Hf_Sty :: enum u8 {
		Bold,
		Ital,
		Strike,
		Under,
		Mark,
		Sub,
		Sup,
		Kbd,
		Code,
		Link,
		Alien, // an Obsidian style the shadow must never produce (tag, wikilink, math, footnote)
	}
	@(private = "file")
	Hf_Stys :: bit_set[Hf_Sty;u16]

	@(private = "file")
	Hf_Kind :: enum u8 {
		Text,
		Heading,
		Fence,
		Rule,
		Table,
		Image,
		Other,
	}

	@(private = "file")
	Hf_Ch :: struct {
		r: rune,
		s: Hf_Stys,
	}

	@(private = "file")
	Hf_Block :: struct {
		kind:          Hf_Kind,
		level:         int,
		lists, quotes: int,
		deep:          bool, // past the rendered nesting: depth is not compared
		text:          [dynamic]Hf_Ch,
	}

	@(private = "file")
	hf_push :: proc(b: ^Hf_Block, s: string, st: Hf_Stys) {
		for r in s {
			if r == ' ' || r == '\n' || r == '\t' || r == '\r' || r == '\f' {
				if len(b.text) > 0 && b.text[len(b.text) - 1].r != ' ' {append(&b.text, Hf_Ch{' ', {}})}
				continue
			}
			append(&b.text, Hf_Ch{r, st})
		}
	}

	// Trim, and the per-kind rules: a heading's weight is the element's, not a run's
	// (md_dump drops .Bold from heading runs); a fence is compared as text (the lexer
	// colors it); a table without whitespace or the cell bullet. Everywhere: the
	// preview draws a code span or a link as its own chip, which the inline-HTML
	// toggles (<u> <mark> <sub> <sup> <kbd>) do not reach -- Markdown's grammar, not
	// the converter's, so those bits are not compared on such a run. And a block of
	// Unicode spaces only (a paragraph of one U+00A0) is a blank line to the preview.
	@(private = "file")
	hf_finish :: proc(b: ^Hf_Block) {
		for len(b.text) > 0 && b.text[len(b.text) - 1].r == ' ' {pop(&b.text)}
		k := 0
		for k < len(b.text) && b.text[k].r == ' ' {k += 1}
		if k > 0 {remove_range(&b.text, 0, k)}
		blank := true
		for &c in b.text {
			if c.s & {.Code, .Link} != {} {c.s -= {.Under, .Mark, .Sub, .Sup, .Kbd}}
			if !unicode.is_space(c.r) {blank = false}
		}
		if blank {clear(&b.text)}
		#partial switch b.kind {
		case .Heading:
			for &c in b.text {c.s -= {.Bold}}
		case .Fence:
			for &c in b.text {c.s = {}}
		case .Table:
			// The preview draws no inline-HTML toggle inside a table cell.
			n := 0
			for c in b.text {if !unicode.is_space(c.r) && c.r != '•' {b.text[n] = Hf_Ch{c.r, c.s - {.Under, .Mark, .Sub, .Sup, .Kbd}};n += 1}}
			resize(&b.text, n)
		}
	}

	@(private = "file")
	hf_from_intent :: proc(o: ^base.Html_Out) -> [dynamic]Hf_Block {
		out := make([dynamic]Hf_Block, context.temp_allocator)
		for ib in o.intent {
			b := Hf_Block{text = make([dynamic]Hf_Ch, context.temp_allocator)}
			switch ib.kind {
			case .Para, .Notice:
				b.kind = .Text
			case .Heading:
				b.kind, b.level = .Heading, int(ib.level)
			case .Fence:
				b.kind = .Fence
			case .Image:
				b.kind = .Image
			case .Rule:
				b.kind = .Rule
			case .Table:
				b.kind = .Table
			}
			b.lists, b.quotes = int(ib.depth), int(ib.quote)
			b.deep = b.lists + b.quotes > base.HTML_MAX_NEST
			for r in o.intent_runs[ib.run_lo:ib.run_hi] {
				hf_push(&b, string(o.intent_text[r.lo:r.hi]), transmute(Hf_Stys)r.style)
			}
			hf_finish(&b)
			if b.kind == .Text && len(b.text) == 0 {continue}
			// An image block: its kind and place (its alt is not what the preview
			// draws -- see hf_from_dump).
			if b.kind == .Image {clear(&b.text)}
			append(&out, b)
		}
		return out
	}

	@(private = "file")
	hf_style :: proc(s: Md_Styles) -> (o: Hf_Stys) {
		if .Bold in s {o += {.Bold}}
		if .Italic in s {o += {.Ital}}
		if .Strike in s {o += {.Strike}}
		if .Under in s {o += {.Under}}
		if .Highlight in s {o += {.Mark}}
		if .Sub in s {o += {.Sub}}
		if .HSup in s {o += {.Sup}}
		if .Kbd in s {o += {.Kbd}}
		if .Code in s {o += {.Code}}
		if .Link in s {o += {.Link}}
		if s & {.Tag, .Sup, .Wiki, .Math} != {} {o += {.Alien}}
		return
	}

	@(private = "file")
	hf_from_dump :: proc(d: ^Md_Dump, md: string) -> [dynamic]Hf_Block {
		out := make([dynamic]Hf_Block, context.temp_allocator)
		prev := Md_Kind.Blank
		fence := -1
		for &db in d.blocks {
			defer prev = db.kind
			if db.kind == .Blank {continue}
			if db.kind == .Fence_Body && fence >= 0 {
				b := &out[fence]
				for r in db.runs {hf_push(b, r.text, {})}
				hf_push(b, "\n", {})
				continue
			}
			if db.kind == .Fence_Close {
				fence = -1
				continue
			}
			if db.kind == .Table && prev == .Table && len(out) > 0 && out[len(out) - 1].kind == .Table {
				b := &out[len(out) - 1]
				for r in db.runs {hf_push(b, r.text, hf_style(r.style))}
				continue
			}
			b := Hf_Block{text = make([dynamic]Hf_Ch, context.temp_allocator)}
			#partial switch db.kind {
			case .Para, .Quote, .List:
				b.kind = .Text
			case .Heading:
				b.kind, b.level = .Heading, db.level
			case .Fence_Open:
				b.kind = .Fence
			case .Rule:
				b.kind = .Rule
			case .Table:
				b.kind = .Table
			case:
				b.kind = .Other
			}
			// An image block (`![alt](nwt:N)`, alone on its line after any container
			// prefix): compared by kind and place only. What it shows -- the image, a
			// box while it decodes, or a notice saying why not -- is the image
			// worker's state, not the converter's intent (htmlimagetest checks that).
			if db.start >= 0 && db.start < len(md) {
				// An item whose first block is an image has a marker line of its own
				// (`- [ ] `), and the preview reads the image as that item's text.
				line := md[db.start:]
				at := db.start
				for {
					e := strings.index_byte(line, '\n')
					if e < 0 {break}
					t := strings.trim_right(line[:e], " ")
					if !(strings.has_suffix(t, "- [ ]") || strings.has_suffix(t, "- [x]") || strings.trim_left(t, " >") == "-") {break}
					line = line[e + 1:]
					at += e + 1
				}
				if e := strings.index_byte(line, '\n'); e >= 0 {line = line[:e]}
				line = strings.trim_left(line, " \t>-*+0123456789.)")
				// A block that ENDS on the marker line is the item's marker alone (no
				// text: dropped below); the image is the next block.
				if (at == db.start || db.end > at) && strings.has_prefix(line, "![") && strings.contains(line, "](nwt:") && strings.has_suffix(line, ")") {
					append(&out, Hf_Block{kind = .Image, text = make([dynamic]Hf_Ch, context.temp_allocator)})
					continue
				}
			}
			for k in 0 ..< int(db.path.n) {
				#partial switch db.path.e[k].kind {
				case .Quote, .Callout:
					b.quotes += 1
				case .Bullet, .Ordered, .Task:
					b.lists += 1
				}
			}
			if b.kind != .Fence {for r in db.runs {hf_push(&b, r.text, hf_style(r.style))}}
			append(&out, b)
			if b.kind == .Fence {fence = len(out) - 1}
		}
		res := make([dynamic]Hf_Block, context.temp_allocator)
		for &b in out {
			hf_finish(&b)
			if b.kind == .Text && len(b.text) == 0 {continue}
			append(&res, b)
		}
		return res
	}

	@(private = "file")
	hf_render :: proc(b: Hf_Block, from := 0) -> string {
		sb := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(&sb, "%v", b.kind)
		if b.kind == .Heading {fmt.sbprintf(&sb, "%d", b.level)}
		if b.kind == .Text {fmt.sbprintf(&sb, "[l%d q%d]", b.lists, b.quotes)}
		strings.write_string(&sb, ": ")
		cur: Hf_Stys
		if from > 0 {strings.write_string(&sb, "...")}
		for c in b.text[min(from, len(b.text)):] {
			if c.s != cur && c.r != ' ' {
				fmt.sbprintf(&sb, "{{%v}}", c.s)
				cur = c.s
			}
			strings.write_rune(&sb, c.r)
		}
		return strings.to_string(sb)
	}

	// The first difference between the preview's blocks and the intent, or "".
	@(private = "file")
	hf_compare :: proc(got, want: []Hf_Block) -> string {
		for i in 0 ..< max(len(got), len(want)) {
			if i >= len(got) {return fmt.tprintf("block %d missing from the preview: want %s", i, hf_render(want[i]))}
			if i >= len(want) {return fmt.tprintf("block %d extra in the preview: %s", i, hf_render(got[i]))}
			g, w := got[i], want[i]
			same := g.kind == w.kind && len(g.text) == len(w.text)
			if same && g.kind == .Heading {same = g.level == w.level}
			if same && g.kind == .Text && !w.deep {same = g.lists == w.lists && g.quotes == w.quotes}
			at := 0
			for at < min(len(g.text), len(w.text)) && g.text[at] == w.text[at] {at += 1}
			if same {same = at == len(g.text)}
			if !same {
				// Long blocks: show them from a little before the first difference.
				from := max(0, at - 40)
				return fmt.tprintf("block %d differs at character %d\n         got  %s\n         want %s", i, at, hf_render(g, from), hf_render(w, from))
			}
		}
		return ""
	}

	// The structural checks on one result; "" when all hold.
	@(private = "file")
	hf_structure :: proc(o: ^base.Html_Out) -> string {
		md := string(o.md[:])
		if !utf8.valid_string(md) {return "the shadow is not valid UTF-8"}
		if strings.index_byte(md, '\r') >= 0 {return "the shadow holds a CR"}
		if strings.has_prefix(md, "---") {return "the shadow starts with ---"}
		// Line rules: HTML_MD_LINE, fence bodies exempt, table rows HTML_ROW_CAP.
		for i := 0; i < len(md); {
			j := i
			for j < len(md) && md[j] != '\n' {j += 1}
			in_fence := false
			for f in o.fences {if i > int(f.start) && i < int(f.end) {in_fence = true;break}}
			lim := base.HTML_ROW_CAP if j > i && strings.index_byte(md[i:j], '|') >= 0 else base.HTML_MD_LINE
			if !in_fence && j - i > lim {return fmt.tprintf("a %d-byte line at %d", j - i, i)}
			i = j + 1
		}
		if len(o.smap) == 0 || o.smap[0].md != 0 {return "the map does not start at 0"}
		for k in 1 ..< len(o.smap) {
			a, b := o.smap[k - 1], o.smap[k]
			if b.md <= a.md || b.src < a.src {return fmt.tprintf("the map is not monotonic at %d: %v %v", k, a, b)}
			if int(b.md) > len(md) {return "a map pair past the shadow"}
		}
		at := 0
		for {
			k := strings.index(md[at:], "](nwt:")
			if k < 0 {break}
			at += k + 6
			if strings.has_prefix(md[at:], "//") {at += 2} // a link to a URL (T9: the icon)
			n, e := 0, at
			for e < len(md) && md[e] >= '0' && md[e] <= '9' {n = n * 10 + int(md[e] - '0');e += 1}
			if e == at || e >= len(md) || md[e] != ')' || n >= len(o.res) {return fmt.tprintf("a bad nwt token at %d (N %d of %d)", at, n, len(o.res))}
		}
		for f in o.fences {
			if int(f.end) > len(md) || f.start >= f.end {return fmt.tprintf("a fence out of range: %v", f)}
		}
		return ""
	}

	// There is no mask of known preview differences any more: the
	// two it held -- a fence-like line closing a fence inside a container, and a
	// pipe line splitting a paragraph -- were preview bugs, fixed and pinned by
	// mdconttest. A difference here is a converter or preview bug to fix.

	// Every fence the converter listed is where the preview opens one, and the
	// preview opens no other.
	@(private = "file")
	hf_fences :: proc(o: ^base.Html_Out, d: ^Md_Dump) -> string {
		opens := 0
		for db in d.blocks {
			if db.kind != .Fence_Open {continue}
			opens += 1
			found := false
			for f in o.fences {if int(f.start) == db.start {found = true;break}}
			if !found {return fmt.tprintf("the preview opens a fence at %d that the converter did not list", db.start)}
		}
		if opens != len(o.fences) {return fmt.tprintf("the converter lists %d fences, the preview opens %d", len(o.fences), opens)}
		return ""
	}

	html_fuzz_test_run :: proc() -> int {
		bad := 0
		was := ht_reader_on(&bad)
		defer FILE_TYPES[.Html].reader = was
		h: Headless_Gpu
		if !headless_gpu_init(&h, 1000, 800, "htmlfuzztest") {
			ht_chk(&bad, false, "an offscreen device came up")
			return bad
		}
		defer headless_gpu_destroy(&h)
		saved_theme, saved_scale, saved_col := g_theme, UI_SCALE, g_md_column
		g_theme, UI_SCALE, g_md_column = theme_dark(), 1, .Full
		defer {g_theme, UI_SCALE, g_md_column = saved_theme, saved_scale, saved_col}

		// NEWTPAD_HF_SEED / NEWTPAD_HF_DOCS run another sweep by hand (hex seed).
		seed, ndocs := HF_SEED, HF_DOCS
		if v, ok := strconv.parse_u64_of_base(os.get_env("NEWTPAD_HF_SEED", context.temp_allocator), 16); ok {seed = v}
		if v, ok := strconv.parse_int(os.get_env("NEWTPAD_HF_DOCS", context.temp_allocator)); ok {ndocs = v}
		fmt.printfln("-- %d documents from seed %x: the preview against the intent stream --", ndocs, seed)
		r := rand.create(seed)
		context.random_generator = rand.default_random_generator(&r)
		// Since T5 the preview asks the image worker for the pages' images: it reads
		// nothing outside this folder (a foreign key is counted and skipped), and the
		// generator's relative sources resolve beside a page that is not there.
		img_dir := ht_dir("htmlfuzztest")
		defer {os.remove(img_dir);delete(img_dir)}
		md_img_test_root = strings.concatenate({img_dir, "\\"})
		defer {delete(md_img_test_root);md_img_test_root = ""}
		shown, oracle_bad, struct_bad, slow := 0, 0, 0, 0
		// NEWTPAD_HF_SHOW=N prints the first N failing documents (default 6).
		show := 6
		if v, ok := strconv.parse_int(os.get_env("NEWTPAD_HF_SHOW", context.temp_allocator)); ok {show = v}
		worst_ms := 0.0
		t_all := time.tick_now()
		for i in 0 ..< ndocs {
			sb := strings.builder_make(context.temp_allocator)
			if i % 4 == 3 {
				base.html_fuzz_mutate(&sb, HT_FIXTURES[rand.int_max(len(HT_FIXTURES))].html)
			} else {
				base.html_fuzz_doc(&sb)
			}
			src := strings.to_string(sb)
			tab := ht_tab(src, fmt.tprintf("%s\\fuzz.html", img_dir))
			tab.md_mode = .Preview
			t0 := time.tick_now()
			html_view_build_sync(tab)
			ms := time.duration_milliseconds(time.tick_since(t0))
			worst_ms = max(worst_ms, ms)
			if ms > HF_DOC_MS {slow += 1}
			o := tab.html.shadow.html_out
			msg := hf_structure(o)
			d: Md_Dump
			if msg == "" {
				d = md_dump_for_test(&h.gfx, &h.text, md_pdoc(tab), 16, 40, 960, 40, 1e9)
				msg = hf_fences(o, &d)
				if msg == "" {msg = hf_compare(hf_from_dump(&d, string(o.md[:]))[:], hf_from_intent(o)[:])}
				if msg != "" {oracle_bad += 1}
			} else {
				struct_bad += 1
			}
			if msg != "" && shown < show {
				shown += 1
				fmt.printfln("  FAIL document %d: %s", i, msg)
				fmt.printfln("       html:   %q", src)
				fmt.printfln("       shadow: %q", string(o.md[:]))
			}
			ht_tab_close(tab)
			md_images_merge(&h.gfx) // the worker's results, so none piles up
			free_all(context.temp_allocator)
		}
		ht_settle(&h.gfx)
		total := time.duration_seconds(time.tick_since(t_all))
		ht_chk(&bad, struct_bad == 0, fmt.tprintf("UTF-8, no CR, the line rules, the map and nwt:N hold in every document (%d failed)", struct_bad))
		ht_chk(&bad, oracle_bad == 0, fmt.tprintf("the preview opens the listed fences and shows every document's blocks with the intended kind, text and styles (%d differ)", oracle_bad))
		ht_chk(&bad, slow == 0, fmt.tprintf("each document converts within %d ms (worst %.1f ms; %d documents in %.1f s)", HF_DOC_MS, worst_ms, ndocs, total))

		fmt.println("-- the hostile corpus: in budget, inside the caps --")
		bad += hf_hostile(&h)
		return bad
	}

	@(private = "file")
	Hf_Hostile :: struct {
		name:   string,
		src:    []u8,
		budget: f64, // ms, debug build
		oracle: bool, // small enough to lay out: compare with the intent too
	}

	@(private = "file")
	hf_rep :: proc(sb: ^strings.Builder, s: string, n: int) {for _ in 0 ..< n {strings.write_string(sb, s)}}

	@(private = "file")
	hf_hostile :: proc(h: ^Headless_Gpu) -> int {
		bad := 0
		cases := make([dynamic]Hf_Hostile)
		defer delete(cases)
		add :: proc(cases: ^[dynamic]Hf_Hostile, name: string, sb: ^strings.Builder, budget: f64, oracle := false) {
			append(cases, Hf_Hostile{name, sb.buf[:], budget, oracle})
		}
		{
			sb := strings.builder_make();hf_rep(&sb, "<div>", 1_000_000);strings.write_string(&sb, "deep text")
			add(&cases, "1,000,000 nested <div>", &sb, 4000)
		}
		{
			sb := strings.builder_make();hf_rep(&sb, "<ul><li>", 200_000);strings.write_string(&sb, "deep item")
			add(&cases, "200,000 nested <ul><li>", &sb, 4000)
		}
		{
			sb := strings.builder_make();hf_rep(&sb, "<b>", 1_000_000);strings.write_string(&sb, "bold text")
			add(&cases, "1,000,000 unclosed <b>", &sb, 4000)
		}
		{
			sb := strings.builder_make();hf_rep(&sb, "<div>", 511);hf_rep(&sb, "</x>", 65_536);hf_rep(&sb, "<dd>", 65_536)
			add(&cases, "511 <div>, then 64K </x> and 64K <dd>", &sb, 1500)
		}
		{
			sb := strings.builder_make()
			strings.write_string(&sb, "<p>before <img src=a.png title=\"")
			hf_rep(&sb, "t", 4 << 20)
			strings.write_string(&sb, "\" alt=\"")
			hf_rep(&sb, "a", 16 << 20)
			strings.write_string(&sb, "\"> after</p><p id=\"")
			hf_rep(&sb, "i", 1 << 20)
			strings.write_string(&sb, "\">x</p>")
			add(&cases, "huge attributes: 16 MB alt, 4 MB title, 1 MB id", &sb, 4000)
		}
		{
			sb := strings.builder_make()
			strings.write_string(&sb, "<p>")
			refs := []string{"&amp;", "&#x41;", "&notanentity;", "&#99999999999;", "&copy", "&#0;", "&lt;&gt;", "&#x1F600;", "&", "&amp"}
			for k in 0 ..< 200_000 {strings.write_string(&sb, refs[k % len(refs)])}
			strings.write_string(&sb, "</p>")
			add(&cases, "200,000 character references of every form", &sb, 3000)
		}
		{
			sb := strings.builder_make()
			strings.write_string(&sb, "<table><thead><tr>")
			for c in 0 ..< 40 {fmt.sbprintf(&sb, "<th>h%d</th>", c)}
			strings.write_string(&sb, "</tr></thead>")
			for r in 0 ..< 2000 {
				strings.write_string(&sb, "<tr>")
				for c in 0 ..< 40 {fmt.sbprintf(&sb, "<td>r%dc%d</td>", r, c)}
				strings.write_string(&sb, "</tr>")
			}
			strings.write_string(&sb, "</table>")
			add(&cases, "a 2,000 x 40 table", &sb, 3000)
		}
		{
			sb := strings.builder_make();strings.write_string(&sb, "<table><tr>");hf_rep(&sb, "<td>cell</td>", 1_000_000);strings.write_string(&sb, "</table><p>after</p>")
			add(&cases, "a row of 1,000,000 cells", &sb, 6000)
		}
		{
			sb := strings.builder_make()
			payload := strings.repeat("QUFB", 16 * 1024, context.temp_allocator) // 64 KB
			for k in 0 ..< 600 {fmt.sbprintf(&sb, "<p>%d<img alt=a src=\"data:image/png;base64,%s\"></p>", k, payload)}
			add(&cases, "a data: URI storm (600 x 64 KB, past HTML_DATA_CAP)", &sb, 6000)
		}
		{
			sb := strings.builder_make()
			for len(sb.buf) < 32 << 20 {strings.write_string(&sb, "<p>text <b>bold</b> <a href=\"https://e.com/x\">link</a> <code>c</code> &amp; more</p><div><span>s</span></div>")}
			add(&cases, "a 32 MB one-line minified page", &sb, 8000)
		}
		{
			sb := strings.builder_make()
			for k in 0 ..< 20_000 {fmt.sbprintf(&sb, "<p id=a%d><a href=\"https://e.com/%d\">l</a></p>", k, k)}
			add(&cases, "20,000 anchors and links", &sb, 3000)
		}
		{
			sb := strings.builder_make()
			strings.write_string(&sb, "<p>")
			hf_rep(&sb, "<b>a<i>b</b>c<u>d</i>e</u>f <s>g<b>h</s>i</b> <a href=x><b>j</a>k</b> <code>l<b>m</code>n</b> ", 40)
			strings.write_string(&sb, "</p><p><mark><sub>x</mark>y</sub> <kbd><i>z</kbd>w</i></p>")
			add(&cases, "misnested inline tags", &sb, 500, true)
		}
		{
			sb := strings.builder_make()
			strings.write_string(&sb, "<!DOCTYPE html><html><body><div><table><tr><td>cell<td><ul><li><blockquote><p><b><i><a href=\"https://e.com\">text <code>c</code> more <h2>head <s>x<pre>code\n<q>y<dl><dt>term<dd>def<ol start=3><li>one<li>two<table><tr><td>inner<img src=\"x.png\" alt=\"unclosed")
			add(&cases, "unclosed everything, ending inside an attribute", &sb, 500, true)
		}
		{
			sb := strings.builder_make()
			strings.write_string(&sb, "<p>before</p><p>open <b>bold <!-- never closed <p>hidden</p>")
			add(&cases, "an unclosed comment", &sb, 500, true)
		}
		{
			sb := strings.builder_make()
			strings.write_string(&sb, "<p>before</p><script>if (a < b) { x = \"</p>\" } <p>hidden")
			add(&cases, "an unclosed script", &sb, 500, true)
		}
		for &cs in cases {
			b := cs.src
			o: base.Html_Out
			t0 := time.tick_now()
			ok := base.html_to_md(base.html_source_bytes(&b), {}, nil, &o)
			ms := time.duration_milliseconds(time.tick_since(t0))
			msg := hf_structure(&o) if ok else "the conversion failed"
			if msg == "" && len(o.md) > base.HTML_OUT_CAP + 4096 {msg = fmt.tprintf("the shadow is %d bytes", len(o.md))}
			if msg == "" && o.str_bytes > base.HTML_STR_CAP {msg = fmt.tprintf("resource strings %d bytes", o.str_bytes)}
			if msg == "" && o.data_bytes > base.HTML_DATA_CAP {msg = fmt.tprintf("data: payloads %d bytes", o.data_bytes)}
			if msg == "" && len(o.anchors) > base.HTML_MAX_ANCHORS {msg = "too many anchors"}
			if msg == "" {for r in o.res {if len(r.alt) > 1024 || len(r.url) > 8 << 20 {msg = fmt.tprintf("a resource string past its cap (alt %d, url %d)", len(r.alt), len(r.url))}}}
			if msg == "" {for k in o.anchors {if len(k) > 256 {msg = "an id past its cap"}}}
			if msg == "" && ms > cs.budget {msg = fmt.tprintf("%.0f ms, budget %.0f", ms, cs.budget)}
			base.html_out_destroy(&o)
			if msg == "" && cs.oracle {
				tab := ht_tab(string(cs.src), "C:\\nowhere\\hostile.html")
				tab.md_mode = .Preview
				html_view_build_sync(tab)
				d := md_dump_for_test(&h.gfx, &h.text, md_pdoc(tab), 16, 40, 960, 40, 1e9)
				msg = hf_compare(hf_from_dump(&d, string(tab.html.shadow.html_out.md[:]))[:], hf_from_intent(tab.html.shadow.html_out)[:])
				if msg != "" {fmt.printfln("       shadow: %q", string(tab.html.shadow.html_out.md[:]))}
				ht_tab_close(tab)
			}
			ht_chk(&bad, msg == "", fmt.tprintf("%s (%.1f MB, %.0f ms)%s%s", cs.name, f64(len(cs.src)) / (1 << 20), ms, ": " if msg != "" else "", msg))
			delete(cs.src)
			free_all(context.temp_allocator)
		}
		return bad
	}

	// --- htmlviewtest -------------------------------------------------
	//
	// The reader as shipped: .html, .htm and .xhtml are in it; an HTML file opens in
	// Write; Ctrl+M and View > Markdown view walk it as they walk a .md; the family
	// default is the READER's (html_default and md_default learn and apply apart:
	// review item N2); the menus offer the views; a reload keeps the tab's consent
	// and a type change drops the view; a session restore of a large tab in Read
	// keeps Read and its place; and a link to a URL carries the external-link icon.
	//
	// Sabotages: learn into md_default from an HTML tab (the N2 bug: a Read .html
	// opens the next .md in Read); apply md_default to an HTML file; derive a
	// restored tab's place from the prefix's md_top.

	html_view_test_run :: proc() -> int {
		bad := 0
		if os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator) == "" {
			fmt.println("htmlviewtest: FAIL -- refusing to run without NEWTPAD_SESSION_DIR")
			os.exit(2)
		}
		was := ht_reader_on(&bad)
		defer FILE_TYPES[.Html].reader = was
		W, H :: 1200, 800
		h: Headless_Gpu
		if !headless_gpu_init(&h, W, H, "htmlviewtest") {
			ht_chk(&bad, false, "an offscreen device came up")
			return bad
		}
		defer headless_gpu_destroy(&h)
		place := Html_Place{&h.gfx, &h.text, 16, W, H, 0.5, false}
		dir := ht_dir("htmlviewtest")
		defer delete(dir)
		files := make([dynamic]string)
		defer {
			for f in files {os.remove(f);delete(f)}
			delete(files)
			os.remove(dir)
		}
		put :: proc(files: ^[dynamic]string, dir, name, body: string) -> string {
			p := fmt.aprintf("%s\\%s", dir, name)
			_ = os.write_entire_file(p, transmute([]u8)body)
			append(files, p)
			return p
		}
		PAGE :: "<!doctype html><title>T</title><h1>Title</h1><p>Some <b>bold</b> text and a <a href=\"https://example.com/\">link</a>.</p>\n"
		html1 := put(&files, dir, "one.html", PAGE)
		html2 := put(&files, dir, "two.html", PAGE)
		html3 := put(&files, dir, "three.htm", PAGE)
		html4 := put(&files, dir, "four.xhtml", PAGE)
		md1 := put(&files, dir, "one.md", "# Heading\n\nbody\n")
		md2 := put(&files, dir, "two.md", "# Heading\n\nbody\n")
		md3 := put(&files, dir, "three.md", "# Heading\n\nbody\n")
		sniffed := put(&files, dir, "page.txt", "<!DOCTYPE html>\n<html><head><title>x</title></head><body><p>hello</p></body></html>\n")
		txt := put(&files, dir, "plain.txt", "just text\n")
		cycle := proc(a: ^App, h: ^Headless_Gpu) -> Md_Mode {
			dummy: plat.Window
			command_dispatch(.Toggle_Preview, {}, a, &dummy, &h.text, 10)
			return app_active(a).md_mode
		}

		fmt.println("-- the types: .html, .htm and .xhtml are in the reader and open in Write --")
		for p in ([]string{html1, html3, html4}) {
			a: App
			a.settings = settings_default()
			a.settings.md_default = .Preview // the MARKDOWN family reads in Read
			ok := app_open_path(&a, p)
			d := app_active(&a)
			ht_chk(&bad, ok && d != nil && doc_file_type(d) == .Html && doc_reader(d) == .Html && doc_can_markdown(d) && d.md_mode == .Off, fmt.tprintf("%s: Html, the HTML reader, the views offered, and it opens in Write with md_default at Read (%v, %v)", filepath_base(p), doc_reader(d), d.md_mode if d != nil else Md_Mode.Off))
			app_destroy(&a)
		}
		{
			a: App
			a.settings = settings_default()
			a.settings.html_default = .Preview
			app_open_path(&a, sniffed)
			d := app_active(&a)
			ht_chk(&bad, d != nil && doc_file_type(d) == .Html && d.type_src == .Sniffed && doc_can_markdown(d) && d.md_mode == .Off, fmt.tprintf("a .txt that sniffs as HTML is Html and can enter the views, but a guess opens in Write (%v, %v, %v)", doc_file_type(d), d.type_src, d.md_mode))
			app_open_path(&a, txt)
			ht_chk(&bad, !doc_can_markdown(app_active(&a)), "a plain .txt cannot enter them")
			app_destroy(&a)
		}

		fmt.println("-- Ctrl+M and View > Markdown view walk an HTML tab as they walk a .md --")
		{
			a: App
			a.settings = settings_default()
			a.settings.remember_views = false
			app_open_path(&a, html1)
			hs := [3]Md_Mode{cycle(&a, &h), cycle(&a, &h), cycle(&a, &h)}
			app_open_path(&a, md1)
			ms := [3]Md_Mode{cycle(&a, &h), cycle(&a, &h), cycle(&a, &h)}
			ht_chk(&bad, hs == ms && hs == [3]Md_Mode{.Preview, .Split, .Off}, fmt.tprintf("Ctrl+M three times: Read, Split, Write on both (html %v, md %v)", hs, ms))
			a.active = 0
			d := app_active(&a)
			dummy: plat.Window
			for m in ([]Md_Mode{.Split, .Preview, .Off}) {
				a.menu.ctx_payload = int(m)
				command_dispatch(.Md_View_Set, {}, &a, &dummy, &h.text, 10)
				ht_chk(&bad, d.md_mode == m, fmt.tprintf("View > Markdown view > %v sets it (%v)", m, d.md_mode))
			}
			// Into Read, and a frame: the preview is the shadow.
			a.menu.ctx_payload = int(Md_Mode.Preview)
			command_dispatch(.Md_View_Set, {}, &a, &dummy, &h.text, 10)
			ht_frame(d, time.tick_now(), &place)
			ht_chk(&bad, d.html != nil && d.html.shadow != nil && md_pdoc(d) == d.html.shadow, "in Read the preview draws the shadow")
			// The editor's context menu carries Markdown view on it, as on a .md.
			menu_open_target(&a, editor_ctx_items, 10, 10, menu_editor_target(d, 0))
			ht_chk(&bad, raw_data(a.menu.ctx_items) == raw_data(editor_md_ctx_items), "the editor's menu on an HTML tab is the Markdown one (Markdown view ▸)")
			app_open_path(&a, txt)
			menu_open_target(&a, editor_ctx_items, 10, 10, menu_editor_target(app_active(&a), 0))
			ht_chk(&bad, raw_data(a.menu.ctx_items) == raw_data(editor_ctx_items), "...and on a .txt the plain one")
			menu_close(&a)
			app_destroy(&a)
		}

		fmt.println("-- the family default is the reader's: html_default and md_default apart (N2) --")
		{
			a: App
			a.settings = settings_default()
			a.settings.remember_views = true
			app_open_path(&a, html1)
			cycle(&a, &h) // Write -> Read
			ht_chk(&bad, a.settings.html_default == .Preview && a.settings.md_default == .Off, fmt.tprintf("Ctrl+M to Read on an .html teaches html_default (%v), not md_default (%v)", a.settings.html_default, a.settings.md_default))
			disk := settings_load()
			ht_chk(&bad, disk.html_default == .Preview && disk.md_default == .Off, fmt.tprintf("...and settings.txt says the same (html_default %v, md_default %v)", disk.html_default, disk.md_default))
			app_open_path(&a, md1)
			ht_chk(&bad, app_active(&a).md_mode == .Off, fmt.tprintf("the next .md opens in Write (%v)", app_active(&a).md_mode))
			app_open_path(&a, html2)
			ht_chk(&bad, app_active(&a).md_mode == .Preview, fmt.tprintf("the next .html opens in Read (%v)", app_active(&a).md_mode))
			app_open_path(&a, md1)
			cycle(&a, &h)
			cycle(&a, &h) // the .md: Write -> Read -> Split
			ht_chk(&bad, a.settings.md_default == .Split && a.settings.html_default == .Preview, fmt.tprintf("Ctrl+M on a .md teaches md_default (%v) and leaves html_default (%v)", a.settings.md_default, a.settings.html_default))
			app_open_path(&a, md2)
			md2_mode := app_active(&a).md_mode
			app_open_path(&a, html3)
			ht_chk(&bad, md2_mode == .Split && app_active(&a).md_mode == .Preview, fmt.tprintf("the next .md opens in Split (%v), the next .htm in Read (%v)", md2_mode, app_active(&a).md_mode))
			app_destroy(&a)
			reread := settings_load()
			ht_chk(&bad, reread.html_default == .Preview && reread.md_default == .Split, "both survive a reload of settings.txt")
		}
		{
			a: App
			a.settings = settings_default()
			a.settings.remember_views = false
			app_open_path(&a, html1)
			cycle(&a, &h)
			ht_chk(&bad, a.settings.html_default == .Off, "with Remember last view off, the toggle teaches nothing")
			app_destroy(&a)
			b: App
			b.settings = settings_default()
			b.settings.remember_views = true
			app_new_scratch(&b)
			cycle(&b, &h)
			app_open_path(&b, sniffed)
			cycle(&b, &h)
			ht_chk(&bad, b.settings.html_default == .Off && b.settings.md_default == .Off, fmt.tprintf("an untitled buffer and a sniffed page teach neither default (%v, %v)", b.settings.html_default, b.settings.md_default))
			app_destroy(&b)
		}
		{
			raw := "newtpad-settings 1\nmd_default 1\nhtml_default 99\n"
			if p, pok := settings_path(); pok {
				plat.file_write_atomic(p, transmute([]u8)string(raw))
				s := settings_load()
				ht_chk(&bad, s.html_default == .Off && s.md_default == Md_Mode(1), fmt.tprintf("an out-of-range html_default degrades to Write (%v)", s.html_default))
				settings_save(settings_default())
			}
		}

		fmt.println("-- a reload keeps the tab's consent; a type change drops the view --")
		{
			tab := new(Document)
			if doc_open_into(tab, html1) {
				tab.md_mode = .Preview
				ht_frame(tab, time.tick_now(), &place)
				html_allow(tab)
				ok := doc_reload(tab)
				ht_chk(&bad, ok && tab.html != nil && tab.html.remote_ok, "a reload of the file keeps \"Show all images\" for the tab")
				doc_type_set(tab, .Plain, .User)
				ht_chk(&bad, tab.html == nil && tab.md_mode == .Off, fmt.tprintf("Set File Type > Plain Text frees the view and leaves Read (%v)", tab.md_mode))
				doc_close(tab)
			} else {
				ht_chk(&bad, false, "fixture: the page opens")
			}
			free(tab)
		}

		fmt.println("-- a session restore of a large tab in Read: Read, and its place --")
		{
			page := ht_page(400)
			defer delete(page)
			p := put(&files, dir, "large.html", page)
			saved_top := -1
			{
				w: App
				w.settings = settings_default()
				app_open_path(&w, p)
				d := app_active(&w)
				d.md_mode = .Preview
				t0 := time.tick_now()
				ht_frame(d, t0, &place)
				ht_job_wait(d)
				ht_frame(d, ht_ms(t0, 1), &place)
				c, cok := md_scroll_ctx(&h.gfx, &h.text, md_pdoc(d), 16, W, H, 0.5)
				b := ht_block(d, "paragraph 350 ")
				if cok && b > 0 {md_preview_scroll(d, &c, &h.text, {b, 0}, 20)}
				saved_top = d.top
				ht_chk(&bad, cok && saved_top == strings.index(page, "<p>paragraph 350 ") && saved_top > HTML_PREFIX, fmt.tprintf("fixture: Read scrolled to paragraph 350, past the 64 KB prefix (top %d)", saved_top))
				ht_chk(&bad, session_save(&w), "the session saves")
				app_destroy(&w)
			}
			r: App
			r.settings = settings_default()
			r.settings.html_default = .Off // the restore wins over the family default
			ok := session_restore(&r)
			t := app_active(&r)
			ht_chk(&bad, ok && t != nil && t.md_mode == .Preview && t.top == saved_top, fmt.tprintf("the restore brings back Read and the top (%v, top %d)", t.md_mode if t != nil else Md_Mode.Off, t.top if t != nil else -1))
			if t != nil && t.md_mode == .Preview {
				t0 := time.tick_now()
				ht_frame(t, t0, &place)
				ht_job_wait(t)
				ht_frame(t, ht_ms(t0, 1), &place)
				b := ht_block(t, "paragraph 350 ")
				got := t.html.shadow.md_top if t.html != nil && t.html.shadow != nil else Md_Anchor{}
				ht_chk(&bad, t.html != nil && !t.html.partial && b > 0 && got.block == b, fmt.tprintf("the whole page lands at the restored place, paragraph 350 (%v, want block %d)", got, b))
			}
			app_destroy(&r)
			empty: App
			app_new_scratch(&empty)
			session_save(&empty)
			app_destroy(&empty)
		}

		fmt.println("-- a link to a URL carries the external-link icon; a path does not --")
		{
			tab := ht_tab("<p><a href=\"https://example.com/a\">web</a> and <a href=\"notes.txt\">file</a> and <a href=\"mailto:x@example.com\">mail</a></p>", "C:\\nowhere\\links.html")
			defer ht_tab_close(tab)
			tab.md_mode = .Preview
			html_view_build_sync(tab)
			dump := md_dump_for_test(&h.gfx, &h.text, md_pdoc(tab), 16, 40, 960, 40, 760)
			ext: [3]int = -1
			for b in dump.blocks {
				for r in b.runs {
					k := -1
					switch r.text {
					case "web":
						k = 0
					case "file":
						k = 1
					case "mail":
						k = 2
					}
					if k >= 0 {ext[k] = 1 if .Ext in r.style else 0}
				}
			}
			ht_chk(&bad, ext == [3]int{1, 0, 1}, fmt.tprintf("https and mailto links have the icon, a path link has none, as in Markdown (%v)", ext))
		}
		return bad
	}

	@(private = "file")
	filepath_base :: proc(p: string) -> string {
		k := strings.last_index_byte(p, '\\')
		return p[k + 1:] if k >= 0 else p
	}

	// --- T6: the worker path (htmlswaptest, htmlperftest) ----------------------------

	@(private = "file")
	HT_LONG :: "with enough words in it that each paragraph is longer than the converter's map gap, so every block of this page has a pair of its own in the source map and a swap lands on it exactly, never on an earlier block that shares a pair with it; the point of the fixture is the place rules, not the map"

	// A page of `n` paragraphs, a heading every ten, one element a line. Heap: the
	// caller deletes it.
	@(private = "file")
	ht_page :: proc(n: int) -> string {
		sb := strings.builder_make()
		strings.write_string(&sb, "<html><body>\n")
		for k in 0 ..< n {
			if k % 10 == 0 {fmt.sbprintf(&sb, "<h2>Section %d</h2>\n", k / 10)}
			fmt.sbprintf(&sb, "<p>paragraph %d %s</p>\n", k, HT_LONG)
		}
		strings.write_string(&sb, "</body></html>\n")
		return strings.to_string(sb)
	}

	@(private = "file")
	ht_ms :: proc(t: time.Tick, ms: int) -> time.Tick {return time.Tick{_nsec = t._nsec + i64(ms) * 1_000_000}}

	// Wait for the tab's job to return (not to be merged). False on the timeout.
	@(private = "file")
	ht_job_wait :: proc(tab: ^Document, secs := 120.0) -> bool {
		start := time.tick_now()
		for tab.html != nil && tab.html.job.th != nil && !sync.atomic_load(&tab.html.job.done) {
			if time.duration_seconds(time.tick_since(start)) > secs {return false}
			time.sleep(time.Millisecond)
		}
		return true
	}

	// One frame of the main loop's reader work: the merge point, then the sync.
	@(private = "file")
	ht_frame :: proc(tab: ^Document, now: time.Tick, p: ^Html_Place) {
		html_view_frame(tab, now, p)
		md_preview_follow(p.gfx, p.text, tab, p.px, p.winw, p.winh, p.split)
		free_all(context.temp_allocator)
	}

	@(private = "file")
	ht_gen :: proc(tab: ^Document) -> u64 {return tab.html.gen if tab.html != nil else 0}

	// The shadow's block that starts with `needle` (a paragraph's own text).
	@(private = "file")
	ht_block :: proc(tab: ^Document, needle: string) -> int {
		if tab.html == nil || tab.html.shadow == nil {return -1}
		return strings.index(string(tab.html.shadow.html_out.md[:]), needle)
	}

	html_swap_test_run :: proc() -> int {
		bad := 0
		// The session section writes the session store: never the real one.
		if os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator) == "" {
			fmt.println("htmlswaptest: FAIL -- refusing to run without NEWTPAD_SESSION_DIR")
			os.exit(2)
		}
		was := ht_reader_on(&bad)
		defer FILE_TYPES[.Html].reader = was
		W, H :: 1200, 800
		h: Headless_Gpu
		if !headless_gpu_init(&h, W, H, "htmlswaptest") {
			ht_chk(&bad, false, "an offscreen device came up")
			return bad
		}
		defer headless_gpu_destroy(&h)
		place := Html_Place{&h.gfx, &h.text, 16, W, H, 0.5, false}
		rows := 20
		outs0 := sync.atomic_load(&html_outs_live)
		dir := ht_dir("htmlswaptest")
		defer {os.remove(dir);delete(dir)}

		fmt.println("-- first open: the 64 KB prefix on the main thread, the rest on a worker --")
		{
			page := ht_page(400)
			defer delete(page)
			tab := ht_tab(page, "C:\\nowhere\\first.html")
			defer ht_tab_close(tab)
			tab.md_mode = .Split
			// Before the first frame: no shadow, and the preview must not read the tab's
			// HTML as Markdown (spec's early-out).
			_, cok := md_scroll_ctx(&h.gfx, &h.text, md_pdoc(tab), 16, W, H, 0.5)
			dump := md_dump_for_test(&h.gfx, &h.text, md_pdoc(tab), 16, 40, 960, 40, 760)
			ht_chk(&bad, md_pdoc(tab) == tab && !cok && len(dump.blocks) == 0, fmt.tprintf("with no shadow yet the pane is empty: no scroll context, %d blocks drawn (the HTML is never drawn as Markdown)", len(dump.blocks)))
			mc, js := html_main_converts, html_jobs_started
			t0 := time.tick_now()
			ht_frame(tab, t0, &place)
			v := tab.html
			ht_chk(&bad, v != nil && v.shadow != nil && v.partial, "the first frame shows a shadow, and it is the partial prefix")
			if v != nil && v.shadow != nil {
				md := string(v.shadow.html_out.md[:])
				ht_chk(&bad, strings.has_suffix(strings.trim_right_space(md), base.HTML_NOTICE_PARTIAL), "...ending in \"Reading the rest of the file…\"")
				ht_chk(&bad, !strings.contains(md, "paragraph 399 ") && strings.contains(md, "paragraph 0 "), "...and holding the start of the page, not its end (the main thread read 64 KB, not 132)")
			}
			ht_chk(&bad, html_main_converts == mc + 1 && html_jobs_started == js + 1 && v != nil && v.job.th != nil && v.job.rev == tab.revision, fmt.tprintf("one main-thread conversion, and one job for the whole page at once (%d, %d)", html_main_converts - mc, html_jobs_started - js))
			g0 := ht_gen(tab)
			ht_chk(&bad, ht_job_wait(tab), "the job returns")
			ht_frame(tab, ht_ms(t0, 1), &place)
			ht_chk(&bad, !v.partial && v.built_rev == tab.revision && ht_gen(tab) == g0 + 1 && ht_block(tab, "paragraph 399 ") > 0, "the next frame swaps the whole page in (not partial, current revision, one gen)")
			ht_chk(&bad, html_main_converts == mc + 1, fmt.tprintf("...and the main thread converted nothing more (%d main conversions)", html_main_converts - mc))
			ht_frame(tab, ht_ms(t0, 500), &place)
			ht_chk(&bad, html_jobs_started == js + 1 && ht_gen(tab) == g0 + 1, "a current shadow starts no job and swaps nothing")

			small := ht_tab("<h1>Small</h1><p>all of it fits the prefix</p>", "C:\\nowhere\\small.html")
			defer ht_tab_close(small)
			small.md_mode = .Preview
			js = html_jobs_started
			ht_frame(small, t0, &place)
			ht_chk(&bad, small.html != nil && small.html.shadow != nil && !small.html.partial && small.html.job.th == nil && html_jobs_started == js, "a page under 64 KB is whole after the first frame, and gets no job")
			plain := ht_tab("# md\n", "C:\\nowhere\\plain.md")
			defer ht_tab_close(plain)
			plain.md_mode = .Split
			ht_frame(plain, t0, &place)
			ht_chk(&bad, plain.html == nil && !html_unready(plain), "a Markdown tab gets no reader and is never 'unready'")
		}

		fmt.println("-- the debounce: a job starts 60 ms after the last edit, never per keystroke --")
		{
			page := ht_page(60)
			defer delete(page)
			tab := ht_tab(page, "C:\\nowhere\\debounce.html")
			defer ht_tab_close(tab)
			tab.md_mode = .Split
			t0 := time.tick_now()
			ht_frame(tab, t0, &place)
			js := html_jobs_started
			at := strings.index(page, "paragraph 5 ") + 3
			t := 0
			for k in 0 ..< 20 {
				doc_replace_range(tab, at + k, 0, transmute([]u8)string("x"))
				t = 100 + k * 10
				ht_frame(tab, ht_ms(t0, t), &place)
			}
			ht_chk(&bad, html_jobs_started == js, fmt.tprintf("twenty edits 10 ms apart start no job (%d)", html_jobs_started - js))
			ht_frame(tab, ht_ms(t0, t + 59), &place)
			ht_chk(&bad, html_jobs_started == js, "...nor does a frame 59 ms after the last")
			ht_frame(tab, ht_ms(t0, t + 60), &place)
			ht_chk(&bad, html_jobs_started == js + 1 && tab.html.job.rev == tab.revision, "...and a frame 60 ms after it starts one job, for the current revision")
			ms, wok := html_view_wait_ms(tab, ht_ms(t0, t + 60))
			ht_chk(&bad, wok && ms >= 16 && ms <= 50, fmt.tprintf("while it runs the frame loop wakes every 16-50 ms, not every 5 (%d)", ms))
			ht_job_wait(tab)
			ht_frame(tab, ht_ms(t0, t + 61), &place)
			ht_chk(&bad, tab.html.built_rev == tab.revision && strings.contains(string(tab.html.shadow.html_out.md[:]), "parxxxxxxxxxxxxxxxxxxxxagraph 5 "), "the job's result is the edited text, swapped in")
		}

		fmt.println("-- a newer edit cancels the running job, and the old job really stops --")
		{
			page := ht_page(75_000) // ~24 MB
			defer delete(page)
			tab := ht_tab(page, "C:\\nowhere\\cancel.html")
			defer ht_tab_close(tab)
			tab.md_mode = .Split
			t0 := time.tick_now()
			ht_frame(tab, t0, &place)
			v := tab.html
			c0, f0, js := sync.atomic_load(&html_jobs_canceled), sync.atomic_load(&html_jobs_finished), html_jobs_started
			g0 := ht_gen(tab)
			doc_replace_range(tab, 10, 0, transmute([]u8)string("x"))
			html_view_frame(tab, ht_ms(t0, 1), &place)
			tc := time.tick_now()
			ok := ht_job_wait(tab)
			lat := time.duration_milliseconds(time.tick_since(tc))
			ht_chk(&bad, ok && v.job.out == nil && sync.atomic_load(&html_jobs_canceled) == c0 + 1 && sync.atomic_load(&html_jobs_finished) == f0, fmt.tprintf("the old job ended CANCELED: no result, one cancel, no finish (canceled +%d, finished +%d)", sync.atomic_load(&html_jobs_canceled) - c0, sync.atomic_load(&html_jobs_finished) - f0))
			ht_chk(&bad, lat < 100, fmt.tprintf("...within %.1f ms of the edit's frame (a block of work, not the page)", lat))
			ht_frame(tab, ht_ms(t0, 2), &place)
			ht_chk(&bad, ht_gen(tab) == g0 && v.partial && html_jobs_started == js, "nothing was swapped, and no job starts inside the debounce")
			ht_frame(tab, ht_ms(t0, 61), &place)
			ht_chk(&bad, html_jobs_started == js + 1 && v.job.rev == tab.revision, "after the debounce one new job runs for the new revision")
			tb := time.tick_now()
			ht_job_wait(tab)
			full := time.duration_milliseconds(time.tick_since(tb))
			ht_frame(tab, ht_ms(t0, 62), &place)
			ht_chk(&bad, !v.partial && v.built_rev == tab.revision && ht_gen(tab) == g0 + 1 && sync.atomic_load(&html_jobs_finished) == f0 + 1, "...and it lands: one finish, one swap, the whole page")
			fmt.printfln("       (cancel latency %.1f ms; the whole 24 MB page converts in %.0f ms)", lat, full)
		}

		fmt.println("-- a swap waits while a preview selection drag is on, then lands --")
		{
			page := ht_page(60)
			defer delete(page)
			tab := ht_tab(page, "C:\\nowhere\\drag.html")
			defer ht_tab_close(tab)
			tab.md_mode = .Split
			t0 := time.tick_now()
			ht_frame(tab, t0, &place)
			doc_replace_range(tab, strings.index(page, "paragraph 7 "), 0, transmute([]u8)string("Q"))
			rev1 := tab.revision
			ht_frame(tab, ht_ms(t0, 10), &place)
			ht_frame(tab, ht_ms(t0, 70), &place)
			ht_job_wait(tab)
			v := tab.html
			want := v.job.out
			g0, d0, js := ht_gen(tab), html_swaps_deferred, html_jobs_started
			v.shadow.md_sel_on, v.shadow.md_sel_drag = true, true
			ht_frame(tab, ht_ms(t0, 80), &place)
			ht_chk(&bad, ht_gen(tab) == g0 && html_swaps_deferred == d0 + 1 && v.job.out == want && want != nil, "during the drag the finished result waits: no swap, the result kept")
			doc_replace_range(tab, strings.index(page, "paragraph 9 "), 0, transmute([]u8)string("R"))
			ht_frame(tab, ht_ms(t0, 100), &place)
			ht_frame(tab, ht_ms(t0, 300), &place)
			ht_chk(&bad, html_jobs_started == js && ht_gen(tab) == g0, "...and a later edit does not restart the job while it waits")
			v.shadow.md_sel_drag = false
			ht_frame(tab, ht_ms(t0, 301), &place)
			ht_chk(&bad, ht_gen(tab) == g0 + 1 && v.shadow.html_out == want && v.built_rev == rev1, "the drag ends: the waiting result lands -- the same Html_Out, from the revision it was converted at")
			ht_chk(&bad, !v.shadow.md_sel_on, "...and the new shadow has no selection")
			ht_frame(tab, ht_ms(t0, 400), &place)
			ht_chk(&bad, html_jobs_started == js + 1, "...and the edit made during the drag gets its own job next")
			ht_job_wait(tab)
			ht_frame(tab, ht_ms(t0, 401), &place)
			ht_chk(&bad, v.built_rev == tab.revision, "...which lands too")
		}

		fmt.println("-- a context-menu target from before a swap is refused after it --")
		{
			page := ht_page(400)
			defer delete(page)
			a: App
			defer app_destroy(&a)
			tab := ht_tab(page, "C:\\nowhere\\menu.html")
			a.active = app_add(&a, tab)
			tab.md_mode = .Split
			t0 := time.tick_now()
			ht_frame(tab, t0, &place)
			s := md_pdoc(tab)
			s.md_sel_on, s.md_sel_a, s.md_sel_b = true, {block = 0, span = 0, off = 0}, {block = 0, span = 0, off = 3}
			a.menu.target = {surface = .Preview, doc_gen = tab.gen, epoch = tab.offset_epoch, v = Preview_Target{s.md_sel_a, s.md_sel_b, s.md_sel_on, html_gen(tab)}}
			ht_chk(&bad, menu_target_valid(&a), "fixture: the target is valid before the swap")
			ep := tab.offset_epoch
			ht_job_wait(tab)
			ht_frame(tab, ht_ms(t0, 1), &place)
			ht_chk(&bad, tab.offset_epoch == ep && !tab.html.partial, "the whole page swapped in with no edit (the tab's epoch did not move)")
			ht_chk(&bad, !menu_target_valid(&a), "...and the target from the prefix is refused, by the shadow's gen alone")
		}

		fmt.println("-- typing in Split keeps the reader's place: block and px --")
		{
			page := ht_page(60)
			defer delete(page)
			tab := ht_tab(page, "C:\\nowhere\\place.html")
			defer ht_tab_close(tab)
			tab.md_mode = .Split
			t0 := time.tick_now()
			ht_frame(tab, t0, &place)
			s := tab.html.shadow
			c, cok := md_scroll_ctx(&h.gfx, &h.text, s, 16, W, H, 0.5)
			b30 := ht_block(tab, "paragraph 30 ")
			ht_chk(&bad, cok && b30 > 0, "fixture: a scroll context, and paragraph 30's block")
			if cok {
				md_preview_scroll(tab, &c, &h.text, {b30, 7}, rows)
				ht_chk(&bad, s.md_top == Md_Anchor{b30, 7}, "fixture: the reader is 7 px into paragraph 30")
				// An edit BEFORE the top block: its source offset moves by the edit.
				doc_replace_range(tab, strings.index(page, "paragraph 5 ") + 3, 0, transmute([]u8)string("ZZ"))
				ht_frame(tab, ht_ms(t0, 10), &place)
				ht_frame(tab, ht_ms(t0, 70), &place)
				ht_job_wait(tab)
				ht_frame(tab, ht_ms(t0, 71), &place)
				s2 := tab.html.shadow
				b30 = ht_block(tab, "paragraph 30 ")
				ht_chk(&bad, s2 != s && s2.md_top == Md_Anchor{b30, 7}, fmt.tprintf("an edit above it: the new shadow is at paragraph 30, still 7 px in (%v, want block %d)", s2.md_top, b30))
				// An edit INSIDE the top block, after its start: the block's start is
				// unchanged, so the px is too.
				doc_replace_range(tab, strings.index(page, "paragraph 30 ") + 2 + 5, 0, transmute([]u8)string("YY"))
				ht_frame(tab, ht_ms(t0, 100), &place)
				ht_frame(tab, ht_ms(t0, 160), &place)
				ht_job_wait(tab)
				ht_frame(tab, ht_ms(t0, 161), &place)
				s3 := tab.html.shadow
				ht_chk(&bad, s3 != s2 && s3.md_top == Md_Anchor{b30, 7} && strings.contains(string(s3.html_out.md[:]), "paragYYraph 30 "), fmt.tprintf("an edit inside it: still paragraph 30, still 7 px in (%v)", s3.md_top))
			}
		}

		// Put the reader at the top of paragraph `n` through the preview's own scroll
		// (the editor follows it: tab.top and md_sync_top name that paragraph's line).
		at_para :: proc(tab: ^Document, h: ^Headless_Gpu, n: int, W, H: f32, rows: int) -> bool {
			c, cok := md_scroll_ctx(&h.gfx, &h.text, md_pdoc(tab), 16, W, H, 0.5)
			b := ht_block(tab, fmt.tprintf("paragraph %d ", n))
			if !cok || b <= 0 {return false}
			md_preview_scroll(tab, &c, &h.text, {b, 0}, rows)
			return md_pdoc(tab).md_top == Md_Anchor{b, 0}
		}
		// Run frames until the edit's job has landed.
		land :: proc(tab: ^Document, t0: time.Tick, ms: ^int, p: ^Html_Place) {
			ms^ += 10;ht_frame(tab, ht_ms(t0, ms^), p)
			ms^ += 60;ht_frame(tab, ht_ms(t0, ms^), p)
			ht_job_wait(tab)
			ms^ += 1;ht_frame(tab, ht_ms(t0, ms^), p)
		}

		fmt.println("-- edits on both sides of the reader's place (one debounce): the place comes from the editor --")
		{
			page := ht_page(60)
			defer delete(page)
			tab := ht_tab(page, "C:\\nowhere\\straddle.html")
			defer ht_tab_close(tab)
			tab.md_mode = .Split
			t0 := time.tick_now()
			ms := 0
			ht_frame(tab, t0, &place)
			ht_chk(&bad, at_para(tab, &h, 30, W, H, rows), "fixture: the reader is at paragraph 30")
			doc_replace_range(tab, strings.index(page, "paragraph 5 ") + 3, 0, transmute([]u8)string("A"))
			doc_replace_range(tab, strings.index(page, "paragraph 50 ") + 1 + 3, 0, transmute([]u8)string("B"))
			// The editor did not move: its top is still paragraph 30's line, mirrored.
			tab.top = strings.index(page, "<p>paragraph 30 ") + 1
			tab.md_sync_top = tab.top
			land(tab, t0, &ms, &place)
			b30 := ht_block(tab, "paragraph 30 ")
			got := tab.html.shadow.md_top
			ht_chk(&bad, tab.html.built_rev == tab.revision && got.block == b30, fmt.tprintf("the new shadow is at paragraph 30, not at the first edit (%v, want block %d; paragraph 5 is %d)", got, b30, ht_block(tab, "parAagraph 5 ")))
		}

		fmt.println("-- undo and redo: nothing is carried across a whole-buffer swap; the place comes from the editor --")
		{
			page := ht_page(60)
			defer delete(page)
			tab := ht_tab(page, "C:\\nowhere\\undo.html")
			defer ht_tab_close(tab)
			tab.md_mode = .Split
			t0 := time.tick_now()
			ms := 0
			ht_frame(tab, t0, &place)
			ht_chk(&bad, at_para(tab, &h, 30, W, H, rows), "fixture: the reader is at paragraph 30")
			a := strings.index(page, "<p>paragraph 0 ")
			z := strings.index(page, "<p>paragraph 10 ")
			// Paragraphs 0-9 deleted (above the place), and the delete undone inside
			// the same debounce: the edit record says "moved up by D", the buffer did not.
			doc_replace_range(tab, a, z - a, nil)
			ms += 10;ht_frame(tab, ht_ms(t0, ms), &place)
			doc_undo(tab)
			tab.top = strings.index(page, "<p>paragraph 30 ")
			tab.md_sync_top = tab.top
			land(tab, t0, &ms, &place)
			got := tab.html.shadow.md_top
			ht_chk(&bad, string(tab.html.shadow.html_out.md[:]) != "" && got.block == ht_block(tab, "paragraph 30 "), fmt.tprintf("undo: the new shadow is at paragraph 30 (%v, want block %d; paragraph 20 is %d)", got, ht_block(tab, "paragraph 30 "), ht_block(tab, "paragraph 20 ")))
			// Redo puts the delete back with no edit record at all.
			doc_redo(tab)
			tab.top = strings.index(page, "<p>paragraph 30 ") - (z - a)
			tab.md_sync_top = tab.top
			land(tab, t0, &ms, &place)
			got = tab.html.shadow.md_top
			ht_chk(&bad, ht_block(tab, "paragraph 5 ") < 0 && got.block == ht_block(tab, "paragraph 30 "), fmt.tprintf("redo: the new shadow is at paragraph 30 (%v, want block %d; paragraph 40 is %d)", got, ht_block(tab, "paragraph 30 "), ht_block(tab, "paragraph 40 ")))
		}

		fmt.println("-- a refused read: the page is shown, kept stale, and read again after a backoff --")
		{
			page := ht_page(60)
			defer delete(page)
			tab := ht_tab(page, "C:\\nowhere\\fault.html")
			defer ht_tab_close(tab)
			tab.md_mode = .Split
			t0 := time.tick_now()
			ht_frame(tab, t0, &place)
			doc_replace_range(tab, strings.index(page, "paragraph 5 ") + 3, 0, transmute([]u8)string("F"))
			html_test_fault_next = true
			ms := 0
			land(tab, t0, &ms, &place)
			v := tab.html
			ht_chk(&bad, v.shadow.html_out.truncated == .Read_Fault && v.built_rev == tab.revision && v.faults == 1, fmt.tprintf("the refused read is swapped in, with its notice (%v, faults %d)", v.shadow.html_out.truncated, v.faults))
			js := html_jobs_started
			wms, wok := html_view_wait_ms(tab, ht_ms(t0, ms + 400))
			ht_chk(&bad, wok && wms >= 590 && wms <= 600, fmt.tprintf("...the frame loop wakes when the 1 s backoff ends (%d ms left at 400 ms)", wms))
			ht_frame(tab, ht_ms(t0, ms + 999), &place)
			ht_chk(&bad, html_jobs_started == js, "...no job inside the backoff")
			ht_frame(tab, ht_ms(t0, ms + 1000), &place)
			ht_chk(&bad, html_jobs_started == js + 1, "...one job when it ends, with no edit")
			ht_job_wait(tab)
			ht_frame(tab, ht_ms(t0, ms + 1001), &place)
			ht_chk(&bad, v.shadow.html_out.truncated == .None && v.faults == 0 && strings.contains(string(v.shadow.html_out.md[:]), "parFagraph 5 ") && ht_block(tab, "paragraph 59 ") > 0, "...and the whole page lands")
			_, wok = html_view_wait_ms(tab, ht_ms(t0, ms + 5000))
			ht_chk(&bad, !wok, "...after which nothing wakes the loop")
		}

		fmt.println("-- a job that has run for the debounce is let land; the next edit's job follows it --")
		{
			page := ht_page(75_000) // ~24 MB: the job is still running at the edit
			defer delete(page)
			tab := ht_tab(page, "C:\\nowhere\\grow.html")
			defer ht_tab_close(tab)
			tab.md_mode = .Split
			t0 := time.tick_now()
			ht_frame(tab, t0, &place)
			v := tab.html
			c0, f0 := sync.atomic_load(&html_jobs_canceled), sync.atomic_load(&html_jobs_finished)
			r0 := tab.revision
			doc_replace_range(tab, 10, 0, transmute([]u8)string("x"))
			ht_frame(tab, ht_ms(t0, 100), &place)
			ht_job_wait(tab)
			ht_chk(&bad, sync.atomic_load(&html_jobs_finished) == f0 + 1 && sync.atomic_load(&html_jobs_canceled) == c0, fmt.tprintf("an edit 100 ms into the job does not cancel it (finished +%d, canceled +%d)", sync.atomic_load(&html_jobs_finished) - f0, sync.atomic_load(&html_jobs_canceled) - c0))
			ht_frame(tab, ht_ms(t0, 101), &place)
			ht_chk(&bad, !v.partial && v.built_rev == r0 && ht_block(tab, "paragraph 74999 ") > 0, "...it lands: the whole page, one revision old")
			js := html_jobs_started
			ht_frame(tab, ht_ms(t0, 160), &place)
			ht_chk(&bad, html_jobs_started == js + 1 && v.job.rev == tab.revision, "...and the edit's own job starts after the debounce")
			ht_job_wait(tab)
			ht_frame(tab, ht_ms(t0, 161), &place)
			ht_chk(&bad, v.built_rev == tab.revision, "...and lands too")
		}

		fmt.println("-- a swap waits while the preview's scrollbar thumb is dragged --")
		{
			page := ht_page(60)
			defer delete(page)
			tab := ht_tab(page, "C:\\nowhere\\thumb.html")
			defer ht_tab_close(tab)
			tab.md_mode = .Split
			t0 := time.tick_now()
			ht_frame(tab, t0, &place)
			doc_replace_range(tab, strings.index(page, "paragraph 7 "), 0, transmute([]u8)string("T"))
			ht_frame(tab, ht_ms(t0, 10), &place)
			ht_frame(tab, ht_ms(t0, 70), &place)
			ht_job_wait(tab)
			g0, d0 := ht_gen(tab), html_swaps_deferred
			held := place
			held.hold = true
			ht_frame(tab, ht_ms(t0, 80), &held)
			ht_chk(&bad, ht_gen(tab) == g0 && html_swaps_deferred == d0 + 1 && tab.html.job.out != nil, "during the thumb drag the result waits")
			ht_frame(tab, ht_ms(t0, 81), &place)
			ht_chk(&bad, ht_gen(tab) == g0 + 1 && tab.html.built_rev == tab.revision, "...and lands when it ends")
		}

		fmt.println("-- the frame loop's wait has the frame's own gate --")
		{
			page := ht_page(60)
			defer delete(page)
			tab := ht_tab(page, "C:\\nowhere\\gate.html")
			defer ht_tab_close(tab)
			tab.md_mode = .Split
			t0 := time.tick_now()
			ht_frame(tab, t0, &place)
			doc_replace_range(tab, strings.index(page, "paragraph 7 "), 0, transmute([]u8)string("G"))
			ht_frame(tab, ht_ms(t0, 10), &place)
			_, ok1 := html_view_wait_ms(tab, ht_ms(t0, 20))
			FILE_TYPES[.Html].reader = .None
			_, ok2 := html_view_wait_ms(tab, ht_ms(t0, 20))
			FILE_TYPES[.Html].reader = .Html
			ht_chk(&bad, ok1 && !ok2, fmt.tprintf("a stale shadow wakes the loop for its debounce (%v); with the reader off for the type, nothing does (%v)", ok1, ok2))
		}

		fmt.println("-- folds: the converter writes no foldable callout, so no swap has one to lose --")
		{
			src := "<blockquote><p>[!note]- Folded title</p><p>body</p></blockquote><blockquote>[!todo]+ open</blockquote><p>[!tip]- x</p>"
			tab := ht_tab(src, "C:\\nowhere\\fold.html")
			defer ht_tab_close(tab)
			tab.md_mode = .Preview
			html_view_build_sync(tab)
			dump := md_dump_for_test(&h.gfx, &h.text, md_pdoc(tab), 16, 40, 960, 40, 760)
			titles := 0
			for b in dump.blocks {if b.ctitle {titles += 1}}
			fmt.printfln("  note the shadow: %q", string(md_pdoc(tab).html_out.md[:]))
			ht_chk(&bad, len(dump.blocks) >= 3 && titles == 0, fmt.tprintf("`[!note]-` in a quote is text, not a callout title (%d blocks, %d callout titles)", len(dump.blocks), titles))
		}

		fmt.println("-- a session restore of a large tab in Read: the place comes from the editor, not the prefix --")
		{
			page := ht_page(400)
			defer delete(page)
			p := fmt.aprintf("%s\\restore.html", dir)
			_ = os.write_entire_file(p, transmute([]u8)page)
			defer {os.remove(p);delete(p)}
			saved_top := -1
			{
				w: App
				defer app_destroy(&w)
				d := new(Document)
				if !doc_open_into(d, p) {
					ht_chk(&bad, false, "fixture: the page opens")
					free(d)
				} else {
					w.active = app_add(&w, d)
					d.md_mode = .Preview
					t0 := time.tick_now()
					ht_frame(d, t0, &place)
					ht_job_wait(d)
					ht_frame(d, ht_ms(t0, 1), &place)
					c, cok := md_scroll_ctx(&h.gfx, &h.text, md_pdoc(d), 16, W, H, 0.5)
					b := ht_block(d, "paragraph 350 ")
					if cok && b > 0 {md_preview_scroll(d, &c, &h.text, {b, 0}, rows)}
					saved_top = d.top
					ht_chk(&bad, cok && saved_top == strings.index(page, "<p>paragraph 350 ") && saved_top > HTML_PREFIX, fmt.tprintf("fixture: scrolling the shadow put the tab's top past the prefix, on paragraph 350's line (%d)", saved_top))
					ht_chk(&bad, session_save(&w), "the session saves")
				}
			}
			r: App
			defer app_destroy(&r)
			ok := session_restore(&r)
			t := app_active(&r)
			ht_chk(&bad, ok && t != nil && t.path == p && t.md_mode == .Preview && t.top == saved_top, fmt.tprintf("the restore brings back Read and the top (%v, top %d)", t.md_mode if t != nil else Md_Mode.Off, t.top if t != nil else -1))
			if t != nil && t.path == p {
				t0 := time.tick_now()
				ht_frame(t, t0, &place)
				ht_chk(&bad, t.html != nil && t.html.partial && t.top == saved_top, "the first frame shows the prefix, and the tab's top is untouched by its clamp")
				ht_job_wait(t)
				ht_frame(t, ht_ms(t0, 1), &place)
				b := ht_block(t, "paragraph 350 ")
				got := t.html.shadow.md_top if t.html != nil && t.html.shadow != nil else Md_Anchor{}
				ht_chk(&bad, !t.html.partial && b > 0 && got.block == b, fmt.tprintf("the whole page lands at the restored place: paragraph 350 (%v, want block %d)", got, b))
			}
		}

		fmt.println("-- lifetime with a job in flight: close, reload, type change, exit --")
		{
			page := ht_page(75_000) // ~24 MB: the job is still running when each step comes
			defer delete(page)
			bp := fmt.aprintf("%s\\big.html", dir)
			_ = os.write_entire_file(bp, transmute([]u8)page)
			defer {os.remove(bp);delete(bp)}
			o0 := sync.atomic_load(&html_outs_live)
			// A close.
			{
				tab := ht_tab(page, "C:\\nowhere\\close.html")
				tab.md_mode = .Split
				ht_frame(tab, time.tick_now(), &place)
				c0 := sync.atomic_load(&html_jobs_canceled)
				running := tab.html.job.th != nil && !sync.atomic_load(&tab.html.job.done)
				tc := time.tick_now()
				ht_tab_close(tab)
				ms := time.duration_milliseconds(time.tick_since(tc))
				ht_chk(&bad, running && sync.atomic_load(&html_jobs_canceled) == c0 + 1 && ms < 200, fmt.tprintf("closing the tab cancels and joins its running job in %.1f ms", ms))
			}
			// A result that finished but no frame merged.
			{
				small := ht_page(400)
				defer delete(small)
				tab := ht_tab(small, "C:\\nowhere\\unmerged.html")
				tab.md_mode = .Split
				ht_frame(tab, time.tick_now(), &place)
				ht_job_wait(tab)
				done := tab.html.job.out != nil
				ht_tab_close(tab)
				ht_chk(&bad, done && sync.atomic_load(&html_outs_live) == o0, fmt.tprintf("a finished, unmerged result is freed with the tab (%d Html_Outs live, want %d)", sync.atomic_load(&html_outs_live), o0))
			}
			// A reload: doc_reload replaces the Document; the file is over the file
			// source threshold, so the worker reads it through a held file source.
			{
				tab := new(Document)
				if doc_open_into(tab, bp) {
					tab.md_mode = .Split
					ht_chk(&bad, doc_is_file_backed(tab), "fixture: the 24 MB page is read through a file source")
					ht_frame(tab, time.tick_now(), &place)
					c0, mc := sync.atomic_load(&html_jobs_canceled), html_main_converts
					running := tab.html != nil && tab.html.job.th != nil && !sync.atomic_load(&tab.html.job.done)
					rok := doc_reload(tab)
					ht_chk(&bad, running && rok && tab.html == nil && sync.atomic_load(&html_jobs_canceled) == c0 + 1, "a reload cancels the job and frees the reader with the old Document")
					tab.md_mode = .Split
					ht_frame(tab, time.tick_now(), &place)
					ht_chk(&bad, tab.html != nil && tab.html.partial && html_main_converts == mc + 1 && tab.html.job.th != nil, "...and the reloaded tab starts over: a prefix and a new job")
					// A type change away from Html with that job running.
					c0 = sync.atomic_load(&html_jobs_canceled)
					doc_type_set(tab, .Plain, .User)
					ht_chk(&bad, tab.html == nil && sync.atomic_load(&html_jobs_canceled) == c0 + 1, "a type change away from Html cancels the job and frees the reader")
					doc_close(tab)
				} else {
					ht_chk(&bad, false, "fixture: the 24 MB page opens")
				}
				free(tab)
			}
			// The exit: app_destroy closes every tab; a running job must not hold it.
			{
				a: App
				tab := ht_tab(page, "C:\\nowhere\\exit.html")
				a.active = app_add(&a, tab)
				tab.md_mode = .Split
				ht_frame(tab, time.tick_now(), &place)
				c0 := sync.atomic_load(&html_jobs_canceled)
				running := tab.html.job.th != nil && !sync.atomic_load(&tab.html.job.done)
				tc := time.tick_now()
				app_destroy(&a)
				ms := time.duration_milliseconds(time.tick_since(tc))
				ht_chk(&bad, running && sync.atomic_load(&html_jobs_canceled) == c0 + 1 && ms < 200, fmt.tprintf("the exit's teardown cancels the running job and is done in %.1f ms", ms))
			}
			ht_chk(&bad, sync.atomic_load(&html_outs_live) == o0, fmt.tprintf("every Html_Out allocated in this section was freed (%d live, want %d)", sync.atomic_load(&html_outs_live), o0))
		}
		ht_chk(&bad, sync.atomic_load(&html_outs_live) == outs0, fmt.tprintf("every Html_Out of the mode was freed (%d live, want %d)", sync.atomic_load(&html_outs_live), outs0))
		return bad
	}

	// --- htmlperftest ---------------------------------------------------------------
	//
	// Spec the design. The timing budgets are ASSERTED IN AN OPTIMIZED BUILD (`build.bat
	// release tests`) and only reported in a debug build, as langperftest gates its
	// byte loops: these are byte loops under Odin's bounds checks, several times
	// slower in debug, and a gate scaled to that measures the machine. The Read
	// scroll frame is the exception: it is mdperftest's frame (DirectWrite and D3D
	// calls, ~1.1x in debug), so it takes mdperftest's gate and its DEBUG_MULT.
	// The release exe growth (61,440 bytes) is measured by hand, not here.

	html_perf_test_run :: proc() -> int {
		bad := 0
		was := ht_reader_on(&bad)
		defer FILE_TYPES[.Html].reader = was
		W, H :: 1340, 800
		h: Headless_Gpu
		if !headless_gpu_init(&h, W, H, "htmlperftest") {
			ht_chk(&bad, false, "an offscreen device came up")
			return bad
		}
		defer headless_gpu_destroy(&h)
		saved_theme, saved_scale := g_theme, UI_SCALE
		g_theme, UI_SCALE = theme_dark(), 1
		defer {g_theme, UI_SCALE = saved_theme, saved_scale}
		place := Html_Place{&h.gfx, &h.text, BASE_PX, W, H, 0.5, false}
		build := "debug: reported, not gated" if NEWTPAD_DEBUG else "-o:speed"
		gate :: proc(bad: ^int, what: string, got, budget: f64, unit: string, below := true) {
			ok := got <= budget if below else got >= budget
			when NEWTPAD_DEBUG {
				fmt.printfln("  note %s: %.3f %s (budget %s %.1f %s; debug build, not gated)", what, got, unit, "<=" if below else ">=", budget, unit)
			} else {
				ht_chk(bad, ok, fmt.tprintf("%s: %.3f %s (budget %s %.1f %s)", what, got, unit, "<=" if below else ">=", budget, unit))
			}
		}

		fmt.printfln("-- the first-open prefix, on the main thread (%s) --", build)
		{
			page := ht_page(400)
			defer delete(page)
			// 511 open <div> and then unmatched end tags to 64 KB: review #10's input.
			sb := strings.builder_make()
			defer strings.builder_destroy(&sb)
			for _ in 0 ..< 511 {strings.write_string(&sb, "<div>")}
			for strings.builder_len(sb) < HTML_PREFIX + 1024 {strings.write_string(&sb, "</x>")}
			names := [2]string{"64 KB of a typical page", "64 KB of unmatched end tags"}
			for src, k in ([2]string{page, strings.to_string(sb)}) {
				best := max(f64)
				for _ in 0 ..< 5 {
					tab := ht_tab(src, "C:\\nowhere\\perf.html")
					tab.md_mode = .Split
					t0 := time.tick_now()
					html_view_frame(tab, t0, &place)
					best = min(best, time.duration_milliseconds(time.tick_since(t0)))
					ht_tab_close(tab)
					free_all(context.temp_allocator)
				}
				gate(&bad, names[k], best, 2, "ms")
			}
		}

		// The worker's time from start to done, over a page held in memory.
		job_ms :: proc(place: ^Html_Place, src: string) -> (ms: f64, out_len: int) {
			tab := ht_tab(src, "C:\\nowhere\\perf.html")
			defer ht_tab_close(tab)
			tab.md_mode = .Split
			html_view_frame(tab, time.tick_now(), place)
			html_job_stop(&tab.html.job) // the first-open job: stopped, so the page is converted once
			t0 := time.tick_now()
			html_job_start(tab, time.tick_now())
			for !sync.atomic_load(&tab.html.job.done) {}
			ms = time.duration_milliseconds(time.tick_since(t0))
			out_len = len(tab.html.job.out.md) if tab.html.job.out != nil else -1
			return
		}

		fmt.printfln("-- the worker (%s) --", build)
		{
			page := ht_page(825) // ~256 KB
			defer delete(page)
			best := max(f64)
			for _ in 0 ..< 5 {
				ms, _ := job_ms(&place, page)
				best = min(best, ms)
				free_all(context.temp_allocator)
			}
			gate(&bad, fmt.tprintf("a %d KB page, start to done", len(page) / 1024), best, 5, "ms")
			// 100 MB minified: one line of markup-heavy text, so the shadow stays
			// under HTML_OUT_CAP and the whole source is converted.
			UNIT :: "<div class=\"c\"><span>alpha</span> <b>beta</b> <i>gamma</i> <a name=\"\">delta</a></div>"
			N :: 100 * 1024 * 1024
			mb := make([]u8, N)
			defer delete(mb)
			for i := 0; i < N; i += len(UNIT) {copy(mb[i:], UNIT)}
			ms, out_len := job_ms(&place, string(mb))
			// One run more when the first misses: the best of two (see the typing gate).
			if f64(N) / (1 << 20) / (ms / 1000) < 60 {
				ms2, _ := job_ms(&place, string(mb))
				ms = min(ms, ms2)
			}
			ht_chk(&bad, out_len > 0 && out_len < base.HTML_OUT_CAP, fmt.tprintf("fixture: the 100 MB page converts whole (%d MB of shadow)", out_len >> 20))
			// 60 MB/s, not the spec's first 100: the owner's decision at T7 (spec,
			// "Budgets amended"), after 72 MB/s measured with favor_size kept.
			gate(&bad, "100 MB minified, throughput", f64(N) / (1 << 20) / (ms / 1000), 60, "MB/s", below = false)
			// The same bytes through html_to_md alone, with no view and no thread: says
			// whether a miss above is the converter's or the job's.
			{
				o: base.Html_Out
				t0 := time.tick_now()
				base.html_to_md(base.html_source_bytes(&mb), {}, nil, &o)
				d := time.duration_milliseconds(time.tick_since(t0))
				base.html_out_destroy(&o)
				fmt.printfln("  note ...html_to_md alone over the same bytes: %.1f MB/s", f64(N) / (1 << 20) / (d / 1000))
			}
			free_all(context.temp_allocator)
		}

		fmt.printfln("-- typing in Split, wall clock (%s) --", build)
		{
			page := ht_page(650) // ~200 KB
			defer delete(page)
			tab := ht_tab(page, "C:\\nowhere\\type.html")
			defer ht_tab_close(tab)
			tab.md_mode = .Split
			html_view_frame(tab, time.tick_now(), &place)
			ht_job_wait(tab)
			html_view_frame(tab, time.tick_now(), &place)
			// Each measure is the worst of 5 keystrokes, and that set of 5 runs up to 3
			// times: a measure counts its BEST set. A regression is slow in every set; a
			// sweep running other modes beside this one makes one set slow, not three
			// (T6 review NIT). The budgets themselves are unchanged.
			worst_frame, swap_ms, wall := max(f64), max(f64), max(f64)
			for attempt in 0 ..< 3 {
				a_frame, a_swap, a_wall := 0.0, 0.0, 0.0
				for k in 0 ..< 5 {
					doc_replace_range(tab, strings.index(page, "paragraph 300 ") + k, 0, transmute([]u8)string("k"))
					g := tab.html.gen
					t0 := time.tick_now()
					for tab.html.built_rev != tab.revision {
						f0 := time.tick_now()
						html_view_frame(tab, time.tick_now(), &place)
						f := time.duration_milliseconds(time.tick_since(f0))
						if tab.html.gen != g {a_swap = max(a_swap, f)} else {a_frame = max(a_frame, f)}
						md_preview_follow(&h.gfx, &h.text, tab, BASE_PX, W, H, 0.5)
						free_all(context.temp_allocator)
						if time.duration_seconds(time.tick_since(t0)) > 30 {break}
						time.sleep(time.Millisecond)
					}
					a_wall = max(a_wall, time.duration_milliseconds(time.tick_since(t0)))
				}
				worst_frame, swap_ms, wall = min(worst_frame, a_frame), min(swap_ms, a_swap), min(wall, a_wall)
				fmt.printfln("  note set %d: wall %.1f ms, frame %.3f ms, swap %.3f ms", attempt + 1, a_wall, a_frame, a_swap)
				if wall <= 100 && worst_frame <= 1 && swap_ms <= 2 {break}
			}
			gate(&bad, "keystroke to preview updated, 200 KB page, worst of 5", wall, 100, "ms")
			gate(&bad, "main-thread work in a frame that does not swap, worst", worst_frame, 1, "ms")
			// 2 ms, not the spec's first 0.5: the owner's decision at T7, after
			// 0.78-1.27 ms measured; every anchor producer still ends in md_scroll_clamp.
			gate(&bad, "the swap frame (constructor + place), worst", swap_ms, 2, "ms")
		}

		fmt.println("-- a Read scroll frame on a converted 10 MB page (mdperftest's frame gate) --")
		{
			page := ht_page(31_000) // ~10 MB
			defer delete(page)
			tab := ht_tab(page, "C:\\nowhere\\read.html")
			defer ht_tab_close(tab)
			tab.md_mode = .Preview
			html_view_frame(tab, time.tick_now(), &place)
			ht_job_wait(tab)
			html_view_frame(tab, time.tick_now(), &place)
			s := md_pdoc(tab)
			x0, x1, ytop, ybot, _ := md_pane_box(tab, W, H, 0.5)
			c, cok := md_scroll_ctx(&h.gfx, &h.text, s, BASE_PX, W, H, 0.5)
			ht_chk(&bad, cok && s != tab && !tab.html.partial, "fixture: the whole page's shadow, and a scroll context over it")
			if cok {
				notch := md_wheel_px(&c)
				restart := md_anchor_from_top(&c, s.pt.length / 3)
				at := restart
				for _ in 0 ..< 8 {
					at = md_scroll_px(&c, at, notch)
					s.md_top = at
					plat.gfx_begin_frame(&h.gfx, 0, 0, 0)
					markdown_draw(&h.gfx, &h.quads, &h.text, s, BASE_PX, x0, x1, ytop, ybot, at)
					free_all(context.temp_allocator)
				}
				N :: 200
				total: time.Duration
				at = restart
				for _ in 0 ..< N {
					f0 := time.tick_now()
					nxt := md_scroll_px(&c, at, notch)
					at = restart if nxt == at else nxt
					s.md_top = at
					plat.gfx_begin_frame(&h.gfx, 0, 0, 0)
					markdown_draw(&h.gfx, &h.quads, &h.text, s, BASE_PX, x0, x1, ytop, ybot, at)
					markdown_links(&h.gfx, &h.text, s, BASE_PX, x0, x1, ytop, ybot, at)
					md_preview_frac(&h.gfx, &h.text, s, BASE_PX, W, H, 0.5)
					total += time.tick_since(f0)
					free_all(context.temp_allocator)
				}
				DEBUG_MULT :: 1.3
				frame_gate := 9.0 * (DEBUG_MULT if NEWTPAD_DEBUG else 1.0)
				mean := time.duration_milliseconds(total) / N
				ht_chk(&bad, mean <= frame_gate, fmt.tprintf("whole scroll frame %.3f ms, mean of %d (gate %.1f ms, mdperftest's)", mean, N, frame_gate))
			}
		}
		return bad
	}

	// Hand-checked: each `want` was read against its HTML, not copied from a run.
	@(private = "file")
	HT_FIXTURES := [?]Ht_Fixture {
		{"headings", "<h1>One</h1><h3>Three</h3>", "Heading1:One\nHeading3:Three\n"},
		{"inline styles", "<p>a <b>bold</b> <i>it</i> <code>x()</code> <s>gone</s> <mark>hi</mark></p>", "Para:a ^bold{B}^ ^it{I}^ ^x(){C}^ ^gone{S}^ ^hi{M}\n"},
		{"a link", "<p>see <a href=\"https://example.com/x\">the site</a> now</p>", "Para:see ^the site{L}^ now\n"},
		{"H2: a bare URL in text is not a link", "<p>go to https://example.com/page today</p>", "Para:go to https://example.com/page today\n"},
		{"H1: #tag stays text", "<p>a #tag and #another here</p>", "Para:a #tag and #another here\n"},
		{"H9: a %% paragraph is shown", "<p>%%G</p><p>after</p>", "Para:%%G\nPara:after\n"},
		{"H3: a pipe inside a cell", "<table><tr><th>a|b</th><th>c</th></tr><tr><td>x|y</td><td>z</td></tr></table>", "Table:a|b^c\nTable:\nTable:x|y^z\n"},
		{"a list", "<ul><li>one</li><li>two</li></ul><ol><li>first</li></ol>", "List[•]:one\nList[•]:two\nList[1.]:first\n"},
		{"a quote", "<blockquote><p>said</p></blockquote>", "Quote:said\n"},
		{"a fenced block", "<pre><code class=\"language-js\">let a = 1\n</code></pre>", "Fence_Open:\nFence_Body:let^ a ^=^ ^1\nFence_Close:\n"},
		{"a rule", "<p>x</p><hr><p>y</p>", "Para:x\nRule:\nPara:y\n"},
		{"script and style are dropped", "<script>alert(1)</script><style>p{}</style><p>shown</p>", "Para:shown\n"},
		{"entities", "<p>&lt;b&gt; &amp; &copy;</p>", "Para:<b> & ©\n"},
		{"Markdown syntax in text stays text", "<p>*not em* _nor_ [not](link) `nor code`</p>", "Para:*not em* _nor_ [not](link) `nor code`\n"},
		{"nested emphasis", "<p><b>bold <i>both</i></b></p>", "Para:bold {B}^both{BI}\n"},
		{"a heading with a link", "<h2><a href=\"#s\">Section</a></h2>", "Heading2:Section{L}\n"},
		{"line break", "<p>one<br>two</p>", "Para:one\ntwo\n"},
		{"sub and sup", "<p>H<sub>2</sub>O x<sup>2</sup></p>", "Para:H^2{b}^O x^2{p}\n"},
		{"kbd", "<p>press <kbd>Ctrl</kbd></p>", "Para:press ^Ctrl{K}\n"},
		// The project notes: a data table in a list item is lifted after the item, a table.
		{"a table in a list item: a table after the item", "<ul><li>one<table><tr><th>a</th><th>b</th></tr><tr><td>1</td><td>2</td></tr></table></li><li>two</li></ul>", "List[•]:one\nTable:a^b\nTable:\nTable:1^2\nList[•]:two\n"},
	}
}
