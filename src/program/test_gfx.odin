#+build-project-name !product
// Layer: program -- the graphics device at start-up and in software.
//
// `gfxwarptest`: the device ladder's two rungs draw the same frame. A real
// frame (render_frame: tabs, menu row, editor text with a selection, a Markdown
// preview) is drawn once on the hardware device and once on WARP through the
// ladder's own override, read back, and compared pixel by pixel. Then the
// adapter facts: a device made on the Basic Render Driver adapter is software
// even when the rung was .HARDWARE. Then a hidden window with the real
// flip-model swap chain on WARP, made from the device's own factory.
//
// The dispatch arms are in test_modes.odin (modeguardtest reads them there).
package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	gx_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	GX_W :: 800
	@(private = "file")
	GX_H :: 500

	@(private = "file")
	Gx_Scene :: enum {
		Text, // editor text, a selection, the chrome's rounded quads
		Markdown, // a Markdown file in Split: the preview's blocks
	}

	@(private = "file")
	Gx_Frame :: struct {
		ok:       bool,
		software: bool,
		how:      plat.Gfx_How,
		vendor:   u32,
		name:     string,
		pixels:   []u8,
		glyphs:   int, // glyph quads with a size
		inked:    int, // ...whose rect in the readback is not one flat color
	}

	@(private = "file")
	gx_doc :: proc(app: ^App, scene: Gx_Scene) -> ^Document {
		sb := strings.builder_make(context.temp_allocator)
		name := "scene.txt"
		switch scene {
		case .Text:
			for i in 0 ..< 30 {fmt.sbprintf(&sb, "line %02d: the quick brown fox jumps over the lazy dog {{ x = %d; }}\n", i, i * 7)}
		case .Markdown:
			name = "scene.md"
			strings.write_string(&sb, "# A heading\n\nSome *emphasis*, some **bold** and `code`.\n\n- one\n- two\n\n> a quote\n\n```\nfenced block\n```\n")
		}
		src := strings.to_string(sb)
		buf := make([]u8, len(src))
		copy(buf, src)
		d := new(Document)
		d^ = doc_from_content(buf, name, .UTF8)
		app_activate(app, app_add(app, d))
		for !doc_index_done(d) {time.sleep(time.Millisecond)}
		switch scene {
		case .Text:
			d.anchor, d.cursor = 70, 260 // a selection over three rows
		case .Markdown:
			d.md_mode = .Split
		}
		return d
	}

	// One frame of `scene` on the device the ladder gives with `software` forced
	// or not. The readback and the glyph quads the frame drew.
	@(private = "file")
	gx_frame :: proc(scene: Gx_Scene, software: bool) -> (f: Gx_Frame) {
		plat.gfx_force_software(software)
		defer plat.gfx_force_software(false)
		h: Headless_Gpu
		if !headless_gpu_init(&h, GX_W, GX_H, "gfxwarptest") {
			fmt.printfln("  FAIL %s arm: no device (hardware 0x%X, warp 0x%X)", "warp" if software else "hardware", u32(h.gfx.hr_hardware), u32(h.gfx.hr_warp))
			return
		}
		defer headless_gpu_destroy(&h)
		f.software, f.how, f.vendor = h.gfx.software, h.gfx.how, h.gfx.vendor
		f.name = strings.clone(plat.gfx_adapter_name(&h.gfx), context.temp_allocator)
		app: App
		menu_init(&app.menu)
		app.settings = settings_default()
		rc := Render_Ctx{&h.gfx, &h.text, &h.quads, &app, &h.window, 0, 0, 0, true}
		active_render_ctx = &rc
		defer active_render_ctx = nil
		BASE_PX = f32(clamp(app.settings.font_size, FONT_SIZE_MIN, FONT_SIZE_MAX))
		metrics_recompute(&rc)
		gx_doc(&app, scene)
		menu_bar_apply(&app, GX_W)
		glyphs := make([dynamic]plat.Text_Instance, context.temp_allocator)
		render_frame(&rc, false) // warm: fills the atlas, settles layout
		render_frame(&rc, false)
		plat.draw_capture(&glyphs)
		render_frame(&rc, false)
		plat.draw_capture(nil)
		px, rok := plat.gfx_readback_bgra(&h.gfx, context.temp_allocator)
		app_destroy(&app)
		if !rok {return}
		f.pixels, f.ok = px, true
		for g in glyphs {
			if g.size.x < 2 || g.size.y < 2 {continue}
			// Only glyphs wholly inside the frame and above its bottom strip: rows
			// past the bottom are clipped by the viewport, and the editor's last
			// partial row is queued under the footer, which is drawn over it.
			if g.pos.x < 0 || g.pos.y < 0 || g.pos.x + g.size.x > GX_W || g.pos.y + g.size.y > GX_H - 60 {continue}
			f.glyphs += 1
			if gx_rect_varies(px, g.pos.x, g.pos.y, g.size.x, g.size.y) {f.inked += 1}
		}
		return
	}

	// Does the readback hold more than one color inside the rect? A glyph drawn
	// over a flat background does; a glyph that drew nothing does not.
	@(private = "file")
	gx_rect_varies :: proc(px: []u8, x, y, w, h: f32) -> bool {
		x0, y0 := max(int(x), 0), max(int(y), 0)
		x1, y1 := min(int(x + w + 0.999), GX_W), min(int(y + h + 0.999), GX_H)
		if x0 >= x1 || y0 >= y1 {return false}
		first := (y0 * GX_W + x0) * 4
		for yy in y0 ..< y1 {
			for xx in x0 ..< x1 {
				i := (yy * GX_W + xx) * 4
				for c in 0 ..< 3 {
					d := int(px[i + c]) - int(px[first + c])
					if d > 30 || d < -30 {return true}
				}
			}
		}
		return false
	}

	// The frame's clear (G5): the exact sRGB bytes the theme asked for. In
	// software only inside the viewport -- the swap chain's buffer is far larger
	// than the window, and clearing all of it cost WARP 5.4 ms a frame. On
	// hardware the whole buffer, as before (the plain clear every driver runs).
	// And in software on a device that reports ClearView unsupported (the hook),
	// the whole buffer too, with no 11.1 context held.
	@(private = "file")
	gx_clear_rows :: proc(bad: ^int, software: bool, no_clear_view := false) {
		label := "warp" if software else "hardware"
		if no_clear_view {label = "warp, ClearView reported unsupported"}
		plat.gfx_force_software(software)
		defer plat.gfx_force_software(false)
		plat.g_test_no_clear_view = no_clear_view
		g, ok := plat.gfx_init_offscreen(64, 64)
		plat.g_test_no_clear_view = false
		if !ok {
			gx_chk(bad, false, fmt.tprintf("%s: a device for the clear", label))
			return
		}
		defer plat.gfx_destroy(&g)
		partial := software && !no_clear_view
		gx_chk(bad, g.software == software && (g.ctx1 != nil) == partial, fmt.tprintf("%s: software=%v, the 11.1 context held=%v (want %v)", label, g.software, g.ctx1 != nil, partial))
		A := [3]u8{0x22, 0x1F, 0x1C} // the dark theme's page, #221F1C
		B := [3]u8{0xF1, 0xEE, 0xE9}
		plat.gfx_begin_frame(&g, f32(A[0]) / 255, f32(A[1]) / 255, f32(A[2]) / 255)
		plat.gfx_end_frame(&g)
		// A window half the buffer's size: the next clear must stop at its edge.
		g.width, g.height = 32, 32
		plat.gfx_begin_frame(&g, f32(B[0]) / 255, f32(B[1]) / 255, f32(B[2]) / 255)
		plat.gfx_end_frame(&g)
		g.width, g.height = 64, 64
		px, rok := plat.gfx_readback_bgra(&g, context.temp_allocator)
		if !rok {
			gx_chk(bad, false, fmt.tprintf("%s: a readback", label))
			return
		}
		at :: proc(px: []u8, x, y: int) -> [3]u8 {i := (y * 64 + x) * 4;return {px[i + 2], px[i + 1], px[i]}}
		gx_chk(bad, at(px, 0, 0) == B && at(px, 31, 31) == B, fmt.tprintf("%s: the clear writes the exact color asked for (#%02X%02X%02X, got #%02X%02X%02X)", label, B[0], B[1], B[2], at(px, 0, 0)[0], at(px, 0, 0)[1], at(px, 0, 0)[2]))
		if partial {
			gx_chk(bad, at(px, 32, 0) == A && at(px, 0, 32) == A && at(px, 63, 63) == A, fmt.tprintf("%s: ...and only inside the viewport (outside still #%02X%02X%02X: got #%02X%02X%02X)", label, A[0], A[1], A[2], at(px, 63, 63)[0], at(px, 63, 63)[1], at(px, 63, 63)[2]))
		} else {
			gx_chk(bad, at(px, 32, 0) == B && at(px, 0, 32) == B && at(px, 63, 63) == B, fmt.tprintf("%s: ...and over the whole buffer (outside the viewport #%02X%02X%02X too: got #%02X%02X%02X)", label, B[0], B[1], B[2], at(px, 63, 63)[0], at(px, 63, 63)[1], at(px, 63, 63)[2]))
		}
	}

	// About's Graphics row, as the sheet lays it out and the frame draws it: the
	// row's text names the adapter, says software exactly when the device is,
	// and every visible character of it is a glyph inside the row's own lines.
	@(private = "file")
	gx_about_row :: proc(bad: ^int, software: bool) {
		label := "warp" if software else "hardware"
		fmt.printfln("-- About's Graphics row, %s --", label)
		plat.gfx_force_software(software)
		defer plat.gfx_force_software(false)
		W, H :: 1280, 800
		h: Headless_Gpu
		if !headless_gpu_init(&h, W, H, "gfxwarptest") {
			gx_chk(bad, false, fmt.tprintf("%s: a device", label))
			return
		}
		defer headless_gpu_destroy(&h)
		app: App
		menu_init(&app.menu)
		app.settings = settings_default()
		rc := Render_Ctx{&h.gfx, &h.text, &h.quads, &app, &h.window, 0, 0, 0, true}
		active_render_ctx = &rc
		defer active_render_ctx = nil
		BASE_PX = f32(clamp(app.settings.font_size, FONT_SIZE_MIN, FONT_SIZE_MAX))
		metrics_recompute(&rc)
		app_new_scratch(&app)
		defer app_destroy(&app)
		gfx_about_set(&app, &h.gfx)
		sheet_open(&app, false)
		sheet_section_set(&app, .About)
		L, m := sheet_layout_for(&app, &h.text, W, H)
		r := -1
		for i in 0 ..< m.n {if m.rows[i].label == "Graphics" {r = i}}
		gx_chk(bad, r >= 0, fmt.tprintf("%s: About has a Graphics row", label))
		if r < 0 {return}
		desc := m.rows[r].desc
		name := plat.gfx_adapter_name(&h.gfx)
		gx_chk(bad, len(name) > 0 && strings.has_prefix(desc, name), fmt.tprintf("%s: it names the adapter (%q)", label, desc))
		gx_chk(bad, strings.contains(desc, "(software, no graphics acceleration)") == software, fmt.tprintf("%s: it says software exactly when the device is (software=%v)", label, h.gfx.software))
		row := L.rows[r]
		joined := strings.builder_make(context.temp_allocator)
		for k in 0 ..< row.n_desc {strings.write_string(&joined, desc[row.lines[k].lo:row.lines[k].hi])}
		want_ink := 0
		for c in desc {if c != ' ' {want_ink += 1}}
		glyphs := make([dynamic]plat.Text_Instance, context.temp_allocator)
		render_frame(&rc, false)
		plat.draw_capture(&glyphs)
		render_frame(&rc, false)
		plat.draw_capture(nil)
		in_desc := 0
		for g in glyphs {
			if g.size.x <= 0 {continue}
			cx, cy := g.pos.x + g.size.x * 0.5, g.pos.y + g.size.y * 0.5
			for k in 0 ..< row.n_desc {
				d := row.desc[k]
				if row.desc_in[k] && cx >= d.x && cx < d.x + d.w && cy >= d.y && cy < d.y + d.h {in_desc += 1;break}
			}
		}
		nospace :: proc(s: string) -> string {
			out, _ := strings.remove_all(s, " ", context.temp_allocator)
			return out
		}
		gx_chk(bad, !row.cut && nospace(strings.to_string(joined)) == nospace(desc), fmt.tprintf("%s: the row's lines hold the whole text, uncut (%q)", label, strings.to_string(joined)))
		gx_chk(bad, in_desc == want_ink, fmt.tprintf("%s: the frame draws it there: %d glyphs in the row's lines for %d visible characters", label, in_desc, want_ink))
		free_all(context.temp_allocator)
	}

	// The one-time note: the first software start shows it and
	// records that it did; the next start does not; a hardware start never does;
	// another notice is not replaced by it.
	@(private = "file")
	gx_note_rows :: proc(bad: ^int) {
		fmt.println("-- the one-time software note --")
		soft, hard: plat.Gfx
		soft.software, hard.software = true, false
		{
			app: App
			app.settings = settings_default()
			gx_chk(bad, !gfx_software_note(&app, &hard) && app.notice == "", "a hardware start: no note")
			gx_chk(bad, !app.settings.gfx_note_shown, "...and nothing recorded")
			app_note(&app, "Not opened: 1 file could not be read.")
			gx_chk(bad, !gfx_software_note(&app, &soft) && app.notice == "Not opened: 1 file could not be read.", "another start-up notice is showing: it is not replaced")
			gx_chk(bad, !app.settings.gfx_note_shown, "...and the note waits behind it (nothing recorded yet)")
			notice_next(&app) // the other one goes (closed or expired)
			gx_chk(bad, app.notice == GFX_SOFTWARE_NOTE && app.settings.gfx_note_shown, fmt.tprintf("then it shows, and is recorded only now: %q, %v", app.notice, app.settings.gfx_note_shown))
			// Put the store back the way the next block's precondition expects.
			settings_save(settings_default())
			app_destroy(&app)
		}
		{
			// A store that never showed it, whatever an earlier run left here.
			settings_save(settings_default())
			app: App
			app.settings = settings_load() // the first start ever on this store
			gx_chk(bad, !app.settings.gfx_note_shown, "precondition: a store that never showed it")
			gx_chk(bad, gfx_software_note(&app, &soft) && app.notice == GFX_SOFTWARE_NOTE, fmt.tprintf("the first software start shows it: %q", app.notice))
			app_destroy(&app)
		}
		{
			app: App
			app.settings = settings_load() // the next start, from what the first one saved
			gx_chk(bad, app.settings.gfx_note_shown, "settings.txt remembers that it was shown")
			gx_chk(bad, !gfx_software_note(&app, &soft) && app.notice == "", "the second software start does not show it")
			app_destroy(&app)
		}
		{
			// A window whose copy of the settings is older than the file (a
			// torn-off window; another window changed a setting since): the note
			// writes its one key and leaves the rest as the file has them.
			stale := settings_default()
			newer := settings_default()
			newer.caret_blink = !stale.caret_blink
			newer.tab_width = stale.tab_width + 2
			settings_save(newer)
			app: App
			app.settings = stale
			gx_chk(bad, gfx_software_note(&app, &soft), "a window with an older copy of the settings shows the note")
			disk := settings_load()
			gx_chk(bad, disk.gfx_note_shown && disk.caret_blink == newer.caret_blink && disk.tab_width == newer.tab_width, fmt.tprintf("...and writes only its key: shown %v, caret_blink %v (want %v), tab_width %d (want %d)", disk.gfx_note_shown, disk.caret_blink, newer.caret_blink, disk.tab_width, newer.tab_width))
			app_destroy(&app)
		}
	}

	// The tolerance between the two devices, fixed from the first runs: on an
	// RTX 4090 against WARP (2026-12-19) the largest difference was 2/255, on
	// 2.4% (text) and 0.7% (Markdown) of pixels, and NO pixel was beyond 2.
	// Rasterization rules are the same; WARP and a GPU round a blended edge one or
	// two steps apart. The share leaves room for a different GPU's rounding only.
	@(private = "file")
	GX_MAX_CHANNEL_DIFF :: 2 // out of 255
	@(private = "file")
	GX_MIN_EQUAL_SHARE :: 0.9999 // of pixels within GX_MAX_CHANNEL_DIFF

	gfx_warp_test :: proc() -> int {
		bad := 0
		fmt.println("gfxwarptest:")
		g_theme = theme_dark()

		for scene in Gx_Scene {
			fmt.printfln("-- the same frame on both rungs: %v --", scene)
			hw := gx_frame(scene, false)
			sw := gx_frame(scene, true)
			gx_chk(&bad, hw.ok, "hardware arm: a device and a readback")
			gx_chk(&bad, sw.ok, "warp arm: a device and a readback")
			if !hw.ok || !sw.ok {continue}
			gx_chk(&bad, sw.software && sw.how == .Warp_Forced && sw.vendor == 0x1414, fmt.tprintf("the forced rung is WARP, and says so (software=%v how=%v vendor 0x%04X %q)", sw.software, sw.how, sw.vendor, sw.name))
			// On this machine the first rung is a real GPU. On one where it is not
			// (a VM), the comparison below is software against software: still a
			// valid run, said here rather than reported as a pass of the ladder.
			if hw.software {
				fmt.printfln("  note the hardware rung landed on a software adapter here (%q): both arms are software", hw.name)
			} else {
				gx_chk(&bad, hw.how == .Hardware && hw.name != sw.name, fmt.tprintf("the first rung is the hardware adapter (%q), not WARP's (%q)", hw.name, sw.name))
			}
			diff, any, maxd := 0, 0, 0
			for i := 0; i + 3 < len(hw.pixels) && i + 3 < len(sw.pixels); i += 4 {
				m := 0
				for c in 0 ..< 3 {
					d := abs(int(hw.pixels[i + c]) - int(sw.pixels[i + c]))
					m = max(m, d)
				}
				maxd = max(maxd, m)
				if m > 0 {any += 1}
				if m > GX_MAX_CHANNEL_DIFF {diff += 1}
			}
			total := GX_W * GX_H
			share := 1 - f64(diff) / f64(total)
			fmt.printfln("  seen: max channel difference %d/255; %d of %d pixels differ at all, %d beyond %d (%.5f equal)", maxd, any, total, diff, GX_MAX_CHANNEL_DIFF, share)
			gx_chk(&bad, len(hw.pixels) == len(sw.pixels) && share >= GX_MIN_EQUAL_SHARE, fmt.tprintf("the two frames match within %d/255 on at least %.2f%% of pixels",GX_MAX_CHANNEL_DIFF, GX_MIN_EQUAL_SHARE * 100))
			for f, k in ([]^Gx_Frame{&hw, &sw}) {
				gx_chk(&bad, f.glyphs >= 40 && f.inked * 100 >= f.glyphs * 99, fmt.tprintf("%s: the glyphs the frame drew have ink where they were placed (%d of %d)", "hardware" if k == 0 else "warp", f.inked, f.glyphs))
			}
			free_all(context.temp_allocator)
		}

		fmt.println("-- the clear: the exact color; the viewport only in software, the whole buffer on hardware --")
		for software in ([]bool{false, true}) {gx_clear_rows(&bad, software)}
		gx_clear_rows(&bad, true, no_clear_view = true)
		for software in ([]bool{false, true}) {gx_about_row(&bad, software)}
		gx_note_rows(&bad)

		fmt.println("-- the adapter, not the rung, says software --")
		{
			// What a .HARDWARE request gets over Remote Desktop: the Basic Render
			// Driver. gfx_adopt_device is the ladder's own recording step.
			g, ok := plat.gfx_test_init_offscreen_basic_render(64, 64)
			gx_chk(&bad, ok, "a device on the Basic Render Driver adapter (driver type UNKNOWN)")
			if ok {
				gx_chk(&bad, g.how == .Hardware && g.software, fmt.tprintf("basic-render-driver adapter reports software (how=%v software=%v %q)", g.how, g.software, plat.gfx_adapter_name(&g)))
				buf: [256]u8
				d := plat.gfx_describe(&g, buf[:])
				gx_chk(&bad, strings.contains(d, "software=true") && strings.has_prefix(d, "hardware, adapter \""), fmt.tprintf("the log line says so: %s", d))
				plat.gfx_destroy(&g)
			}
		}

		fmt.println("-- a hidden window, the real swap chain, on each rung --")
		for software in ([]bool{false, true}) {
			plat.gfx_force_software(software)
			label := "warp" if software else "hardware"
			window := plat.window_create("Newtpad gfxwarptest", 640, 480)
			gfx, step, hr := plat.gfx_init_ex(window)
			gx_chk(&bad, step == .None, fmt.tprintf("%s: the windowed init worked (step %v, 0x%X)", label, step, u32(hr)))
			if step != .None {
				plat.gfx_force_software(false)
				continue
			}
			text, tok := plat.text_init(&gfx)
			qp, qok := plat.quads_init(&gfx)
			gx_chk(&bad, tok && qok, fmt.tprintf("%s: the text and quad pipelines", label))
			gx_chk(&bad, gfx.software == software, fmt.tprintf("%s: software=%v", label, gfx.software))
			gx_chk(&bad, plat.gfx_swapchain_factory_is_device_factory(&gfx), fmt.tprintf("%s: swap chain factory == the device adapter's factory", label))
			sts: [3]plat.Device_Status
			for i in 0 ..< 3 {
				if i == 2 {plat.gfx_resize(&gfx, 900, 700)}
				plat.text_frame_begin(&gfx, &text)
				plat.gfx_begin_frame(&gfx, 0.1, 0.1, 0.1)
				plat.quads_draw(&gfx, &qp, []plat.Quad{{pos = {10, 10}, size = {100, 40}, color = {1, 0.5, 0.2, 1}, radius = {6, 6, 6, 6}}})
				plat.text_draw(&gfx, &text, "hello, swap chain", 20, 80, 16, {1, 1, 1, 1})
				sts[i] = plat.gfx_end_frame(&gfx, 0)
			}
			gx_chk(&bad, sts == {.Ok, .Ok, .Ok}, fmt.tprintf("%s: two frames, a resize and a third frame all present Ok (%v)", label, sts))
			plat.gfx_destroy(&gfx) // the hidden window stays until the process ends, as in devicelosttest
			plat.gfx_force_software(false)
		}
		return bad
	}

	// --- devicelosttest: recovery ----------------------------
	//
	// The device is lost, device_recover makes it all again, and the next frame
	// is the frame before the loss, pixel for pixel. Through render_frame, so
	// every pipeline the product draws with is in the picture: text (a new atlas),
	// shapes, and a preview image (a new texture and image pipeline). The old
	// device is held alive across the recovery, so "a new device" is pointer
	// identity that cannot pass by address reuse. Called from the devicelosttest
	// arm (test_modes.odin), after its older "goes inert" half.

	@(private = "file")
	DR_W :: 900
	@(private = "file")
	DR_H :: 600

	@(private = "file")
	Dr_Scene :: enum {
		Text, // editor text, a selection, the chrome
		Image, // a Markdown preview with a picture in it
		Question, // a dirty tab with its Close question showing
	}

	@(private = "file")
	dr_scene :: proc(app: ^App, scene: Dr_Scene, dir: string) -> ^Document {
		src: string
		name := fmt.tprintf("%s\\dr-scene.txt", dir)
		switch scene {
		case .Text, .Question:
			sb := strings.builder_make(context.temp_allocator)
			for i in 0 ..< 30 {fmt.sbprintf(&sb, "line %02d: the quick brown fox jumps over the lazy dog {{ x = %d; }}\n", i, i * 7)}
			src = strings.to_string(sb)
		case .Image:
			// A 96 x 64 picture with an edge in it: a texture that drew nothing,
			// or drew the old device's, does not match.
			W, H :: 96, 64
			px := make([]u8, W * H * 4, context.temp_allocator)
			for y in 0 ..< H {
				for x in 0 ..< W {
					i := (y * W + x) * 4
					px[i], px[i + 1], px[i + 2], px[i + 3] = u8(x * 2), u8(y * 3), 200 if x < W / 2 else 40, 255
				}
			}
			bmp_write(fmt.tprintf("%s\\dr-pic.bmp", dir), px, W, H)
			name = fmt.tprintf("%s\\dr-scene.md", dir)
			src = "# A picture\n\n![](dr-pic.bmp)\n\nText under it.\n"
		}
		buf := make([]u8, len(src))
		copy(buf, src)
		d := new(Document)
		d^ = doc_from_content(buf, name, .UTF8)
		app_activate(app, app_add(app, d))
		for !doc_index_done(d) {time.sleep(time.Millisecond)}
		switch scene {
		case .Text:
			d.anchor, d.cursor = 70, 260
		case .Image:
			d.md_mode = .Preview
		case .Question:
			d.modified = true
			question_ask(app, Question{kind = .Close_Tab}, d)
		}
		return d
	}

	// The frames the main loop would draw until the picture settles: images merged
	// at the top of each, as main does, and decodes waited for.
	@(private = "file")
	dr_settle :: proc(gfx: ^plat.Gfx, rc: ^Render_Ctx) {
		for _ in 0 ..< 3 {
			md_images_merge(gfx)
			render_frame(rc, false)
			for k := 0; md_images_pending() && k < 400; k += 1 {time.sleep(5 * time.Millisecond)}
		}
		md_images_merge(gfx)
		render_frame(rc, false)
	}

	@(private = "file")
	dr_offscreen_frame :: proc(h: ^Headless_Gpu, rc: ^Render_Ctx) -> []u8 {
		dr_settle(&h.gfx, rc)
		render_frame(rc, false)
		// The heap, not the temp arena: a frame compared with a later one must not
		// share memory a free_all in between could hand to the later readback.
		px, ok := plat.gfx_readback_bgra(&h.gfx)
		return px if ok else nil
	}

	// Pixels unlike the page (the editor's background, read at the bottom right):
	// a frame of one color compares equal to anything else of one color, and a
	// theme left zero draws every glyph black on black (it did, at first).
	@(private = "file")
	dr_ink :: proc(px: []u8) -> (n: int) {
		if len(px) < 4 {return 0}
		bg := len(px) - 4 - DR_W * 4 * 80 // above the footer
		for i := 0; i < len(px); i += 4 {
			d := 0
			for c in 0 ..< 3 {d = max(d, abs(int(px[i + c]) - int(px[bg + c])))}
			if d > 30 {n += 1}
		}
		return
	}

	@(private = "file")
	dr_diff :: proc(a, b: []u8) -> (differ, beyond2, maxd: int) {
		if len(a) != len(b) || len(a) == 0 {return -1, -1, 255}
		for i := 0; i < len(a); i += 4 {
			d := 0
			for c in 0 ..< 3 {d = max(d, abs(int(a[i + c]) - int(b[i + c])))}
			if d > 0 {differ += 1}
			if d > 2 {beyond2 += 1}
			maxd = max(maxd, d)
		}
		return
	}

	// One offscreen scene: draw, lose, recover, draw.
	@(private = "file")
	dr_offscreen_case :: proc(bad: ^int, scene: Dr_Scene, dir: string, to_software: bool) {
		label := fmt.tprintf("%v%s", scene, " onto WARP" if to_software else "")
		fmt.printfln("-- recovery, offscreen, %s --", label)
		defer plat.gfx_force_software(false)
		h: Headless_Gpu
		if !headless_gpu_init(&h, DR_W, DR_H, "devicelosttest") {
			gx_chk(bad, false, fmt.tprintf("%s: a device", label))
			return
		}
		defer headless_gpu_destroy(&h)
		app: App
		menu_init(&app.menu)
		app.settings = settings_default()
		rc := Render_Ctx{&h.gfx, &h.text, &h.quads, &app, &h.window, 0, 0, 0, true}
		active_render_ctx = &rc
		defer active_render_ctx = nil
		BASE_PX = f32(clamp(app.settings.font_size, FONT_SIZE_MIN, FONT_SIZE_MAX))
		metrics_recompute(&rc)
		d := dr_scene(&app, scene, dir)
		menu_bar_apply(&app, DR_W)
		defer app_destroy(&app)
		defer md_images_forget(d)

		a := dr_offscreen_frame(&h, &rc)
		ink := dr_ink(a)
		gx_chk(bad, ink > 5_000, fmt.tprintf("%s: the frame before the loss has something drawn in it (%d pixels unlike the page)", label, ink))
		img0 := md_images_bytes()
		if scene == .Image {gx_chk(bad, img0 > 0, fmt.tprintf("%s: the picture is a texture before the loss (%d bytes)", label, img0))}
		held := plat.gfx_test_hold_device(&h.gfx)
		defer plat.gfx_test_drop_held(held)
		gen0 := plat.text_atlas_gen(&h.text)

		plat.gfx_force_lost(&h.gfx)
		render_frame(&rc, false) // a frame on the dead device: inert, as before
		losses: Gfx_Losses
		act := gfx_loss_decide(&losses, time.tick_now(), false)
		if to_software {act = .Recover_Software}
		ok := device_recover(&app, &h.gfx, &h.text, &h.quads, act)
		gx_chk(bad, ok && !plat.gfx_is_lost(&h.gfx), fmt.tprintf("%s: device_recover worked and the device is not lost (ok %v)", label, ok))
		if !ok {return}
		plat.text_test_poison_atlas(&h.gfx, &h.text) // a stale glyph UV cannot draw right by luck
		gx_chk(bad, h.gfx.device != nil && rawptr(h.gfx.device) != held, fmt.tprintf("%s: device pointer changed (a new device, the old one still alive)", label))
		gx_chk(bad, plat.text_atlas_gen(&h.text) > gen0, fmt.tprintf("%s: a new glyph atlas (generation %d -> %d)", label, gen0, plat.text_atlas_gen(&h.text)))
		if scene == .Image {gx_chk(bad, md_images_bytes() == 0, fmt.tprintf("%s: the old device's picture texture is gone (%d bytes left)", label, md_images_bytes()))}
		gx_chk(bad, h.gfx.software == to_software, fmt.tprintf("%s: software=%v after recovery", label, h.gfx.software))
		if to_software {
			gx_chk(bad, h.gfx.how == .Warp_Forced, fmt.tprintf("%s: the rung is Warp_Forced (%v)", label, h.gfx.how))
			gx_chk(bad, strings.contains(gfx_about_text(&app), "(software, no graphics acceleration)"), fmt.tprintf("%s: About says software now: %q", label, gfx_about_text(&app)))
			gx_chk(bad, app.settings.gfx_note_shown && app_notice_active(&app) && app.notice == GFX_SOFTWARE_NOTE, fmt.tprintf("%s: the move to software showed the one-time note", label))
			notice_next(&app) // closed, so the frame compares with the one before
		}

		b := dr_offscreen_frame(&h, &rc)
		if scene == .Image {gx_chk(bad, md_images_bytes() == img0, fmt.tprintf("%s: the picture is a texture again (%d bytes)", label, md_images_bytes()))}
		differ, beyond, maxd := dr_diff(a, b)
		if to_software {
			gx_chk(bad, differ >= 0 && beyond == 0 && maxd <= 2, fmt.tprintf("%s: recovered frame equals the frame before loss within gfxwarptest's tolerance (%d pixels differ, %d beyond 2, max %d)", label, differ, beyond, maxd))
		} else {
			gx_chk(bad, differ == 0, fmt.tprintf("%s: recovered frame equals the frame before loss (%d of %d pixels differ, max %d)", label, differ, DR_W * DR_H, maxd))
		}
		if scene == .Question {
			q := question_head(&app)
			gx_chk(bad, q != nil && q.kind == .Close_Tab && len(app.question.queue) == 1, "Question: the Close question is still showing, the only one")
			gx_chk(bad, d.modified && d.pt.length > 0, "Question: the tab is still dirty, its text all there")
		}
	}

	// The loop guard, as a pure procedure on a clock of its own.
	@(private = "file")
	dr_decide_rows :: proc(bad: ^int) {
		fmt.println("-- the loop guard (gfx_loss_decide) --")
		t0 := time.tick_now()
		at :: proc(t0: time.Tick, s: f64) -> time.Tick {return time.tick_add(t0, time.Duration(s * f64(time.Second)))}
		{
			l: Gfx_Losses
			got: [6]Gfx_Loss_Action
			for i in 0 ..< 6 {got[i] = gfx_loss_decide(&l, at(t0, f64(i)), i >= 3)}
			want := [6]Gfx_Loss_Action{.Recover, .Recover, .Recover_Software, .Recover, .Recover, .Give_Up}
			gx_chk(bad, got == want, fmt.tprintf("six losses a second apart: %v (want %v)", got, want))
		}
		{
			l: Gfx_Losses
			ok := true
			for i in 0 ..< 10 {ok = ok && gfx_loss_decide(&l, at(t0, f64(i) * 31), false) == .Recover}
			gx_chk(bad, ok, "ten losses 31 s apart: each one recovers on the same ladder")
		}
		{
			l: Gfx_Losses
			a := gfx_loss_decide(&l, at(t0, 0), false)
			b := gfx_loss_decide(&l, at(t0, 29), false)
			c := gfx_loss_decide(&l, at(t0, 31), false) // the first has left the window
			e := gfx_loss_decide(&l, at(t0, 32), false)
			gx_chk(bad, a == .Recover && b == .Recover && c == .Recover && e == .Recover_Software, fmt.tprintf("the window slides: 0, 29, 31 s recover, 32 s is the third in 30 s (%v %v %v %v)", a, b, c, e))
		}
		{
			l: Gfx_Losses
			a := gfx_loss_decide(&l, at(t0, 0), true)
			b := gfx_loss_decide(&l, at(t0, 1), true)
			c := gfx_loss_decide(&l, at(t0, 2), true)
			gx_chk(bad, a == .Recover && b == .Recover && c == .Give_Up, fmt.tprintf("NEWTPAD_GFX=software: the third in 30 s gives up (%v %v %v)", a, b, c))
		}
		{
			h: Headless_Gpu
			if headless_gpu_init(&h, 64, 64, "devicelosttest") {
				defer headless_gpu_destroy(&h)
				app: App
				plat.gfx_force_lost(&h.gfx)
				ok := device_recover(&app, &h.gfx, &h.text, &h.quads, .Give_Up)
				gx_chk(bad, !ok && plat.gfx_is_lost(&h.gfx), "Give_Up: device_recover says no and the device stays lost (the frame loop saves and closes)")
			}
		}
	}

	// The real swap chain on a hidden window: Present itself reports the loss.
	@(private = "file")
	dr_window_rows :: proc(bad: ^int, dir: string) {
		fmt.println("-- recovery, hidden window, Present reports DEVICE_REMOVED --")
		defer plat.gfx_force_software(false)
		window := plat.window_create("Newtpad devicelost recover", DR_W, DR_H)
		window.dpi = 96
		gfx, step, _ := plat.gfx_init_ex(window)
		if step != .None {
			gx_chk(bad, false, "a windowed device")
			return
		}
		defer plat.gfx_destroy(&gfx)
		text, _ := plat.text_init(&gfx)
		qp, _ := plat.quads_init(&gfx)
		app: App
		menu_init(&app.menu)
		app.settings = settings_default()
		rc := Render_Ctx{&gfx, &text, &qp, &app, window, 0, 0, 0, true}
		active_render_ctx = &rc
		defer active_render_ctx = nil
		BASE_PX = f32(clamp(app.settings.font_size, FONT_SIZE_MIN, FONT_SIZE_MAX))
		metrics_recompute(&rc)
		dr_scene(&app, .Question, dir)
		menu_bar_apply(&app, DR_W)
		defer app_destroy(&app)

		shot :: proc(gfx: ^plat.Gfx, rc: ^Render_Ctx) -> []u8 {
			dr_settle(gfx, rc)
			plat.gfx_capture_arm(gfx)
			render_frame(rc, false)
			px, _, _, ok := plat.gfx_capture_take(gfx) // the heap: see dr_offscreen_frame
			return px if ok else nil
		}
		a := shot(&gfx, &rc)
		gx_chk(bad, a != nil && dr_ink(a) > 20_000, fmt.tprintf("a capture before the loss, with something drawn in it (%d pixels unlike the page)", dr_ink(a)))
		losses: Gfx_Losses
		for k in 0 ..< 3 {
			held := plat.gfx_test_hold_device(&gfx)
			plat.g_test_present_lost = 1
			render_frame(&rc, false)
			lost := plat.gfx_is_lost(&gfx)
			act := gfx_loss_decide(&losses, time.tick_now(), plat.gfx_software_requested())
			ok := lost && device_recover(&app, &gfx, &text, &qp, act)
			new_dev := rawptr(gfx.device) != held && gfx.device != nil
			plat.gfx_test_drop_held(held)
			want := Gfx_Loss_Action.Recover_Software if k == 2 else .Recover
			gx_chk(bad, lost && act == want && ok && new_dev, fmt.tprintf("loss %d of 3 in 30 s: Present said lost (%v), %v (want %v), recovered (%v) on a new device (%v)", k + 1, lost, act, want, ok, new_dev))
			if !ok {return}
			plat.text_test_poison_atlas(&gfx, &text)
			gx_chk(bad, gfx.hwnd == window.hwnd && plat.gfx_swapchain_factory_is_device_factory(&gfx), fmt.tprintf("loss %d: the new swap chain is on the same window, from the new device's own factory", k + 1))
			gx_chk(bad, gfx.software == (k == 2), fmt.tprintf("loss %d: software=%v", k + 1, gfx.software))
			if k == 2 {
				gx_chk(bad, app.settings.gfx_note_shown && app_notice_active(&app) && app.notice == GFX_SOFTWARE_NOTE, "loss 3: the move to software showed the one-time note")
				notice_next(&app) // closed, so the frame compares with the one before
			}
			b := shot(&gfx, &rc)
			differ, beyond, maxd := dr_diff(a, b)
			if k < 2 {
				gx_chk(bad, differ == 0, fmt.tprintf("loss %d: the next frame equals the frame before the loss (%d pixels differ, max %d)", k + 1, differ, maxd))
			} else {
				gx_chk(bad, differ >= 0 && beyond == 0, fmt.tprintf("loss 3: on WARP, the next frame equals it within gfxwarptest's tolerance (%d differ, %d beyond 2, max %d)", differ, beyond, maxd))
			}
		}
		q := question_head(&app)
		gx_chk(bad, q != nil && q.kind == .Close_Tab, "the Close question is still showing after three recoveries")

		// In software now. Back to the card when the list of cards changed and was quiet for
		// 10 s, once.
		losses.hard = true // as the frames before the loss have it
		t0 := time.tick_now()
		after :: proc(t0: time.Tick, s: f64) -> time.Tick {return time.tick_add(t0, time.Duration(s * f64(time.Second)))}
		for s in 0 ..< 30 {gfx_hardware_again(&gfx, &losses, after(t0, f64(s)))}
		gx_chk(bad, !plat.gfx_is_lost(&gfx) && gfx.software, "the cards are the same for 30 s: still in software")
		plat.g_test_adapters_changed = true
		gfx_hardware_again(&gfx, &losses, after(t0, 40))
		gfx_hardware_again(&gfx, &losses, after(t0, 45))
		plat.g_test_adapters_changed = true // the update goes on
		gfx_hardware_again(&gfx, &losses, after(t0, 46))
		gfx_hardware_again(&gfx, &losses, after(t0, 55))
		gx_chk(bad, !plat.gfx_is_lost(&gfx), "the list changed, and again 6 s later: it waits")
		gfx_hardware_again(&gfx, &losses, after(t0, 57))
		lost := plat.gfx_is_lost(&gfx)
		act := gfx_loss_decide(&losses, after(t0, 57), plat.gfx_software_requested())
		ok := lost && device_recover(&app, &gfx, &text, &qp, act)
		gx_chk(bad, ok && act == .Recover && !gfx.software && gfx.how == .Hardware, fmt.tprintf("10 s later: drawing with the card again (%v, %v, software %v)", lost, act, gfx.software))
		b := shot(&gfx, &rc)
		differ, _, _ := dr_diff(a, b)
		gx_chk(bad, differ == 0, fmt.tprintf("the next frame equals the first one (%d pixels differ)", differ))
		for _ in 0 ..< 3 {
			plat.gfx_force_lost(&gfx)
			device_recover(&app, &gfx, &text, &qp, gfx_loss_decide(&losses, after(t0, 60), plat.gfx_software_requested()))
		}
		plat.g_test_adapters_changed = true
		for s in 61 ..< 100 {gfx_hardware_again(&gfx, &losses, after(t0, f64(s)))}
		gx_chk(bad, gfx.software && !plat.gfx_is_lost(&gfx), "three losses again: software, and it stays there")
	}

	// A loss that ResizeBuffers reports, before any Present: a window that grows
	// past the swap chain's buffer (a larger monitor) during a driver update. The
	// loss is seen at the resize, the frame after it draws nothing, and the
	// frame loop's recovery makes the window draw again.
	@(private = "file")
	dr_resize_rows :: proc(bad: ^int, dir: string) {
		fmt.println("-- recovery, hidden window, ResizeBuffers reports DEVICE_REMOVED --")
		window := plat.window_create("Newtpad devicelost resize", DR_W, DR_H)
		window.dpi = 96
		gfx, step, _ := plat.gfx_init_ex(window)
		if step != .None {
			gx_chk(bad, false, "a windowed device")
			return
		}
		defer plat.gfx_destroy(&gfx)
		text, _ := plat.text_init(&gfx)
		qp, _ := plat.quads_init(&gfx)
		app: App
		menu_init(&app.menu)
		app.settings = settings_default()
		rc := Render_Ctx{&gfx, &text, &qp, &app, window, 0, 0, 0, true}
		active_render_ctx = &rc
		defer active_render_ctx = nil
		BASE_PX = f32(clamp(app.settings.font_size, FONT_SIZE_MIN, FONT_SIZE_MAX))
		metrics_recompute(&rc)
		dr_scene(&app, .Text, dir)
		menu_bar_apply(&app, DR_W)
		defer app_destroy(&app)
		render_frame(&rc, false)

		plat.g_test_resize_lost = 1
		plat.gfx_resize(&gfx, gfx.buf_w + 16, DR_H) // past the buffer: ResizeBuffers runs
		left := plat.g_test_resize_lost
		plat.g_test_resize_lost = 0
		gx_chk(bad, left == 0 && plat.gfx_is_lost(&gfx), fmt.tprintf("the resize called ResizeBuffers (%v) and saw the loss there (lost %v)", left == 0, plat.gfx_is_lost(&gfx)))
		plat.gfx_resize(&gfx, DR_W, DR_H)
		ok := device_recover(&app, &gfx, &text, &qp, .Recover)
		gx_chk(bad, ok && !plat.gfx_is_lost(&gfx) && gfx.swapchain != nil && gfx.rtv != nil, fmt.tprintf("...and the recovery gave the window a new swap chain (ok %v)", ok))
		dr_settle(&gfx, &rc)
		plat.gfx_capture_arm(&gfx)
		render_frame(&rc, false)
		px, _, _, cok := plat.gfx_capture_take(&gfx)
		gx_chk(bad, cok && dr_ink(px) > 20_000, fmt.tprintf("...and the frame after it draws (%d pixels unlike the page)", dr_ink(px) if cok else -1))
	}

	// A recovery that FAILS leaves no context at all; the frame loop then shows
	// the save-and-close box, whose modal loop still delivers WM_SIZE. A resize
	// repaint and a frame must draw nothing, and must not crash (they did: a Map
	// through a nil context, exit 0xC0000005).
	@(private = "file")
	dr_failed_rows :: proc(bad: ^int, dir: string) {
		fmt.println("-- a recovery that cannot make a device: a resize and a frame after it draw nothing --")
		h: Headless_Gpu
		if !headless_gpu_init(&h, DR_W, DR_H, "devicelosttest") {
			gx_chk(bad, false, "a device")
			return
		}
		defer headless_gpu_destroy(&h)
		app: App
		menu_init(&app.menu)
		app.settings = settings_default()
		rc := Render_Ctx{&h.gfx, &h.text, &h.quads, &app, &h.window, 0, 0, 0, true}
		active_render_ctx = &rc
		defer active_render_ctx = nil
		BASE_PX = f32(clamp(app.settings.font_size, FONT_SIZE_MIN, FONT_SIZE_MAX))
		metrics_recompute(&rc)
		dr_scene(&app, .Text, dir)
		menu_bar_apply(&app, DR_W)
		defer app_destroy(&app)
		render_frame(&rc, false)

		plat.gfx_force_lost(&h.gfx)
		plat.gfx_test_set_fail({.Hardware, .Warp}) // no rung gives a device
		ok := device_recover(&app, &h.gfx, &h.text, &h.quads, .Recover)
		plat.gfx_test_set_fail({})
		gx_chk(bad, !ok && plat.gfx_is_lost(&h.gfx) && h.gfx.ctx == nil, fmt.tprintf("the recovery failed and left no context (ok %v, lost %v)", ok, plat.gfx_is_lost(&h.gfx)))
		glyphs := make([dynamic]plat.Text_Instance, context.temp_allocator)
		plat.draw_capture(&glyphs)
		h.window.width, h.window.height = DR_W + 40, DR_H + 30 // the window restored, larger
		on_resize(&rc)
		render_frame(&rc, false)
		plat.draw_capture(nil)
		gx_chk(bad, len(glyphs) == 0, fmt.tprintf("a resize repaint and a frame after it ran, drew nothing (%d glyphs) and did not crash", len(glyphs)))
	}

	device_recover_rows :: proc(bad: ^int) {
		dir := os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator)
		plat.image_set_main_thread()
		g_theme = theme_dark()
		// The ladder from the top whatever the run was started with: the cases
		// choose their own rung (a sweep with NEWTPAD_GFX=software runs this too).
		plat.gfx_force_software(false)
		dr_decide_rows(bad)
		for scene in Dr_Scene {dr_offscreen_case(bad, scene, dir, false)}
		dr_offscreen_case(bad, .Text, dir, true)
		dr_offscreen_case(bad, .Image, dir, true)
		dr_window_rows(bad, dir)
		dr_resize_rows(bad, dir)
		dr_failed_rows(bad, dir)

		// The frame loop's half, from its source: the loss goes to device_recover
		// first, and the save-and-close after it saves when the window OWNS the
		// store -- a torn-off window does, and `primary &&` skipped its save. The
		// driven half (tools/drive/gfxlosttest.py) runs the real loop, but on a
		// primary: a driven instance cannot be a torn-off window.
		fmt.println("-- the frame loop (main.odin) --")
		src := gx_strip_comments(#load("main.odin", string))
		gx_chk(bad, strings.count(src, "device_recover(&app, &gfx, &text, &quad_pipe, action)") == 1, "main hands a lost device to device_recover, once")
		gx_chk(bad, strings.contains(src, "saved := owns_store && session_save(") && !strings.contains(src, "saved := primary &&"), "main's save-and-close saves when the window owns the store, not only when primary")
	}

	// --- gfxframeperf -----------------------------------------------------------
	//
	// `gfxframeperf` (G5): a WINDOWED frame's cost on each rung, a measurement
	// (exits 0 whatever it reads; diff its lines). The offscreen numbers in the
	// spec (bigfileperf) miss what only the window has: the flip-model swap chain,
	// and its buffer, which is sized to the largest window the desktop allows and
	// cleared whole every frame. A hidden window, the real chain, render_frame.
	//
	//   frame_cpu_p50   render_frame's own time (submission; GPU not waited)
	//   frame_amort     wall time over N frames, the GPU waited for once at the
	//                   end, per frame. Present's frame-latency limit holds the
	//                   CPU to the GPU's pace, so this is what a frame costs, GPU
	//                   included. NOT waited every 3rd frame, as the spec's probe
	//                   did: WARP signals completion on a ~15.6 ms timer, so that
	//                   read 15.6/3 = 5.2 ms for any frame, and so did the spec.
	//   clear_amort     the same for a frame that only clears and presents
	//
	// Every number per scene: wheel-scrolling a 200,000-line log, and a Markdown
	// file in Split and in Read.

	@(private = "file")
	Gx_Perf_Scene :: enum {
		Log_Wheel,
		Md_Split,
		Md_Read,
	}

	@(private = "file")
	gx_perf_doc :: proc(app: ^App, scene: Gx_Perf_Scene) -> ^Document {
		sb := strings.builder_make()
		defer strings.builder_destroy(&sb)
		name := "perf.log"
		switch scene {
		case .Log_Wheel:
			for i in 0 ..< 200_000 {
				fmt.sbprintf(&sb, "2026-12-19T10:%02d:%02d.%03dZ INFO  worker-%d request id=%08x path=/api/v1/items/%d status=200 took=%dms\n", (i / 60) % 60, i % 60, i % 1000, i % 16, u32(i) * 2654435761, i, i % 97)
			}
		case .Md_Split, .Md_Read:
			name = "perf.md"
			for i in 0 ..< 2_000 {
				fmt.sbprintf(&sb, "## Section %d\n\nA paragraph with *emphasis*, **bold** and `code`, long enough to wrap at the window's width in the preview, number %d.\n\n- one\n- two\n\n> a quote %d\n\n", i, i, i)
			}
		}
		src := strings.to_string(sb)
		buf := make([]u8, len(src))
		copy(buf, src)
		d := new(Document)
		d^ = doc_from_content(buf, name, .UTF8)
		app_activate(app, app_add(app, d))
		for !doc_index_done(d) {time.sleep(time.Millisecond)}
		switch scene {
		case .Log_Wheel:
		case .Md_Split:
			d.wrap = true
			d.md_mode = .Split
		case .Md_Read:
			d.wrap = true
			d.md_mode = .Preview
		}
		return d
	}

	gfx_frame_perf :: proc() -> int {
		fmt.println("gfxframeperf:")
		g_theme = theme_dark()
		W, H :: 1280, 720
		N :: 150
		for software in ([]bool{false, true}) {
			plat.gfx_force_software(software)
			window := plat.window_create("Newtpad gfxframeperf", W, H)
			window.dpi = 96
			gfx, step, hr := plat.gfx_init_ex(window)
			if step != .None {
				fmt.printfln("  FAIL %s: no windowed device (step %v, 0x%X)", "warp" if software else "hardware", step, u32(hr))
				return 1
			}
			text, _ := plat.text_init(&gfx)
			qp, _ := plat.quads_init(&gfx)
			buf: [256]u8
			fmt.printfln("-- %s --", plat.gfx_describe(&gfx, buf[:]))
			fmt.printfln("  swap chain buffer %d x %d (window %d x %d)", gfx.buf_w, gfx.buf_h, W, H)

			// A frame that only clears and presents: the product's clear, then the
			// whole buffer (before G5), for the comparison. On hardware the product's
			// clear IS the whole buffer (gfx_adopt_device), so the two rows match.
			for full in ([]bool{false, true}) {
				plat.gfx_test_full_clear(&gfx, full)
				plat.gfx_wait_idle(&gfx)
				t := time.tick_now()
				for _ in 0 ..< N {
					plat.gfx_begin_frame(&gfx, 0.1, 0.1, 0.1)
					plat.gfx_end_frame(&gfx, 0)
				}
				plat.gfx_wait_idle(&gfx)
				fmt.printfln("  clear_amort %.3f ms (%s)", time.duration_milliseconds(time.tick_since(t)) / N, "whole buffer, as before" if full else ("window only" if gfx.ctx1 != nil else "the product's: whole buffer"))
				plat.gfx_test_full_clear(&gfx, false)
			}

			for scene in Gx_Perf_Scene do for full in ([]bool{false, true}) {
				plat.gfx_test_full_clear(&gfx, full)
				defer plat.gfx_test_full_clear(&gfx, false)
				app: App
				menu_init(&app.menu)
				app.settings = settings_default()
				rc := Render_Ctx{&gfx, &text, &qp, &app, window, 0, 0, 0, true}
				active_render_ctx = &rc
				BASE_PX = f32(clamp(app.settings.font_size, FONT_SIZE_MIN, FONT_SIZE_MAX))
				metrics_recompute(&rc)
				d := gx_perf_doc(&app, scene)
				menu_bar_apply(&app, W)
				srows := doc_scroll_rows(d, H, rc.line_h, rc.px)
				for _ in 0 ..< 4 {
					free_all(context.temp_allocator)
					render_frame(&rc, false)
				}
				plat.gfx_wait_idle(&gfx)
				cpu := make([]f64, N, context.temp_allocator)
				t0 := time.tick_now()
				for i in 0 ..< N {
					t := time.tick_now()
					// The wheel: 3-row notches, 25 down then 25 up, over and over.
					doc_scroll(d, &text, 3 if (i / 25) % 2 == 0 else -3, srows)
					if d.md_mode != .Off {md_preview_follow(&gfx, &text, d, rc.px, W, H, app.settings.split_frac)}
					render_frame(&rc, false)
					cpu[i] = time.duration_milliseconds(time.tick_since(t))
				}
				plat.gfx_wait_idle(&gfx)
				amort := time.duration_milliseconds(time.tick_since(t0)) / N
				// p50 by a sort of a copy: N is small.
				for a in 1 ..< N {
					for b := a; b > 0 && cpu[b] < cpu[b - 1]; b -= 1 {cpu[b], cpu[b - 1] = cpu[b - 1], cpu[b]}
				}
				fmt.printfln("  %-9v %-13s frame_cpu_p50 %.3f ms  frame_cpu_p95 %.3f ms  frame_amort %.3f ms", scene, "whole-clear" if full else ("window-clear" if gfx.ctx1 != nil else "product"), cpu[N / 2], cpu[N * 95 / 100], amort)
				active_render_ctx = nil
				app_destroy(&app)
				free_all(context.temp_allocator)
			}
			plat.gfx_destroy(&gfx) // the hidden window stays until the process ends
			plat.gfx_force_software(false)
		}
		return 0
	}

	// --- gfxfailtest -------------------------------------------------------------
	//
	// `gfxfailtest`: start-up with no usable graphics says why and exits 4.
	//   1. In process: each step fails in turn (both device rungs, the swap
	//      chain, the text and the quad pipelines). The failure names the step,
	//      keeps the HRESULTs, startup_graphics_fail shows a box whose text names
	//      the step and promises the files were not touched, logs a `gfx:` error
	//      line, and asks for exit code 4.
	//   2. A child: a driven, hidden launch with NEWTPAD_TEST_GFX=none over a
	//      session store that holds a session.txt and a backup. Exit 4 within
	//      5 s, one box with the text, the store byte for byte as it was.
	//   3. A source guard on main.odin: one call to startup_graphics and no
	//      pipeline init of its own (the old `eprintln; return` shape).

	@(private = "file")
	MAIN_SRC := #load("main.odin", string)

	// The text with `//` comments removed (outside string literals).
	@(private = "file")
	gx_strip_comments :: proc(src: string) -> string {
		sb := strings.builder_make(context.temp_allocator)
		in_str, in_raw := false, false
		i := 0
		for i < len(src) {
			c := src[i]
			if in_str {
				if c == '\\' && i + 1 < len(src) {strings.write_byte(&sb, c); strings.write_byte(&sb, src[i + 1]); i += 2; continue}
				if c == '"' || c == '\n' {in_str = false}
			} else if in_raw {
				if c == '`' {in_raw = false}
			} else if c == '"' {
				in_str = true
			} else if c == '`' {
				in_raw = true
			} else if c == '/' && i + 1 < len(src) && src[i + 1] == '/' {
				for i < len(src) && src[i] != '\n' {i += 1}
				continue
			}
			strings.write_byte(&sb, c)
			i += 1
		}
		return strings.to_string(sb)
	}

	// Does the retained log hold a line containing `needle`?
	@(private = "file")
	gx_log_has :: proc(needle: string) -> bool {
		Find :: struct {
			needle: string,
			found:  bool,
		}
		f := Find{needle = needle}
		base.log_each(proc(user: rawptr, e: ^base.Log_Entry) {
			f := (^Find)(user)
			if strings.contains(string(e.text[:e.len]), f.needle) {f.found = true}
		}, &f)
		return f.found
	}

	gfx_fail_test :: proc() -> int {
		bad := 0
		fmt.println("gfxfailtest:")
		dir := os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator)
		msgfile := fmt.tprintf("%s\\gfxfail-msg-%d.txt", dir, os.get_pid())
		os.set_env("NEWTPAD_TEST_MSGFILE", msgfile)
		defer os.unset_env("NEWTPAD_TEST_MSGFILE")
		plat.message_error_set_silent(true)
		defer plat.message_error_set_silent(false)

		fmt.println("-- each step fails in turn --")
		window := plat.window_create("Newtpad gfxfailtest", 320, 240)
		Case :: struct {
			name:  string,
			plat_: bit_set[plat.Gfx_Test_Fail],
			prog:  bit_set[Gfx_Fail_Step],
			want:  Gfx_Fail_Step,
		}
		cases := []Case {
			{"device", {.Hardware, .Warp}, {}, .Device},
			{"swap chain", {.Swap_Chain}, {}, .Swap_Chain},
			{"text", {}, {.Text}, .Text},
			{"shapes", {}, {.Quads}, .Quads},
		}
		for c in cases {
			plat.gfx_test_set_fail(c.plat_)
			g_startup_test_fail = c.prog
			plat.gfx_force_software(false)
			os.remove(msgfile)
			gfx, _, _, fail := startup_graphics(window)
			plat.gfx_test_set_fail({})
			g_startup_test_fail = {}
			gx_chk(&bad, fail.step == c.want, fmt.tprintf("%s: fail.step is %v (%v)", c.name, c.want, fail.step))
			if c.want == .Device {
				gx_chk(&bad, fail.tried_hardware && fail.tried_warp && fail.hr_hardware < 0 && fail.hr_warp < 0, fmt.tprintf("device: both rungs tried, both HRESULTs kept (0x%X, 0x%X)", u32(fail.hr_hardware), u32(fail.hr_warp)))
			} else {
				// A later step that fails on hardware is tried again on WARP once.
				gx_chk(&bad, fail.retried_warp && gfx.how == .Warp_Forced, fmt.tprintf("%s: failed on hardware, tried again on the software device (retried %v, how %v)", c.name, fail.retried_warp, gfx.how))
			}
			if c.want == .Swap_Chain {gx_chk(&bad, fail.hr < 0, fmt.tprintf("swap chain: its HRESULT is kept (0x%X)", u32(fail.hr)))}
			code := startup_graphics_fail(fail)
			raw, rerr := os.read_entire_file(msgfile, context.temp_allocator)
			msg := string(raw) if rerr == nil else ""
			gx_chk(&bad, strings.contains(msg, fmt.tprintf("(step: %s", c.name)), fmt.tprintf("message names step %q", c.name))
			gx_chk(&bad, strings.contains(msg, ", error 0x887A0004)") == (c.want == .Device || c.want == .Swap_Chain), "the error code is there exactly where the step has one")
			gx_chk(&bad, strings.contains(msg, "Your files and your saved Newtpad tabs were not touched."), "message says the files were not touched")
			gx_chk(&bad, strings.contains(msg, "%APPDATA%\\Newtpad\\logs\\newtpad.log"), "message gives the log's path, as %APPDATA%")
			appdata := os.get_env("APPDATA", context.temp_allocator)
			gx_chk(&bad, len(appdata) > 3 && !strings.contains(strings.to_lower(msg, context.temp_allocator), strings.to_lower(appdata, context.temp_allocator)), "...never the expanded folder (it names the account)")
			gx_chk(&bad, gx_log_has(fmt.tprintf("gfx: cannot start; step %s,", c.name)), fmt.tprintf("the log has the `gfx: cannot start; step %s` line", c.name))
			gx_chk(&bad, code == 4, fmt.tprintf("exit code 4 (%d)", code))
			plat.gfx_destroy(&gfx)
			fmt.printfln("  text: %q", msg)
		}
		plat.gfx_force_software(false)

		// The retry after a step fails on hardware only (B7): the first attempt's
		// text and shapes objects are released, then the device, flushed, so that
		// nothing holds it (its count reads 0 when the test's own reference goes);
		// the DirectWrite faces are kept, not loaded a second time.
		fmt.println("-- a step fails on hardware only: the retry releases the first attempt --")
		for c in ([]struct {
				name: string,
				step: Gfx_Fail_Step,
			}{{"text", .Text}, {"shapes", .Quads}}) {
			g_startup_test_fail_first = {c.step}
			plat.gfx_force_software(false)
			gfx, text, quads, fail := startup_graphics(window)
			g_startup_test_fail_first = {}
			r := g_startup_test_retry
			g_startup_test_retry = {}
			gx_chk(&bad, fail.step == .None && fail.retried_warp && gfx.how == .Warp_Forced, fmt.tprintf("%s: failed on hardware, started on the software device (step %v, how %v)", c.name, fail.step, gfx.how))
			gx_chk(&bad, r.text_n == 9 && (r.quads_n > 0) == (c.step == .Quads), fmt.tprintf("%s: the retry released the first attempt's text objects (%d of 9) and its shapes objects (%d)", c.name, r.text_n, r.quads_n))
			n := plat.gfx_test_drop_held(r.held)
			gx_chk(&bad, r.held != nil && n == 0, fmt.tprintf("%s: ...and nothing holds the first device after it (count %d)", c.name, n))
			gx_chk(&bad, r.face_gen > 0 && plat.text_face_gen(&text) == r.face_gen, fmt.tprintf("%s: the retry kept the faces, not loaded again (face generation %d, then %d)", c.name, r.face_gen, plat.text_face_gen(&text)))
			plat.text_device_release(&text)
			plat.quads_release(&quads)
			plat.gfx_release_for_new(&gfx)
		}
		plat.gfx_force_software(false)

		fmt.println("-- a real start with no device: a driven, hidden child --")
		{
			cdir := fmt.tprintf("%s\\gfxfail-child-%d", dir, os.get_pid())
			os.remove_all(cdir)
			os.make_directory(cdir)
			os.make_directory(fmt.tprintf("%s\\backups", cdir))
			SESS :: "newtpad-session 9 a hand-made store: nothing may change it\n"
			BACK :: "unsaved text of a tab\n"
			sess_p, back_p := fmt.tprintf("%s\\session.txt", cdir), fmt.tprintf("%s\\backups\\backup-0", cdir)
			_ = os.write_entire_file(sess_p, transmute([]u8)string(SESS))
			_ = os.write_entire_file(back_p, transmute([]u8)string(BACK))
			cmsg := fmt.tprintf("%s\\msg.txt", cdir)
			os.set_env("NEWTPAD_TEST_GFX", "none")
			os.set_env("NEWTPAD_SESSION_DIR", cdir)
			os.set_env("NEWTPAD_TEST_MSGFILE", cmsg)
			// The child tries both rungs whatever this run was started with: the
			// log line below names both (a sweep with NEWTPAD_GFX=software).
			soft_env, had_soft := os.lookup_env("NEWTPAD_GFX", context.temp_allocator)
			os.unset_env("NEWTPAD_GFX")
			ns := fmt.tprintf("gfxfail%d", os.get_pid())
			t0 := time.tick_now()
			code, ok := plat.process_run_wait(plat.exe_path(), []string{"drive", "--pipe", ns, "--hidden", "--parent-pid", fmt.tprintf("%d", os.get_pid())}, 5_000)
			ms := time.duration_milliseconds(time.tick_since(t0))
			if had_soft {os.set_env("NEWTPAD_GFX", soft_env)}
			os.unset_env("NEWTPAD_TEST_GFX")
			os.set_env("NEWTPAD_SESSION_DIR", dir)
			os.set_env("NEWTPAD_TEST_MSGFILE", msgfile)
			gx_chk(&bad, ok && code == 4, fmt.tprintf("the child exited with code 4 within 5 s (ok %v, code 0x%X, %.0f ms)", ok, code, ms))
			raw, rerr := os.read_entire_file(cmsg, context.temp_allocator)
			gx_chk(&bad, rerr == nil && strings.contains(string(raw), "not touched") && strings.contains(string(raw), "(step: device,"), fmt.tprintf("it showed the box: %q", string(raw)))
			s2, _ := os.read_entire_file(sess_p, context.temp_allocator)
			b2, _ := os.read_entire_file(back_p, context.temp_allocator)
			gx_chk(&bad, string(s2) == SESS && string(b2) == BACK, "session.txt and the backup are byte for byte as they were")
			lg, _ := os.read_entire_file(fmt.tprintf("%s\\logs\\newtpad.log", cdir), context.temp_allocator)
			gx_chk(&bad, strings.contains(string(lg), "gfx: no device; tried hardware=0x887A0004") && strings.contains(string(lg), "gfx: cannot start; step device"), "its log says which rungs failed and why it stopped")
			os.remove_all(cdir)
		}

		fmt.println("-- main.odin: one way to make the graphics --")
		{
			src := gx_strip_comments(MAIN_SRC)
			gx_chk(&bad, strings.count(src, "startup_graphics(") == 1, fmt.tprintf("main calls startup_graphics( exactly once (%d)", strings.count(src, "startup_graphics(")))
			for call in ([]string{"plat.gfx_init(", "plat.gfx_init_ex(", "plat.text_init(", "plat.quads_init(", "failed to initialize"}) {
				gx_chk(&bad, !strings.contains(src, call), fmt.tprintf("main has no %s of its own", call))
			}
			// G3: About's line and the one-time note are wired after the first show.
			show := strings.index(src, "plat.window_show(window)")
			about := strings.index(src, "gfx_about_set(&app, &gfx)")
			note := strings.index(src, "gfx_software_note(&app, &gfx)")
			gx_chk(&bad, show >= 0 && about > show && note > show, fmt.tprintf("main sets About's Graphics line and offers the note after the first show (%d, %d, %d)", show, about, note))
		}
		return bad
	}
}
