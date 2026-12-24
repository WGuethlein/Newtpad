#+build-project-name !product
// Layer: program -- `mdlinktest`: a Markdown link, from the text to what it opens.
//
// base has the reader's own table (md_link_test.odin). This is the way from there
// to the reader of the note, with nothing opened (the shell's calls are recorded):
//
//   1. Read view: the label that is drawn and the file or address a click opens, for
//      titles, `<a the project notes>`, parentheses and escapes, in a paragraph and in a table;
//   2. pictures, with the same reading;
//   3. wikilinks inside text: they can be clicked, also through the context menu;
//   4. the editor finds the same addresses in the source;
//   5. an HTML page's labels and addresses are drawn as they always were.
//
// The dispatch arm is in test_modes.odin.
package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	ml_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	ML_PNG := #load("../../tools/obsidian-ref/fixtures/img-small.png", []u8)

	@(private = "file")
	ml_tab :: proc(src, path: string, mode := Md_Mode.Preview) -> ^Document {
		d := new(Document)
		doc_from_content_into(d, transmute([]u8)strings.clone(src), path, .UTF8)
		d.md_mode = mode
		return d
	}

	// The text of the first block's link spans, joined.
	@(private = "file")
	ml_label :: proc(h: ^Headless_Gpu, d: ^Document, style: Md_Style) -> string {
		m := md_metrics(&h.text, 16)
		l := md_layout_ensure_for_test(&h.gfx, &h.text, md_pdoc(d), &m, 0, 900)
		b := strings.builder_make(context.temp_allocator)
		for sp, i in l.spans {if style in sp.style {strings.write_string(&b, l.shape[i].text)}}
		return strings.to_string(b)
	}

	md_link_open_test_run :: proc() -> int {
		bad := 0
		h: Headless_Gpu
		if !headless_gpu_init(&h, 1000, 700, "mdlinktest") {
			ml_chk(&bad, false, "an offscreen device came up")
			return bad
		}
		defer headless_gpu_destroy(&h)
		dir := fmt.aprintf("%s\\newtpad-mdlinktest-%d", os.get_env("TEMP", context.temp_allocator), time.tick_now()._nsec % 1000000007)
		os.make_directory(dir)
		os.make_directory(fmt.tprintf("%s\\sub", dir))
		files := []string{"notes.md", "a b.md", "notes_(1).md", "sub\\_x.md", "other.md", "x[1].md", "_[1].md"}
		pics := []string{"pic.png", "p q.png", "pic_(1).png"}
		for f in files {plat.file_write_atomic(fmt.tprintf("%s\\%s", dir, f), transmute([]u8)string("text\n"))}
		for f in pics {plat.file_write_atomic(fmt.tprintf("%s\\%s", dir, f), ML_PNG)}
		md_img_test_root = strings.concatenate({dir, "\\"})
		plat.shell_reveal_set_silent(true)
		plat.message_error_set_silent(true)
		defer {
			plat.shell_reveal_set_silent(false)
			plat.message_error_set_silent(false)
			delete(md_img_test_root)
			md_img_test_root = ""
			for f in files {plat.file_delete(fmt.tprintf("%s\\%s", dir, f))}
			for f in pics {plat.file_delete(fmt.tprintf("%s\\%s", dir, f))}
			plat.dir_remove(fmt.tprintf("%s\\sub", dir))
			plat.dir_remove(dir)
			delete(dir)
		}
		ml_read_part(&bad, &h, dir)
		ml_picture_part(&bad, &h, dir)
		ml_wiki_part(&bad, &h, dir)
		ml_editor_part(&bad, dir)
		when HTML_VIEW {ml_html_part(&bad, &h, dir)}
		ml_tip_part(&bad, &h, dir)
		return bad
	}

	// The tooltip says the address that a Ctrl+click opens, whatever the words claim.
	@(private = "file")
	ml_tip_part :: proc(bad: ^int, h: ^Headless_Gpu, dir: string) {
		fmt.println("-- 6. the tooltip says where a link goes --")
		a: App
		a.settings = settings_default()
		defer g_title_pointer_test = nil
		HOW :: "  (Ctrl+click)"
		bank := strings.repeat("www.bank.example.", 6, context.temp_allocator)
		long := fmt.tprintf("https://%sother.example/x", bank)
		site := fmt.tprintf("%sother.example", bank)
		Row :: struct {
			src, want: string,
		}
		for r in ([]Row {
				{"[https://bank.example/login](https://other.example/x)", "https://other.example/x" + HOW},
				{"[a](https://bank.example@other.example/x)", "other.example: https://bank.example@other.example/x" + HOW},
				{fmt.tprintf("[a](%s)", long), fmt.tprintf("…%s: %s%s", site[len(site) - 48:], long, HOW)},
				{"[a](https://exämple.com/ü)", "https://xn--exmple-cua.com/%C3%BC" + HOW},
				{"[a](mailto:a@example.com)", "mailto:a@example.com" + HOW},
				{"[a](notes.md)", fmt.tprintf("%s\\notes.md%s", dir, HOW)},
				{"[a](./notes.md)", fmt.tprintf("%s\\notes.md%s", dir, HOW)},
				{"[a](<./a b.md>)", fmt.tprintf("%s\\a b.md%s", dir, HOW)},
				{"[a](sub/_x.md)", fmt.tprintf("%s\\sub/_x.md%s", dir, HOW)},
				{"[a](gone.md)", ""}, // no such file: no link either
				{"[[notes]]", fmt.tprintf("%s\\notes.md%s", dir, HOW)},
				{"[[gone]]", "No note named gone beside this file"},
				{"[a](./a?b.md)", "Could not open the link: its path has a character that a file name cannot have."},
				{"only text", ""},
			}) {
			d := ml_tab(fmt.tprintf("%s and text\n", r.src), fmt.tprintf("%s\\note.md", dir))
			hits := md_preview_links(&h.gfx, &h.text, md_pdoc(d), 16, f32(h.window.width), f32(h.window.height), a.settings.split_frac)
			x, y: i32 = 200, 60
			if len(hits) > 0 {x, y = i32(hits[0].rect.pos.x + 2), i32(hits[0].rect.pos.y + hits[0].rect.size.y * 0.5)}
			g_title_pointer_test = [2]i32{x, y}
			link_tip_update(&a, &h.gfx, &h.text, &h.window, d, 16)
			got := strings.clone(string(a.link_tip.buf[:a.link_tip.n]), context.temp_allocator)
			// Beside it: nothing.
			g_title_pointer_test = [2]i32{x, y + 200}
			link_tip_update(&a, &h.gfx, &h.text, &h.window, d, 16)
			ml_chk(bad, got == r.want && a.link_tip.n == 0, fmt.tprintf("%s: %q%s", r.src, got, "" if got == r.want else fmt.tprintf(" (want %q)", r.want)))
			doc_close(d)
			free(d)
		}
	}

	@(private = "file")
	Ml_Case :: struct {
		src, label: string,
		file:       string, // the file beside the note that it opens, or
		url:        string, // the address the browser gets
	}

	@(private = "file")
	ml_read_part :: proc(bad: ^int, h: ^Headless_Gpu, dir: string) {
		fmt.println("-- 1. Read view: the label and what a click opens --")
		a: App
		a.settings = settings_default()
		app_new_scratch(&a)
		defer app_destroy(&a)
		cases := []Ml_Case {
			{`[a](./notes.md)`, "a", "notes.md", ""},
			{`[a](./notes.md "Title")`, "a", "notes.md", ""},
			{`[a](./notes.md 'Title')`, "a", "notes.md", ""},
			{`[a](./notes.md (Title))`, "a", "notes.md", ""},
			{`[a](<a b.md>)`, "a", "a b.md", ""},
			{`[a](<./a b.md> "Title")`, "a", "a b.md", ""},
			{`[a](a b.md)`, "a", "a b.md", ""},
			{`[a](notes_(1).md)`, "a", "notes_(1).md", ""},
			{`[a](x\[1\].md)`, "a", "x[1].md", ""},
			{`[a](sub\_x.md)`, "a", "sub\\_x.md", ""},
			{`[a \] b](notes.md)`, "a ] b", "notes.md", ""},
			{`[a [b] c](notes.md)`, "a [b] c", "notes.md", ""},
			{`[a](https://example.com/x "Title")`, "a", "", "https://example.com/x"},
			{`[a](https://example.com "Title")`, "a", "", "https://example.com"},
			{`[a](https://example.com/Foo_(bar))`, "a", "", "https://example.com/Foo_(bar)"},
			{`[a](<https://example.com/a b>)`, "a", "", "https://example.com/a%20b"},
			{`[a](https://example.com/a\_b)`, "a", "", "https://example.com/a_b"},
			{`[![Build](https://img.example/b.svg)](https://example.com/ci)`, "Build", "", "https://example.com/ci"},
		}
		for table in ([]bool{false, true}) {
			for c in cases {
				src := fmt.tprintf("%s\n", c.src)
				if table {src = fmt.tprintf("| %s | x |\n|---|---|\n| 1 | 2 |\n", c.src)}
				d := ml_tab(src, fmt.tprintf("%s\\note.md", dir))
				defer {doc_close(d);free(d)}
				label := ml_label(h, d, .Link)
				hits := md_preview_links(&h.gfx, &h.text, d, 16, 1000, 700, 0.5)
				got := ""
				if len(hits) == 1 {
					if t, ok := link_resolve(d, hits[0].text, hits[0].link); ok {got = t.path}
					if hits[0].link.kind == .URL {
						link_follow(&a, nil, nil, d, hits[0].text, hits[0].link)
						got, _ = plat.shell_last()
					}
				}
				want := c.url if c.url != "" else fmt.tprintf("%s\\%s", dir, c.file)
				ml_chk(bad, len(hits) == 1 && got == want && label == c.label, fmt.tprintf("%s%s: %q opens %q (%d hits)", "in a table, " if table else "", c.src, label, got, len(hits)))
			}
		}
	}

	@(private = "file")
	ml_picture_part :: proc(bad: ^int, h: ^Headless_Gpu, dir: string) {
		fmt.println("-- 2. pictures --")
		Row :: struct {
			src, file: string,
			w:         f32, // 0: not shown as a picture
		}
		m := md_metrics(&h.text, 16)
		for r in ([]Row {
				{`![a](pic.png)`, "pic.png", 120},
				{`![a](pic.png "Title")`, "pic.png", 120},
				{`![a|60](pic.png 'Title')`, "pic.png", 60},
				{`![a](<p q.png>)`, "p q.png", 120},
				{`![a](<p q.png> (Title))`, "p q.png", 120},
				{`![a](pic_(1).png)`, "pic_(1).png", 120},
				{`![a [b]](pic.png)`, "pic.png", 120},
				{`![a]b](pic.png)`, "pic.png", 120}, // no picture in CommonMark, one here as before
				{`![a](p q.png)`, "", 0}, // nor this one, before or now: its text is a link
			}) {
			d := ml_tab(fmt.tprintf("%s\n", r.src), fmt.tprintf("%s\\note.md", dir))
			defer {doc_close(d);free(d)}
			_ = md_layout_ensure_for_test(&h.gfx, &h.text, d, &m, 0, 700)
			ht_settle(&h.gfx)
			l := md_layout_ensure_for_test(&h.gfx, &h.text, d, &m, 0, 700)
			want := fmt.tprintf("%s\\%s", dir, r.file) if r.file != "" else ""
			ml_chk(bad, l.img_key == want && l.img_w == r.w, fmt.tprintf("%s: %q, %v wide", r.src, l.img_key[len(dir) + 1:] if len(l.img_key) > len(dir) else "", l.img_w))
		}
	}

	@(private = "file")
	ml_wiki_part :: proc(bad: ^int, h: ^Headless_Gpu, dir: string) {
		fmt.println("-- 3. wikilinks inside text --")
		Row :: struct {
			src, label: string,
			file:       string, // what it opens
			missing:    string, // the name the notice says
			hits:       int,
		}
		for r in ([]Row {
				{"see [[other]] here", "other", "other.md", "", 1},
				{"see [[other|the other note]] here", "the other note", "other.md", "", 1},
				{"see [[other#Part two]] here", "other > Part two", "other.md", "", 1},
				{"see [[notes.md]] here", "notes.md", "notes.md", "", 1},
				{"see [[other|notes.md]] here", "notes.md", "other.md", "", 1}, // the label looks like a file, and is not the target
				{"- see [[other]]", "other", "other.md", "", 1},
				{"> see [[other]]", "other", "other.md", "", 1},
				{"# see [[other]]", "other", "other.md", "", 1},
				{"see [[nothing here]] here", "nothing here", "", "nothing here", 1},
				{"see [[#Part two]] here", "Part two", "", "", 0},
			}) {
			a: App
			a.settings = settings_default()
			d := ml_tab(fmt.tprintf("%s\n", r.src), fmt.tprintf("%s\\note.md", dir))
			app_add(&a, d)
			app_activate(&a, 0)
			label := ml_label(h, d, .Wiki)
			hits := md_preview_links(&h.gfx, &h.text, d, 16, 1000, 700, 0.5)
			got, missing := "", ""
			menu := false
			opened := ""
			if len(hits) > 0 {
				missing = hits[0].missing
				tg: Menu_Target
				menu_target_link(&a, &tg, hits[0].text, hits[0].link)
				menu = tg.has_link
				if t, ok := link_resolve(d, hits[0].text, hits[0].link); missing == "" && ok {
					got = t.path
					// The click itself: the note opens in a tab.
					link_follow(&a, &h.text, nil, d, hits[0].text, hits[0].link)
					if n := app_active(&a); n != nil && n != d {opened = n.path}
				}
			}
			want := fmt.tprintf("%s\\%s", dir, r.file) if r.file != "" else ""
			ml_chk(bad, len(hits) == r.hits && label == r.label && got == want && opened == want && missing == r.missing && menu == (want != ""), fmt.tprintf("%s: %q, opens %q, missing %q, in the context menu %v (%d hits)", r.src, label, opened[len(dir) + 1:] if len(opened) > len(dir) else "", missing, menu, len(hits)))
			app_destroy(&a)
		}
	}

	@(private = "file")
	ml_editor_part :: proc(bad: ^int, dir: string) {
		fmt.println("-- 4. the editor finds the same address in the source --")
		Row :: struct {
			src, addr: string, // addr: the span that is underlined, "" for none
		}
		d := ml_tab("x\n", fmt.tprintf("%s\\note.md", dir), .Off)
		defer {doc_close(d);free(d)}
		for r in ([]Row {
				{`see [a](./notes.md) x`, `./notes.md`},
				{`see [a](./notes.md "Title") x`, `./notes.md`},
				{`see [a](<./a b.md>) x`, `./a b.md`},
				{`see [a](./notes_(1).md) x`, `./notes_(1).md`},
				{`see [a](https://example.com/Foo_(bar)) x`, `https://example.com/Foo_(bar)`},
				{`see ([a](https://example.com/Foo_(bar))) x`, `https://example.com/Foo_(bar)`},
				{`see [a](https://example.com "Title") x`, `https://example.com`},
				{`([a](./notes.md))`, `./notes.md`},
				{`see **[a](./notes.md)** x`, `./notes.md`},
				{`![a](./pic.png "Title")`, `./pic.png`},
				{`see [a](./notes.md:3 "Title") x`, `./notes.md:3`},
				// As before: a bare address, a path in brackets, and code.
				{`see https://example.com/x. now`, `https://example.com/x`},
				{`[C:\Windows\win.ini]`, `C:\Windows\win.ini`},
				{`see (./notes.md) and ./sub/_x.md`, `./sub/_x.md`},
				{`see _[1].md x`, `_[1].md`}, // a file's own name can start like that
				{`arr[i](x, y)`, ``},
				{`[a](b c)`, ``},
			}) {
			ls := links_scan(r.src)
			got := ""
			for l in ls {
				if _, ok := link_resolve(d, r.src, l); ok || l.kind == .URL {got = r.src[l.start:l.start + l.len];break}
			}
			ml_chk(bad, got == r.addr, fmt.tprintf("%s: %q", r.src, got))
		}
	}

	when HTML_VIEW {
		@(private = "file")
		ml_html_part :: proc(bad: ^int, h: ^Headless_Gpu, dir: string) {
			fmt.println("-- 5. an HTML page is read as before --")
			Row :: struct {
				src, label: string,
				hits:       int,
				target:     string,
			}
			for r in ([]Row {
					{`<p><a href="notes.md">a \_b [c</a></p>`, `a \_b [c`, 1, "notes.md"},
					{`<p><a href="notes.md">x ![y](z</a></p>`, `x ![y(z`, 2, "notes.md"}, // the converter writes a `]` between two links
					{`<p><a href="a%20b.md">C:\temp\</a></p>`, `C:\temp\`, 1, "a b.md"},
					{`<p><a href="https://example.com/a_(b)">a [b](c) d</a></p>`, `a [b(c) d`, 2, "https://example.com/a_(b)"},
				}) {
				d := ml_tab(r.src, fmt.tprintf("%s\\page.html", dir))
				defer {doc_close(d);free(d)}
				html_view_build_sync(d)
				label := ml_label(h, d, .Link)
				hits := md_preview_links(&h.gfx, &h.text, md_pdoc(d), 16, 1000, 700, 0.5)
				same := len(hits) > 0
				for x in hits {if x.text != r.target {same = false}}
				ml_chk(bad, same && label == r.label, fmt.tprintf("%s: %q, every hit to %q (%d hits)", r.src, label, hits[0].text if len(hits) > 0 else "", len(hits)))
			}
		}
	}
}
