// Layer: program -- the HTML reader's T3 modes (HTML reader spec §8.2):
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
//
// The product ships dark: FILE_TYPES[.Html].reader is .None, and every mode checks
// that before it turns the reader on for itself (and back off at the end). The
// table is a mutable global; langs_write_row writes only the rows of language
// definitions, and Html is not one, and writes no `reader` field in any row.
//
// The dispatch arms are in test_modes.odin (modeguardtest and the sweep read them there).
package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:time"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	ht_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	// The test-only route to the reader. Returns the row's value to put back.
	@(private = "file")
	ht_reader_on :: proc(bad: ^int) -> Reader_Kind {
		was := FILE_TYPES[.Html].reader
		ht_chk(bad, was == .None, fmt.tprintf("the product ships dark: FILE_TYPES[.Html].reader is %v before the mode sets it", was))
		FILE_TYPES[.Html].reader = .Html
		return was
	}

	// A heap tab over `src`, built in place (no Document by value).
	@(private = "file")
	ht_tab :: proc(src, path: string) -> ^Document {
		d := new(Document)
		doc_from_content_into(d, transmute([]u8)strings.clone(src), path, .UTF8)
		return d
	}

	@(private = "file")
	ht_tab_close :: proc(d: ^Document) {
		doc_close(d)
		free(d)
	}

	// A hand-made converter result: the shadow text `md` and its map. For the cases
	// that need a shadow text the converter does not write yet (an image by plain
	// path: `nwt:N` resolves in T5), or a map over a source it never read.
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

	@(private = "file")
	ht_settle :: proc(gfx: ^plat.Gfx) -> bool {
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
			abs := strings.clone(at(dir, "pic.png"), context.temp_allocator)
			bytes0 := md_images_bytes()
			m := md_metrics(&h.text, 16)
			tab := ht_tab("<p>x</p>", at(dir, "img.html"))
			html_view_swap(tab, ht_out("![p](pic.png)\n"))
			_ = md_layout_ensure_for_test(&h.gfx, &h.text, tab.html.shadow, &m, 0, 700)
			ht_chk(&bad, ht_settle(&h.gfx), "the first decode lands")
			e := md_img_peek(abs)
			ht_chk(&bad, e != nil && e.state == .Ready && e.owner == rawptr(tab), fmt.tprintf("the image is Ready and owned by the tab (%v)", e.state if e != nil else Md_Img_State.Missing))
			d0 := sync.atomic_load(&md_img_test_decodes)
			ready := 0
			for _ in 0 ..< 10 {
				html_view_swap(tab, ht_out("![p](pic.png)\n"))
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
			html_view_swap(tab, ht_out(md, pairs[:]))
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
	}
}
