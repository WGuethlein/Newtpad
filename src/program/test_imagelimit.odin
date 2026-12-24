#+build-project-name !product
// Layer: program -- `imagelimittest`: which pictures the previews decode.
//
//   1. the size rule as a table (plat.image_bytes), sides first;
//   2. the same rule in front of a real decode: a PNG that is one pixel too wide;
//   3. the formats: Markdown's five, the HTML view's four, by content and never by
//      name, and what the block says about a refused one;
//   4. all pictures together: the textures' total, and the decoded pictures that
//      wait while no frame comes;
//   5. a large picture is decoded at the size it is drawn at, and its pixels are
//      right;
//   6. a picture in view is never evicted: whatever a page shows is decoded once,
//      and then the program rests.
//
// The dispatch arm is in test_modes.odin (modeguardtest and the sweep read it there).
package main

import "core:encoding/base64"
import "core:fmt"
import "core:hash"
import "core:os"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import plat "src:platform"

when NEWTPAD_TESTS {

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

	@(private = "file")
	il_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	// A PNG header of w x h, RGBA, with a pixel stream that is far too short: enough
	// for its size to be read.
	@(private = "file")
	il_png :: proc(w, h: u32) -> []u8 {
		b := make([dynamic]u8, context.temp_allocator)
		be32 :: proc(b: ^[dynamic]u8, v: u32) {append(b, u8(v >> 24), u8(v >> 16), u8(v >> 8), u8(v))}
		chunk :: proc(b: ^[dynamic]u8, tag: string, data: []u8) {
			be32(b, u32(len(data)))
			at := len(b)
			append(b, ..transmute([]u8)tag)
			append(b, ..data)
			be32(b, hash.crc32(b[at:]))
		}
		append(&b, 0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A)
		ihdr := [13]u8{u8(w >> 24), u8(w >> 16), u8(w >> 8), u8(w), u8(h >> 24), u8(h >> 16), u8(h >> 8), u8(h), 8, 6, 0, 0, 0}
		chunk(&b, "IHDR", ihdr[:])
		idat := [11]u8{0x78, 0x01, 0x01, 0x00, 0x00, 0xFF, 0xFF, 0x00, 0x00, 0x00, 0x01}
		chunk(&b, "IDAT", idat[:])
		chunk(&b, "IEND", nil)
		return b[:]
	}

	// A w x h BMP, all one color, (0x40, 0x80, 0xC0). `header` is the size of its
	// second header, which names the format's version: 12, 40, 108 (V4), 124 (V5).
	// `bits`: 24, or 1 with a palette, which makes 12 megapixels 1.5 MB of file.
	@(private = "file")
	il_bmp :: proc(w, h: int, header := 40, bits := 24) -> []u8 {
		le16 :: proc(b: ^[dynamic]u8, v: int) {append(b, u8(v), u8(v >> 8))}
		le32 :: proc(b: ^[dynamic]u8, v: int) {append(b, u8(v), u8(v >> 8), u8(v >> 16), u8(v >> 24))}
		row := (w * bits + 31) / 32 * 4
		palette := 8 if bits == 1 else 0
		b := make([dynamic]u8, 0, 14 + header + palette + row * h, context.temp_allocator)
		append(&b, 'B', 'M')
		le32(&b, 14 + header + palette + row * h)
		le32(&b, 0)
		le32(&b, 14 + header + palette)
		le32(&b, header)
		if header == 12 {
			le16(&b, w)
			le16(&b, h)
		} else {
			le32(&b, w)
			le32(&b, h)
		}
		le16(&b, 1)
		le16(&b, bits)
		if header > 12 {
			le32(&b, 0)
			le32(&b, row * h)
			for len(b) < 14 + header {append(&b, 0)}
			// V4 and V5 name their color space here: sRGB.
			if header >= 108 {copy(b[14 + 56:], "BGRs")}
		}
		if bits == 1 {append(&b, 0xC0, 0x80, 0x40, 0, 0, 0, 0, 0)}
		at := len(b)
		resize(&b, at + row * h)
		if bits == 24 {
			for y in 0 ..< h {
				for x in 0 ..< w {b[at + y * row + x * 3], b[at + y * row + x * 3 + 1], b[at + y * row + x * 3 + 2] = 0xC0, 0x80, 0x40}
			}
		}
		return b[:]
	}

	// A PNG of real pixels, w x h RGBA, in stored (not compressed) blocks.
	@(private = "file")
	il_png_pixels :: proc(w, h: int, px: proc(x, y: int) -> [4]u8) -> []u8 {
		raw := make([dynamic]u8, 0, (w * 4 + 1) * h, context.temp_allocator)
		for y in 0 ..< h {
			append(&raw, 0)
			for x in 0 ..< w {
				p := px(x, y)
				append(&raw, p[0], p[1], p[2], p[3])
			}
		}
		z := make([dynamic]u8, 0, len(raw) + len(raw) / 1000 + 64, context.temp_allocator)
		append(&z, 0x78, 0x01)
		for at := 0; at < len(raw); {
			n := min(65535, len(raw) - at)
			append(&z, 1 if at + n == len(raw) else 0, u8(n), u8(n >> 8), u8(~n), u8(~n >> 8))
			append(&z, ..raw[at:at + n])
			at += n
		}
		ad := hash.adler32(raw[:])
		append(&z, u8(ad >> 24), u8(ad >> 16), u8(ad >> 8), u8(ad))
		b := make([dynamic]u8, 0, len(z) + 100, context.temp_allocator)
		append(&b, ..il_png(u32(w), u32(h))[:33]) // the signature and IHDR
		chunk :: proc(b: ^[dynamic]u8, tag: string, data: []u8) {
			n := u32(len(data))
			append(b, u8(n >> 24), u8(n >> 16), u8(n >> 8), u8(n))
			at := len(b)
			append(b, ..transmute([]u8)tag)
			append(b, ..data)
			c := hash.crc32(b[at:])
			append(b, u8(c >> 24), u8(c >> 16), u8(c >> 8), u8(c))
		}
		chunk(&b, "IDAT", z[:])
		chunk(&b, "IEND", nil)
		return b[:]
	}

	// image_decode refuses the UI thread, so a test decode has one of its own.
	@(private = "file")
	Il_Job :: struct {
		data:    []u8,
		cap:     int,
		formats: plat.Image_Formats,
		level:   int,
		w, h:    int,
		img:     plat.Image, // pixels in the temp allocator
		pixels:  []u8,
		err:     plat.Image_Error,
	}
	@(private = "file")
	il_decode :: proc(data: []u8, cap: int, formats: plat.Image_Formats, level := 0) -> Il_Job {
		j := Il_Job{data = data, cap = cap, formats = formats, level = level}
		th := thread.create_and_start_with_data(&j, proc(p: rawptr) {
			j := (^Il_Job)(p)
			pick: plat.Image_Pick
			if j.level > 0 {pick = {proc(user: rawptr, w, h: int) -> int {return (^int)(user)^}, &j.level}}
			j.img, j.err = plat.image_decode(j.data, j.cap, j.formats, pick)
			j.w, j.h = j.img.w, j.img.h
		})
		thread.join(th)
		thread.destroy(th)
		if j.img.pixels != nil {
			j.pixels = make([]u8, len(j.img.pixels), context.temp_allocator)
			copy(j.pixels, j.img.pixels)
			delete(j.img.pixels)
			j.img.pixels = nil
		}
		return j
	}

	image_limit_test_run :: proc() -> int {
		bad := 0
		il_size_part(&bad)
		il_format_part(&bad)
		il_total_part(&bad)
		il_level_part(&bad)
		il_view_part(&bad)
		il_server_part(&bad)
		return bad
	}

	@(private = "file")
	il_size_part :: proc(bad: ^int) {
		fmt.println("-- 1. the size rule --")
		S :: plat.IMAGE_SIDE_MAX
		BIG :: int(max(u32))
		CAP :: MD_IMG_DECODE_CAP
		Row :: struct {
			w, h, cap, need: int,
			err:             plat.Image_Error,
		}
		for r in ([]Row {
				{1, 1, CAP, 4, .None},
				{4096, 4096, CAP, CAP, .None},
				{4097, 4096, CAP, 0, .Too_Large},
				{S, 1, CAP, S * 4, .None},
				{1, S, CAP, S * 4, .None},
				{S + 1, 1, CAP, 0, .Too_Large},
				{1, S + 1, CAP, 0, .Too_Large},
				{S, S, 1 << 30, 1 << 30, .None}, // the most any caller can ask for
				{S, S, (1 << 30) - 1, 0, .Too_Large},
				// Products that wrap in 64 bits: to a negative number, to 0, and to
				// a small one.
				{1_200_000_000, 2_000_000_000, CAP, 0, .Too_Large},
				{1 << 31, 1 << 31, CAP, 0, .Too_Large},
				{BIG, BIG, CAP, 0, .Too_Large},
				{BIG, BIG, max(int), 0, .Too_Large},
				{0, 5, CAP, 0, .Decode},
				{5, 0, CAP, 0, .Decode},
				{-1, 5, CAP, 0, .Decode},
			}) {
			need, err := plat.image_bytes(r.w, r.h, r.cap)
			il_chk(bad, need == r.need && err == r.err, fmt.tprintf("%d x %d under %d: %d bytes, %v (want %d, %v)", r.w, r.h, r.cap, need, err, r.need, r.err))
		}
		fmt.println("-- 2. the same rule in front of a decode --")
		// Refused before the converter is asked for anything: it reserves memory for
		// the whole picture.
		c0 := sync.atomic_load(&plat.image_test_converts)
		wide := il_decode(il_png(S + 1, 1), CAP, plat.IMAGE_FORMATS_MARKDOWN)
		il_chk(bad, wide.err == .Too_Large && wide.w == S + 1, fmt.tprintf("a PNG %d x 1 is too large (%v, read as %d x %d)", S + 1, wide.err, wide.w, wide.h))
		tall := il_decode(il_png(1, S + 1), CAP, plat.IMAGE_FORMATS_READER)
		il_chk(bad, tall.err == .Too_Large && tall.h == S + 1, fmt.tprintf("a PNG 1 x %d is too large (%v)", S + 1, tall.err))
		full := il_decode(il_png(4097, 4096), CAP, plat.IMAGE_FORMATS_MARKDOWN)
		il_chk(bad, full.err == .Too_Large, fmt.tprintf("a PNG 4097 x 4096 at full size is over the byte limit (%v)", full.err))
		huge := il_decode(il_png(8193, 8192), CAP, plat.IMAGE_FORMATS_MARKDOWN, level = 3)
		il_chk(bad, huge.err == .Too_Large, fmt.tprintf("a PNG 8193 x 8192 has too many pixels to be made smaller (%v)", huge.err))
		il_chk(bad, sync.atomic_load(&plat.image_test_converts) == c0, fmt.tprintf("...and none of the five reached the converter (%d)", sync.atomic_load(&plat.image_test_converts) - c0))
		edge := il_decode(il_png(S, 1), CAP, plat.IMAGE_FORMATS_MARKDOWN)
		il_chk(bad, edge.err != .Too_Large && sync.atomic_load(&plat.image_test_converts) == c0 + 1, fmt.tprintf("control: %d x 1 is not, and does (%v)", S, edge.err))
	}

	@(private = "file")
	il_note :: proc(h: ^Headless_Gpu, dir, src: string) -> ^Document {
		d := new(Document)
		doc_from_content_into(d, transmute([]u8)strings.clone(src), fmt.tprintf("%s\\note.md", dir), .UTF8)
		d.md_mode = .Preview
		return d
	}

	@(private = "file")
	il_dir :: proc() -> string {
		dir := fmt.aprintf("%s\\newtpad-imagelimittest-%d", os.get_env("TEMP", context.temp_allocator), time.tick_now()._nsec % 1000000007)
		os.make_directory(dir)
		return dir
	}

	@(private = "file")
	il_format_part :: proc(bad: ^int) {
		fmt.println("-- 3. the formats, by content and never by name --")
		bmp := il_bmp(3, 2)
		b := il_decode(bmp, MD_IMG_DECODE_CAP, plat.IMAGE_FORMATS_MARKDOWN)
		il_chk(bad, b.err == .None && b.w == 3 && b.h == 2, fmt.tprintf("a BMP decodes for Markdown (%v, %d x %d)", b.err, b.w, b.h))
		for header in ([]int{12, 40, 108, 124}) {
			b = il_decode(il_bmp(5, 3, header), MD_IMG_DECODE_CAP, plat.IMAGE_FORMATS_MARKDOWN)
			ok := b.err == .None && b.w == 5 && b.h == 3 && len(b.pixels) == 60
			for i := 0; ok && i < 60; i += 4 {ok = b.pixels[i] == 0x40 && b.pixels[i + 1] == 0x80 && b.pixels[i + 2] == 0xC0 && b.pixels[i + 3] == 0xFF}
			il_chk(bad, ok, fmt.tprintf("a BMP with a header of %d bytes: %v, %d x %d, the right color", header, b.err, b.w, b.h))
		}
		b = il_decode(bmp, MD_IMG_DECODE_CAP, plat.IMAGE_FORMATS_READER)
		il_chk(bad, b.err == .Format, fmt.tprintf("...and not for the HTML view (%v)", b.err))
		b = il_decode(bmp, MD_IMG_DECODE_CAP, {})
		il_chk(bad, b.err == .Format, fmt.tprintf("no list of formats decodes nothing (%v)", b.err))
		text := transmute([]u8)string("BMW builds cars, and this is a text about them.")
		b = il_decode(text, MD_IMG_DECODE_CAP, plat.IMAGE_FORMATS_MARKDOWN)
		il_chk(bad, b.err == .Format, fmt.tprintf("a text that starts with BM is not a BMP (%v)", b.err))

		h: Headless_Gpu
		if !headless_gpu_init(&h, 1000, 700, "imagelimittest") {
			il_chk(bad, false, "an offscreen device came up")
			return
		}
		defer headless_gpu_destroy(&h)
		dir := il_dir()
		defer delete(dir)
		md_img_test_root = strings.concatenate({dir, "\\"})
		defer {delete(md_img_test_root);md_img_test_root = ""}
		LOADED :: "“%s” could not be loaded."
		Row :: struct {
			name: string,
			data: []u8,
			note: string, // the block's whole text; "" when the picture shows
		}
		rows := []Row {
			{"dot.bmp", bmp, ""},
			{"dot.png", bmp, ""}, // the name does not matter, only what is in it
			{"photo.png", ht_tiff(), LOADED + MD_IMG_FORMATS_NOTE},
			{"photo.tif", ht_tiff(), LOADED + MD_IMG_FORMATS_NOTE},
			{"drawing.svg", transmute([]u8)string("<svg xmlns=\"http://www.w3.org/2000/svg\"/>"), LOADED + MD_IMG_FORMATS_NOTE},
			{"broken.png", il_png(4, 4)[:16], LOADED},
			{"wide.png", il_png(plat.IMAGE_SIDE_MAX + 1, 1), "“%s” is too large to show."},
		}
		m := md_metrics(&h.text, 16)
		for r in rows {
			f := fmt.tprintf("%s\\%s", dir, r.name)
			_ = os.write_entire_file(f, r.data)
			d := il_note(&h, dir, fmt.tprintf("![a](%s)\n", r.name))
			_ = md_layout_ensure_for_test(&h.gfx, &h.text, d, &m, 0, 700)
			ht_settle(&h.gfx)
			l := md_layout_ensure_for_test(&h.gfx, &h.text, d, &m, 0, 700)
			got := l.store if l.embed_msg else ""
			want := fmt.tprintf(r.note, r.name) if r.note != "" else ""
			il_chk(bad, got == want && (l.img_key != "") == (want == ""), fmt.tprintf("%s: %q, shown %v", r.name, got, l.img_key != ""))
			doc_close(d)
			free(d)
			os.remove(f)
		}
		when HTML_VIEW {
			// The HTML view's three sources keep the HTML view's list, whatever they are
			// called: a file, a `data:` address, a download. Each with a PNG as control.
			png := il_png_pixels(3, 2, proc(x, y: int) -> [4]u8 {return {1, 2, 3, 255}})
			f := fmt.tprintf("%s\\page.png", dir)
			for c in ([]struct {
					name: string,
					data: []u8,
					ok:   bool,
				}{{"a BMP", bmp, false}, {"a PNG", png, true}}) {
				_ = os.write_entire_file(f, c.data)
				d := il_note(&h, dir, "x\n")
				url := strings.concatenate({"data:image/png;base64,", base64.encode(c.data, allocator = context.temp_allocator)}, context.temp_allocator)
				_ = md_img_request(d, f, plat.IMAGE_FORMATS_READER)
				_ = md_img_request_data(d, "data|test", url)
				_ = md_img_request_bytes(d, "net|test", c.data)
				ht_settle(&h.gfx)
				for key in ([]string{md_img_reader_key(f), "data|test", "net|test"}) {
					e := md_img_peek(key)
					got := e != nil && e.state == .Ready
					il_chk(bad, e != nil && got == c.ok && e.format == !c.ok, fmt.tprintf("the HTML view, %s, %s: shown %v (%v)", key[:strings.index_byte(key, '|')], c.name, got, e.state if e != nil else Md_Img_State.Missing))
				}
				doc_close(d)
				free(d)
				os.remove(f)
			}
		}
		os.remove(dir)
	}

	@(private = "file")
	il_total_part :: proc(bad: ^int) {
		fmt.println("-- 4. all pictures together --")
		h: Headless_Gpu
		if !headless_gpu_init(&h, 1000, 700, "imagelimittest") {
			il_chk(bad, false, "an offscreen device came up")
			return
		}
		defer headless_gpu_destroy(&h)
		dir := il_dir()
		defer delete(dir)
		md_img_test_root = strings.concatenate({dir, "\\"})
		defer {delete(md_img_test_root);md_img_test_root = ""}
		names := []string{"a.bmp", "b.bmp", "c.bmp"}
		at :: proc(dir, name: string) -> string {return fmt.tprintf("%s\\%s", dir, name)}
		for n in names {_ = os.write_entire_file(at(dir, n), il_bmp(10, 10))} // 400 bytes each, decoded
		defer {
			for n in names {os.remove(at(dir, n))}
			os.remove(dir)
		}
		saved_total, saved_cache := g_md_img_total_cap, g_md_img_cache_cap
		defer g_md_img_total_cap, g_md_img_cache_cap = saved_total, saved_cache

		// Room for two of the three textures, whatever the cache would keep.
		{
			d := il_note(&h, dir, "x\n")
			g_md_img_total_cap = 1000
			for n in names {_ = md_img_request(d, at(dir, n))}
			ht_settle(&h.gfx)
			ready, large := 0, 0
			for n in names {
				e := md_img_peek(at(dir, n))
				if e != nil && e.state == .Ready {ready += 1}
				if e != nil && e.state == .Too_Large && e.tex.tex == nil {large += 1}
			}
			il_chk(bad, ready == 2 && large == 1 && md_images_bytes() == 800, fmt.tprintf("a total of 1000 bytes holds two pictures of 400: %d shown, %d too large, %d bytes", ready, large, md_images_bytes()))
			// Room comes back: the one that was refused is forgotten, so its block, which
			// waits, asks for it again.
			gen := g_md_img_gen
			g_md_img_total_cap = 1200
			md_images_merge(&h.gfx)
			gone := md_img_peek(at(dir, names[2])) == nil && g_md_img_gen != gen
			for n in names {_ = md_img_request(d, at(dir, n))}
			ht_settle(&h.gfx)
			il_chk(bad, gone && md_images_bytes() == 1200, fmt.tprintf("...and the third when there is room for it (forgotten %v, %d bytes)", gone, md_images_bytes()))
			doc_close(d)
			free(d)
			g_md_img_total_cap = saved_total
		}
		// No frame comes: the first decoded picture fills the cache's share, and the
		// next one is not decoded until it is taken.
		{
			d := il_note(&h, dir, "x\n")
			g_md_img_cache_cap = 400
			n0 := sync.atomic_load(&md_img_test_decodes)
			for n in names {_ = md_img_request(d, at(dir, n))}
			t0 := time.tick_now()
			for sync.atomic_load(&md_img_test_decodes) == n0 && time.tick_since(t0) < 5 * time.Second {time.sleep(time.Millisecond)}
			time.sleep(200 * time.Millisecond)
			held := sync.atomic_load(&md_img_test_decodes) - n0
			il_chk(bad, held == 1, fmt.tprintf("with no frame for 200 ms, one picture of three is decoded (%d)", held))
			g_md_img_cache_cap = saved_cache
			landed := ht_settle(&h.gfx)
			total := sync.atomic_load(&md_img_test_decodes) - n0
			il_chk(bad, landed && total == 3, fmt.tprintf("...and the rest when frames come again (%v, %d)", landed, total))
			doc_close(d)
			free(d)
		}
	}
	@(private = "file")
	il_level_part :: proc(bad: ^int) {
		fmt.println("-- 5. a large picture is decoded at the size it is drawn at --")
		Row :: struct {
			w, h:  int,
			fit:   Md_Img_Fit,
			level: int,
		}
		for r in ([]Row {
				{4000, 3000, {}, 0}, // no size known: full
				{4000, 3000, {col = 4000}, 0},
				{4000, 3000, {col = 2001}, 0},
				{4000, 3000, {col = 2000}, 1},
				{4000, 3000, {col = 700}, 2}, // 1000 x 750 for 700 x 525
				{4000, 3000, {sw = 100, col = 700}, 5}, // 125 x 94
				{4000, 3000, {sw = 300, sh = 1600, col = 700}, 0}, // stretched: the height needs it
				{1024, 1024, {sw = 10, col = 700}, 0}, // a megapixel stays whole
				{1025, 1024, {sw = 10, col = 700}, 6},
				{8000, 6000, {col = 8000}, 1}, // full size would be over the byte limit
				{8000, 6000, {col = 700}, 3},
				{16385, 1, {col = 700}, 0}, // refused whatever this says
			}) {
			got := md_img_level(r.w, r.h, r.fit)
			il_chk(bad, got == r.level, fmt.tprintf("%d x %d in %v: halved %d times (want %d)", r.w, r.h, r.fit, got, r.level))
		}
		// The pixels. One color stays that color, through the palette path and through
		// 24 bits; a side of an odd length rounds up.
		for bits in ([]int{1, 24}) {
			j := il_decode(il_bmp(401, 299, 40, bits), MD_IMG_DECODE_CAP, plat.IMAGE_FORMATS_MARKDOWN, level = 2)
			ok := j.err == .None && j.w == 401 && j.h == 299 && j.img.tw == 101 && j.img.th == 75 && len(j.pixels) == 101 * 75 * 4
			for i := 0; ok && i < len(j.pixels); i += 4 {ok = j.pixels[i] == 0x40 && j.pixels[i + 1] == 0x80 && j.pixels[i + 2] == 0xC0 && j.pixels[i + 3] == 0xFF}
			il_chk(bad, ok, fmt.tprintf("a %d-bit BMP of 401 x 299, halved twice: %v, %d x %d, one color", bits, j.err, j.img.tw, j.img.th))
		}
		// Transparent pixels weigh nothing: green beside a transparent red has no red
		// at the seam, which lies inside a halved pixel.
		seam := il_png_pixels(64, 8, proc(x, y: int) -> [4]u8 {return {0, 255, 0, 255} if x < 31 else {255, 0, 0, 0}})
		j := il_decode(seam, MD_IMG_DECODE_CAP, plat.IMAGE_FORMATS_MARKDOWN, level = 1)
		red, part := 0, 0
		for i := 0; i < len(j.pixels); i += 4 {
			if j.pixels[i + 3] > 0 && (j.pixels[i] > 2 || j.pixels[i + 2] > 2) {red += 1}
			if j.pixels[i + 3] > 0 && j.pixels[i + 3] < 255 && j.pixels[i + 1] >= 253 {part += 1}
		}
		il_chk(bad, j.err == .None && j.img.tw == 32 && red == 0 && part == 4, fmt.tprintf("green beside transparent red: %d pixels with red or blue in them, %d half transparent and green (%v)", red, part, j.err))
		// A JPEG: the same picture, only smaller. The average color says so.
		JPG := #load("../../tools/obsidian-ref/fixtures/img-photo.jpg", []u8)
		mean :: proc(px: []u8) -> (m: [3]f64) {
			for i := 0; i < len(px); i += 4 {for c in 0 ..< 3 {m[c] += f64(px[i + c])}}
			return m / f64(max(len(px) / 4, 1))
		}
		a := il_decode(JPG, MD_IMG_DECODE_CAP, plat.IMAGE_FORMATS_MARKDOWN)
		b := il_decode(JPG, MD_IMG_DECODE_CAP, plat.IMAGE_FORMATS_MARKDOWN, level = 1)
		ma, mb := mean(a.pixels), mean(b.pixels)
		near := true
		for c in 0 ..< 3 {if abs(ma[c] - mb[c]) > 2 {near = false}}
		il_chk(bad, a.err == .None && b.err == .None && b.img.tw == (a.w + 1) / 2 && b.w == a.w && near, fmt.tprintf("a JPEG of %d x %d, halved: %d x %d, average %.0f and %.0f", a.w, a.h, b.img.tw, b.img.th, ma, mb))
	}

	// One frame as the program makes one: the merge, then the draw. Returns how many
	// pictures it drew.
	@(private = "file")
	il_frame :: proc(h: ^Headless_Gpu, d: ^Document, width: f32) -> (drawn: int) {
		md_images_merge(&h.gfx)
		plat.text_frame_begin(&h.gfx, &h.text)
		plat.gfx_begin_frame(&h.gfx, 0, 0, 0)
		markdown_draw(&h.gfx, &h.quads, &h.text, d, 16, 20, 20 + width, 0, f32(h.gfx.height), d.md_top)
		plat.gfx_end_frame(&h.gfx, 0)
		for e in g_md_imgs {if e.dtick == g_md_img_tick && e.state == .Ready {drawn += 1}}
		free_all(context.temp_allocator)
		return
	}

	// Frames until nothing is being decoded for 5 of them, or `limit`.
	@(private = "file")
	il_rest :: proc(h: ^Headless_Gpu, d: ^Document, width: f32, limit := 60 * time.Second) -> (drawn: int, rested: bool) {
		t0 := time.tick_now()
		calm := 0
		for calm < 5 && time.tick_since(t0) < limit {
			drawn = il_frame(h, d, width)
			calm = 0 if md_images_pending() else calm + 1
			if calm == 0 {time.sleep(2 * time.Millisecond)}
		}
		return drawn, calm >= 5
	}

	@(private = "file")
	il_view_part :: proc(bad: ^int) {
		fmt.println("-- 6. what is in view is decoded once, and then the program rests --")
		h: Headless_Gpu
		if !headless_gpu_init(&h, 1000, 2000, "imagelimittest") {
			il_chk(bad, false, "an offscreen device came up")
			return
		}
		defer headless_gpu_destroy(&h)
		saved_scale, saved_col := UI_SCALE, g_md_column
		UI_SCALE, g_md_column = 1, .Full
		defer UI_SCALE, g_md_column = saved_scale, saved_col
		dir := il_dir()
		defer delete(dir)
		md_img_test_root = strings.concatenate({dir, "\\"})
		saved_total, saved_cache := g_md_img_total_cap, g_md_img_cache_cap
		PHOTOS :: 20
		photo := il_bmp(4000, 3000, 40, 1) // 12 megapixels, 48 MB decoded
		for k in 0 ..< PHOTOS {_ = os.write_entire_file(fmt.tprintf("%s\\p%d.bmp", dir, k), photo)}
		_ = os.write_entire_file(fmt.tprintf("%s\\big.bmp", dir), il_bmp(8000, 6000, 40, 1)) // 48 megapixels
		defer {
			for k in 0 ..< PHOTOS {os.remove(fmt.tprintf("%s\\p%d.bmp", dir, k))}
			os.remove(fmt.tprintf("%s\\big.bmp", dir))
			os.remove(dir)
			delete(md_img_test_root)
			md_img_test_root = ""
			g_md_img_total_cap, g_md_img_cache_cap = saved_total, saved_cache
		}
		decodes :: proc() -> int {return sync.atomic_load(&md_img_test_decodes)}

		// The page: n photos, 100 pixels wide, all of them in view at once.
		for n in ([]int{6, 20}) {
			sb := strings.builder_make()
			defer strings.builder_destroy(&sb)
			for k in 0 ..< n {fmt.sbprintf(&sb, "![a|100](p%d.bmp)\n\n", k)}
			d := il_note(&h, dir, strings.to_string(sb))
			n0 := decodes()
			drawn, rested := il_rest(&h, d, 900)
			n1 := decodes()
			least := drawn
			for _ in 0 ..< 200 {least = min(least, il_frame(&h, d, 900))}
			il_chk(bad, rested && drawn == n && n1 - n0 == n && decodes() == n1 && least == n && md_images_bytes() <= g_md_img_cache_cap, fmt.tprintf("%d photos of 12 megapixels: %d decodes until they rest, %d in the next 200 frames, all shown in each (%d), %.1f MB", n, n1 - n0, decodes() - n1, least, f64(md_images_bytes()) / (1024 * 1024)))
			doc_close(d)
			free(d)
		}
		// The rule by itself: far over the cap, with nothing to be made smaller.
		{
			g_md_img_cache_cap = 1
			sb := strings.builder_make()
			defer strings.builder_destroy(&sb)
			for k in 0 ..< 6 {fmt.sbprintf(&sb, "![a|100](p%d.bmp)\n\n", k)}
			d := il_note(&h, dir, strings.to_string(sb))
			n0 := decodes()
			drawn, rested := il_rest(&h, d, 900)
			n1 := decodes()
			for _ in 0 ..< 200 {_ = il_frame(&h, d, 900)}
			il_chk(bad, rested && drawn == 6 && n1 - n0 == 6 && decodes() == n1, fmt.tprintf("a cache of one byte: 6 photos in view, %d decodes, %d after they rest, %d shown", n1 - n0, decodes() - n1, drawn))
			// Out of view they go.
			other := il_note(&h, dir, "no pictures here\n")
			for _ in 0 ..< 10 {_ = il_frame(&h, other, 900)}
			il_chk(bad, md_images_bytes() == 0, fmt.tprintf("...and out of view, none is kept (%d bytes)", md_images_bytes()))
			doc_close(other)
			free(other)
			doc_close(d)
			free(d)
			g_md_img_cache_cap = saved_cache
		}
		// More pictures in view than the list is meant to hold (a long page on a tall
		// screen): it grows, and none is dropped for another. In two waves, as a scroll
		// brings them: the second finds the list full of pictures that are shown.
		{
			N :: MD_IMG_MAX_ENTRIES + 12
			d := il_note(&h, dir, "x\n")
			dot := il_bmp(10, 10)
			for k in 0 ..< N {_ = os.write_entire_file(fmt.tprintf("%s\\q%d.bmp", dir, k), dot)}
			n0 := decodes()
			n1 := 0
			ready := 0
			for frame in 0 ..< 400 {
				md_images_merge(&h.gfx)
				ready = 0
				for k in 0 ..< (N if frame >= 100 else MD_IMG_MAX_ENTRIES + 2) {if e := md_img_request(d, fmt.tprintf("%s\\q%d.bmp", dir, k)); e.state == .Ready {ready += 1}}
				free_all(context.temp_allocator)
				if frame < 200 || md_images_pending() {time.sleep(time.Millisecond)}
				if frame == 200 {n1 = decodes()}
			}
			il_chk(bad, ready == N && n1 - n0 == N && decodes() == n1, fmt.tprintf("%d pictures in every frame: %d decodes, %d in the last 200 frames, %d shown", N, n1 - n0, decodes() - n1, ready))
			for k in 0 ..< N {os.remove(fmt.tprintf("%s\\q%d.bmp", dir, k))}
			doc_close(d)
			free(d)
		}
		// A photo that is replaced on disk by one of another shape, and then needs more
		// detail: the new picture keeps its own shape, and is as sharp as it is drawn.
		{
			path := fmt.aprintf("%s\\shape.bmp", dir)
			defer delete(path)
			defer os.remove(path)
			_ = os.write_entire_file(path, il_bmp(4000, 3000, 40, 1))
			d := il_note(&h, dir, "![a](shape.bmp)\n")
			_, _ = il_rest(&h, d, 300)
			before := md_img_peek(path)
			was := before != nil && before.w == 4000 && before.h == 3000
			_ = os.write_entire_file(path, il_bmp(1000, 3000, 40, 1))
			drawn, rested := il_rest(&h, d, 1500)
			e := md_img_peek(path)
			got: [4]int
			if e != nil {got = {e.w, e.h, e.tex.w, e.tex.h}}
			il_chk(bad, was && rested && drawn == 1 && got == {1000, 3000, 1000, 3000}, fmt.tprintf("a 4000 x 3000 photo (shown %v) replaced by a 1000 x 3000 one: %d drawn, at rest %v, picture %d x %d, texture %d x %d", was, drawn, rested, got[0], got[1], got[2], got[3]))
			doc_close(d)
			free(d)
		}
		// One photo in a column that changes its width.
		{
			d := il_note(&h, dir, "![a](p0.bmp)\n")
			key := fmt.aprintf("%s\\p0.bmp", dir)
			defer delete(key)
			size :: proc(key: string) -> int {
				e := md_img_peek(key)
				return e.tex.w if e != nil else 0
			}
			Step :: struct {
				width:         f32,
				decodes, size: int,
			}
			n0 := decodes()
			bad0 := bad^
			got: [6][2]int
			steps := [6]Step{{700, 1, 1000}, {750, 1, 1000}, {1500, 2, 2000}, {700, 2, 2000}, {950, 2, 2000}, {2500, 3, 4000}}
			for s, i in steps {
				drawn, rested := il_rest(&h, d, s.width)
				got[i] = {decodes() - n0, size(key)}
				if !rested || drawn != 1 || got[i] != {s.decodes, s.size} {bad^ += 1}
			}
			bad^ = bad0
			ok := true
			for s, i in steps {if got[i] != {s.decodes, s.size} {ok = false}}
			il_chk(bad, ok, fmt.tprintf("a column of 700, 750, 1500, 700, 950, 2500: decodes and texture width %v (want %v)", got, steps))
			// The old texture shows until the new one lands: never a frame without it.
			doc_close(d)
			free(d)
			d = il_note(&h, dir, "![a](p0.bmp)\n")
			_, _ = il_rest(&h, d, 700)
			least := 1
			t0 := time.tick_now()
			for size(key) == 1000 && time.tick_since(t0) < 20 * time.Second {least = min(least, il_frame(&h, d, 1500))}
			il_chk(bad, least == 1 && size(key) == 2000, fmt.tprintf("while it is decoded again it stays on screen (%d in every frame, then %d wide)", least, size(key)))
			// Over the cap in a narrow column: once more, smaller, and then rest.
			g_md_img_cache_cap = 8 * 1024 * 1024
			n1 := decodes()
			drawn, rested := il_rest(&h, d, 700)
			for _ in 0 ..< 50 {_ = il_frame(&h, d, 700)}
			il_chk(bad, rested && drawn == 1 && decodes() == n1 + 1 && size(key) == 1000, fmt.tprintf("over the cap in a column of 700: %d decode more, %d wide", decodes() - n1, size(key)))
			g_md_img_cache_cap = saved_cache
			doc_close(d)
			free(d)
		}
		// A photo that would be over the byte limit at full size.
		{
			d := il_note(&h, dir, "![a](big.bmp)\n")
			drawn, rested := il_rest(&h, d, 900)
			e := md_img_peek(fmt.tprintf("%s\\big.bmp", dir))
			il_chk(bad, rested && drawn == 1 && e != nil && e.w == 8000 && e.tex.w == 1000, fmt.tprintf("a photo of 48 megapixels shows (%v, texture %d wide)", e.state if e != nil else Md_Img_State.Missing, e.tex.w if e != nil else 0))
			doc_close(d)
			free(d)
		}
	}

	// A share that answers at once, with a BMP of 10 x 10.
	@(private = "file")
	il_share :: proc(path: string) -> (data: []u8, ok: bool, err: u32) {
		src := il_bmp(10, 10)
		data = make([]u8, len(src))
		copy(data, src)
		return data, true, 0
	}
	@(private = "file")
	il_drive :: proc(letter: u8) -> (kind: u32, target: string) {
		if letter == 'N' {return plat.DRIVE_REMOTE, `\Device\LanmanRedirector\;N:00000000000abcde\files.intranet.test\share`}
		return plat.DRIVE_FIXED, ""
	}

	@(private = "file")
	il_server_part :: proc(bad: ^int) {
		fmt.println("-- 6. a server is not blamed for a frame that does not come --")
		h: Headless_Gpu
		if !headless_gpu_init(&h, 1000, 700, "imagelimittest") {
			il_chk(bad, false, "an offscreen device came up")
			return
		}
		defer headless_gpu_destroy(&h)
		saved_cache, saved_job := g_md_img_cache_cap, g_md_net_job_timeout
		plat.g_drive_fake = il_drive
		plat.drive_cache_reset()
		md_img_net_fake = il_share
		md_net_down_reset()
		defer {
			g_md_img_cache_cap, g_md_net_job_timeout = saved_cache, saved_job
			plat.g_drive_fake = nil
			plat.drive_cache_reset()
			md_img_net_fake = nil
			md_net_down_reset()
		}
		// Room for one decoded picture, a watchdog of 100 ms, and no frame for 400:
		// a dialog of Windows' own is open.
		g_md_img_cache_cap = 400
		g_md_net_job_timeout = 100 * time.Millisecond
		d := il_note(&h, "C:\\none", "x\n")
		names := []string{`N:\a.bmp`, `N:\b.bmp`, `N:\c.bmp`, `N:\d.bmp`}
		for n in names {_ = md_img_request(d, n)}
		time.sleep(400 * time.Millisecond)
		md_img_net_watch() // the first thing after the dialog, before the merge
		down := md_net_is_down("files.intranet.test")
		g_md_img_cache_cap = saved_cache
		ht_settle(&h.gfx)
		ready := 0
		for n in names {if e := md_img_peek(n); e != nil && e.state == .Ready {ready += 1}}
		il_chk(bad, !down && ready == 4, fmt.tprintf("four pictures on a healthy share, behind a dialog: down %v, %d of 4 shown", down, ready))
		doc_close(d)
		free(d)
	}
}
