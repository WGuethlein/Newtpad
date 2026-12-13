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

	// --- htmlfuzztest --------------------------------------------------------------
	//
	// Spec §8.4. Generated documents (base.html_fuzz_doc) and damaged fixtures go
	// through the converter and the preview; the preview's blocks and runs (md_dump)
	// are compared with the converter's INTENT STREAM, which it records from the
	// HTML events and not from the Markdown it writes: per block the kind (and a
	// heading's level, a text block's list and quote depth), per run the text and
	// style bits. Whitespace is compared collapsed (the preview wraps and trims), and
	// a table's text with no whitespace at all (cells are padded and joined).
	// Also per document: UTF-8, no CR, the line rules, the map, `nwt:N`, the fences.
	// Then the hostile corpus (§3.7): each in its time budget, inside the caps.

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
	// colours it); a table without whitespace or the cell bullet. Everywhere: the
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
			// An image block is not compared yet: until T5 resolves `nwt:N` (H6)
			// the preview draws nothing for it.
			if b.kind == .Image {continue}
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
			// prefix): not compared until T5, as on the intent side.
			if db.start >= 0 && db.start < len(md) {
				// An item whose first block is an image has a marker line of its own
				// (`- [ ] `), and the preview reads the image as that item's text.
				line := md[db.start:]
				for {
					e := strings.index_byte(line, '\n')
					if e < 0 {break}
					t := strings.trim_right(line[:e], " ")
					if !(strings.has_suffix(t, "- [ ]") || strings.has_suffix(t, "- [x]") || strings.trim_left(t, " >") == "-") {break}
					line = line[e + 1:]
				}
				if e := strings.index_byte(line, '\n'); e >= 0 {line = line[:e]}
				line = strings.trim_left(line, " \t>-*+0123456789.)")
				if strings.has_prefix(line, "![") && strings.contains(line, "](nwt:") && strings.has_suffix(line, ")") {continue}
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

	// The structural checks of §8.4 on one result; "" when all hold.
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
			n, e := 0, at
			for e < len(md) && md[e] >= '0' && md[e] <= '9' {n = n * 10 + int(md[e] - '0');e += 1}
			if e == at || e >= len(md) || md[e] != ')' || n >= len(o.res) {return fmt.tprintf("a bad nwt token at %d (N %d of %d)", at, n, len(o.res))}
		}
		for f in o.fences {
			if int(f.end) > len(md) || f.start >= f.end {return fmt.tprintf("a fence out of range: %v", f)}
		}
		return ""
	}

	// Two preview limits the converter cannot write around (reported, not fixed
	// here: fixing them changes how Markdown draws). "" when neither applies.
	//  - Inside a list or quote, any fence-like line closes an open fence
	//    (markdown_containers.odin `md_is_fence_line(rest)`), so a ```` fence
	//    holding a ``` line draws wrong there. At the top level it does not.
	//  - A line with two unescaped pipes (in a code span or a URL) is a block of
	//    its own, so it splits the paragraph it is in (md_is_table_row in md_classify).
	@(private = "file")
	hf_known :: proc(o: ^base.Html_Out) -> string {
		md := string(o.md[:])
		for f in o.fences {
			if f.start == 0 || md[f.start - 1] != '\n' || md[f.start] == '`' || md[f.start] == '~' {continue}
			body := md[f.start:f.end]
			if e := strings.index_byte(body, '\n'); e >= 0 {body = body[e + 1:]} else {continue}
			for line in strings.split_lines_iterator(&body) {
				t := strings.trim_left(line, " >")
				if strings.has_prefix(t, "```") || strings.has_prefix(t, "~~~") {return "a fence-like line in a fence inside a container"}
			}
		}
		rest := md
		for line in strings.split_lines_iterator(&rest) {
			t := strings.trim_left(line, " >")
			if len(t) > 0 && t[0] != '|' && md_is_table_row(t) {return "a line with two unescaped pipes"}
		}
		return ""
	}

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
		shown, oracle_bad, struct_bad, slow, known := 0, 0, 0, 0, 0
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
			tab := ht_tab(src, "C:\\nowhere\\fuzz.html")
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
				if msg != "" {
					if hf_known(o) != "" {
						known += 1
						msg = ""
					} else {
						oracle_bad += 1
					}
				}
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
			free_all(context.temp_allocator)
		}
		total := time.duration_seconds(time.tick_since(t_all))
		ht_chk(&bad, struct_bad == 0, fmt.tprintf("UTF-8, no CR, the line rules, the map and nwt:N hold in every document (%d failed)", struct_bad))
		ht_chk(&bad, oracle_bad == 0, fmt.tprintf("the preview opens the listed fences and shows every document's blocks with the intended kind, text and styles (%d differ; %d more differ only at a known preview limit)", oracle_bad, known))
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
