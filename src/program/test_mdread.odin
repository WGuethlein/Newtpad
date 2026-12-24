#+build-project-name !product
// Layer: program -- `mdreadtest`: two things a person sees in Read view (found by the owner in
// daily use, 2026-12-23).
//
//   1. a picture that does not fit is cut at the pane's edge. It used to be left out until
//      all of it fitted: a hole, and then the whole picture at one notch of the wheel;
//   2. the number of a list item stands clear of its text, whatever its length, at every
//      depth and scale. "10." used to run into the text.
package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	mr_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	MR_PIC := #load("../../tools/obsidian-ref/fixtures/img-photo.jpg", []u8)

	@(private = "file")
	mr_tab :: proc(src, path: string) -> ^Document {
		d := new(Document)
		doc_from_content_into(d, transmute([]u8)strings.clone(src), path, .UTF8)
		d.md_mode = .Preview
		return d
	}

	md_read_test :: proc() -> int {
		bad := 0
		fmt.println("mdreadtest:")
		h: Headless_Gpu
		if !headless_gpu_init(&h, 1000, 1400, "mdreadtest") {
			mr_chk(&bad, false, "an offscreen device came up")
			return bad
		}
		defer headless_gpu_destroy(&h)
		mr_picture_part(&bad, &h)
		mr_number_part(&bad, &h)
		return bad
	}

	@(private = "file")
	mr_picture_part :: proc(bad: ^int, h: ^Headless_Gpu) {
		fmt.println("-- 1. a picture at the bottom edge --")
		dir := fmt.aprintf("%s\\newtpad-mdreadtest-%d", os.get_env("TEMP", context.temp_allocator), os.get_pid())
		os.make_directory(dir)
		pic := fmt.aprintf("%s\\pic.jpg", dir)
		plat.file_write_atomic(pic, MR_PIC)
		md_img_test_root = strings.concatenate({dir, "\\"})
		defer {
			delete(md_img_test_root)
			md_img_test_root = ""
			plat.file_delete(pic)
			plat.dir_remove(dir)
			delete(pic)
			delete(dir)
		}
		// As in his note: a step, its picture, the next step. And a picture that comes first,
		// which was drawn past the edge.
		for src in ([]string{"4. Make sure that it is open.\n\n![a|400x500](pic.jpg)\n\n### Step 2\n", "![a|400x500](pic.jpg)\n\nafter\n"}) {
			d := mr_tab(src, fmt.tprintf("%s\\note.md", dir))
			defer {doc_close(d);free(d)}
			// The rectangle when there is room for all of it.
			frame :: proc(h: ^Headless_Gpu, d: ^Document, ybot: f32) -> (at: [4]f32) {
				g_md_img_drawn_test = {}
				md_images_merge(&h.gfx)
				plat.text_frame_begin(&h.gfx, &h.text)
				plat.gfx_begin_frame(&h.gfx, 0, 0, 0)
				markdown_draw(&h.gfx, &h.quads, &h.text, d, 16, 20, 520, 40, ybot, d.md_top)
				plat.gfx_end_frame(&h.gfx, 0)
				free_all(context.temp_allocator)
				return g_md_img_drawn_test
			}
			full: [4]f32
			for t := time.tick_now(); full.w == 0 && time.tick_since(t) < 20 * time.Second; {
				full = frame(h, d, 1390)
				time.sleep(2 * time.Millisecond)
			}
			for _ in 0 ..< 5 {full = frame(h, d, 1390)}
			mr_chk(bad, full.w > 100, fmt.tprintf("control: the picture shows (%v)", full))
			holes, over, wrong, steps := 0, 0, 0, 0
			for ybot := full.y - 20; ybot < full.y + full.w + 40; ybot += 3 {
				at := frame(h, d, ybot)
				steps += 1
				want := clamp(ybot - full.y, 0, full.w)
				if want >= 2 && at.w == 0 {holes += 1} // 1 px: the block and the pixel grid round apart
				if ybot > full.y && at.w > 0 && at.y + at.w > ybot + 1 {over += 1} // a pane with no room at all is no pane
				if want >= 2 && at.w > 0 && abs(at.w - want) > 1.5 {wrong += 1}
			}
			mr_chk(bad, steps > 150 && holes == 0 && over == 0 && wrong == 0, fmt.tprintf("%d heights of the pane, 3 px apart: %d with a hole, %d over the edge, %d with another height than the room", steps, holes, over, wrong))
			mr_chk(bad, frame(h, d, 1390) == full, "...and it is whole again with room")
		}
	}

	@(private = "file")
	mr_number_part :: proc(bad: ^int, h: ^Headless_Gpu) {
		fmt.println("-- 2. a number beside its text --")
		saved := UI_SCALE
		defer UI_SCALE = saved
		for scale in ([]f32{1, 1.25, 1.5, 2}) {
			UI_SCALE = scale
			touch, out, n := 0, 0, 0
			worst := f32(1e9)
			for pre in ([]string{"", "- a\n  ", "> ", "> [!note] t\n> ", "1. a\n   "}) {
				for num in ([]string{"1.", "9.", "10.", "42.", "100.", "1000.", "1)", "12)"}) {
					src := fmt.tprintf("%s%s Text\n", pre, num)
					d := mr_tab(src, "C:\\x\\n.md")
					m := md_metrics(&h.text, 16 * scale)
					l := md_layout_ensure_for_test(&h.gfx, &h.text, d, &m, strings.index(src, num) - (2 if strings.has_prefix(pre, ">") else 0), 900)
					if l == nil || l.cls.kind != .List || l.cls.bullet != num {
						// The item's own line starts before its number (nested by spaces).
						at := strings.last_index_byte(src[:strings.index(src, num)], '\n') + 1
						l = md_layout_ensure_for_test(&h.gfx, &h.text, d, &m, at, 900)
					}
					if l == nil || l.cls.kind != .List || l.cls.bullet != num {
						mr_chk(bad, false, fmt.tprintf("fixture %q: the item is laid out", src))
						continue
					}
					w := f32(0)
					for r in num {w += plat.text_advance(&h.gfx, &h.text, r, md_bullet_px(&m), .Body)}
					gap := l.indent - (l.marker + w)
					n += 1
					worst = min(worst, gap / scale)
					if gap < 2 * scale {touch += 1}
					if l.marker < -20 * scale {out += 1}
					doc_close(d)
					free(d)
				}
			}
			mr_chk(bad, n == 40 && touch == 0 && out == 0, fmt.tprintf("at %.0f %%: %d items, %d numbers touch their text (smallest gap %.1f px), %d start outside the page", scale * 100, n, touch, worst, out))
		}
	}
}
