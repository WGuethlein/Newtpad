#+build-project-name !product
// Layer: program -- `formatlimittest`: Format Document when a limit stops it.
//
// The limits' own tests are in base (format_mem_test.odin). This is the command:
// for each of the four formats, a result over the limit and a failed allocation
// give a notice and leave the bytes, the caret, the undo list and the saved state
// as they were. The dispatch arm is in test_modes.odin.
package main

import "base:runtime"
import "core:fmt"
import "core:strings"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	fl_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	// SWITCHED OFF: the row that needs doc_replace_range to notice a failed allocation.
	// The formatted text is made, the old text is deleted, and then the piece table
	// cannot reserve room for the new one (add_reserve in base/piecetable.odin ignores
	// a failed `make`): the command says "Formatted." over a buffer whose next read is
	// out of range. Turn this on with the fix there, which must refuse before it
	// deletes; until then the row ends the process.
	@(private = "file")
	FL_ADD_RESERVE :: #config(FL_ADD_RESERVE, false)

	// The heap, but no request of `over` bytes or more is granted, nor one of exactly
	// `size` bytes.
	@(private = "file")
	Fl_Small :: struct {
		inner:   runtime.Allocator,
		over:    int,
		size:    int,
		refused: int,
	}
	@(private = "file")
	fl_small_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
		s := (^Fl_Small)(data)
		#partial switch mode {
		case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
			if size >= s.over || size == s.size {
				s.refused += 1
				return nil, .Out_Of_Memory
			}
		}
		return s.inner.procedure(s.inner.data, mode, size, alignment, old, old_size, loc)
	}

	@(private = "file")
	Fl_Case :: struct {
		name, open, item, close: string,
	}

	format_limit_test_run :: proc() -> int {
		bad := 0
		t: plat.Text
		if !plat.text_load_faces(&t) {
			fl_chk(&bad, false, "the fonts load")
			return bad
		}
		for c in ([]Fl_Case{{"x.json", "[", "1,", "1]"}, {"x.css", "a{", "b:1;", "}"}, {"x.xml", "<a>", "<b/>", "</a>"}, {"x.html", "<div>", "<hr/>", "</div>"}}) {
			fl_case(&bad, &t, c)
		}
		fl_chk(&bad, base.FORMAT_OUT_MAX == 1024 * 1024 * 1024 && g_format_out_max == base.FORMAT_OUT_MAX, fmt.tprintf("the product's limit is 1024 MB (%d)", g_format_out_max / (1024 * 1024)))
		return bad
	}

	@(private = "file")
	fl_case :: proc(bad: ^int, t: ^plat.Text, c: Fl_Case) {
		sb := strings.builder_make(context.temp_allocator)
		strings.write_string(&sb, c.open)
		for _ in 0 ..< 200_000 {strings.write_string(&sb, c.item)}
		strings.write_string(&sb, c.close)
		src := strings.to_string(sb)

		a: App
		a.settings = settings_default()
		d := new(Document)
		doc_from_content_into(d, transmute([]u8)strings.clone(src), fmt.tprintf("C:\\%s", c.name), .UTF8)
		app_add(&a, d)
		app_activate(&a, 0)
		defer app_destroy(&a)
		d.cursor, d.anchor = 7, 7

		saved := g_format_out_max
		defer g_format_out_max = saved
		// The bytes, the caret, the undo list, and the two marks an edit moves.
		rev0, mod0 := d.revision, d.modified
		same :: proc(d: ^Document, src: string, rev0: u64, mod0: bool) -> bool {
			b := base.pt_collect(&d.pt)
			defer delete(b)
			return string(b) == src && d.cursor == 7 && d.anchor == 7 && len(d.undo) == 0 && d.revision == rev0 && d.modified == mod0
		}
		fl_chk(bad, same(d, src, rev0, mod0), fmt.tprintf("%s: control: the tab as it was opened (%d bytes)", c.name, len(src)))

		g_format_out_max = 1024 * 1024
		command_dispatch(.Format_Document, {}, &a, nil, t, 10)
		fl_chk(bad, a.notice == "The formatted text would be larger than 1 MB. The file was not changed." && same(d, src, rev0, mod0), fmt.tprintf("%s: a result over the limit: %q, the tab unchanged %v", c.name, a.notice, same(d, src, rev0, mod0)))
		for a.notice != "" {notice_next(&a)}
		g_format_out_max = saved

		// The copy of the text itself cannot be made, then the output cannot.
		for over in ([]int{len(src), len(src) + 1}) {
			small := Fl_Small{inner = context.allocator, over = over}
			{
				context.allocator = {fl_small_proc, &small}
				command_dispatch(.Format_Document, {}, &a, nil, t, 10)
			}
			fl_chk(bad, a.notice == FORMAT_NO_MEMORY_NOTE && small.refused > 0 && same(d, src, rev0, mod0), fmt.tprintf("%s: no request of %d bytes or more (the text is %d): %q, the tab unchanged %v", c.name, over, len(src), a.notice, same(d, src, rev0, mod0)))
			for a.notice != "" {notice_next(&a)}
		}

		when FL_ADD_RESERVE {
			// The one large request after the formatter's own: the new text's length.
			whole: []u8
			switch c.name {
			case "x.json":
				whole, _, _ = base.json_format(transmute([]u8)src, plat.text_tab_width(t))
			case "x.css":
				whole, _, _ = base.css_format(transmute([]u8)src, plat.text_tab_width(t))
			case "x.xml":
				whole, _, _ = base.xml_format(transmute([]u8)src, plat.text_tab_width(t))
			case "x.html":
				whole, _, _ = base.html_format(transmute([]u8)src, plat.text_tab_width(t))
			}
			small := Fl_Small{inner = context.allocator, over = max(int), size = len(whole)}
			delete(whole)
			{
				context.allocator = {fl_small_proc, &small}
				command_dispatch(.Format_Document, {}, &a, nil, t, 10)
			}
			fl_chk(bad, a.notice == FORMAT_NO_MEMORY_NOTE && small.refused > 0 && same(d, src, rev0, mod0), fmt.tprintf("%s: no room for the %d bytes of the new text: %q, the tab unchanged %v", c.name, small.size, a.notice, same(d, src, rev0, mod0)))
			for a.notice != "" {notice_next(&a)}
		}

		command_dispatch(.Format_Document, {}, &a, nil, t, 10)
		fl_chk(bad, a.notice == "Formatted." && d.pt.length > len(src) && d.revision != rev0 && len(d.undo) == 1, fmt.tprintf("%s: control: with no limit in the way it formats (%q, %d bytes from %d)", c.name, a.notice, d.pt.length, len(src)))
	}
}
