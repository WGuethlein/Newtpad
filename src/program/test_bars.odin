// Layer: program -- `bartest` (Hearth batch 9c; UI spec §8, §9.4): the overlay
// scrollbars and the Split divider, DRAWN against CLICKABLE, in real frames.
//
// For each window size and scale, and for a text tab, a tab with a long line
// (the horizontal bar), Split and Read:
//
//   1. the thumb's PIXELS in the presented frame are the thumb rect of
//      ui.scrollbar_layout (8 wide, 3 from the pane's edge), and nothing else in
//      the lane is drawn (no track fill);
//   2. every drawn thumb pixel is that bar's to bar_at (the press, the pointer
//      shape and the hover colour all ask bar_at), and so is the whole lane, to
//      its last pixel; one pixel outside the lane is not;
//   3. the divider's line pixels are ui.split_layout's line, inside its hit
//      band; bar_at gives the divider every pixel of the band (the editor's bar
//      next to it gives them up) and none outside;
//   4. hovered or dragged: the thumb changes colour and the line is 2 px
//      Border_Strong, from the same rects.
//
// The dispatch arm is in test_modes.odin (modeguardtest reads them there).
package main

import "core:fmt"
import "core:strings"
import "core:time"
import plat "src:platform"
import ui "src:ui"

when NEWTPAD_TESTS {

	@(private = "file")
	bt_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	Bt_Frame :: struct {
		px:   []u8,
		w, h: int,
	}

	@(private = "file")
	bt_frame :: proc(rc: ^Render_Ctx, h: ^Headless_Gpu) -> Bt_Frame {
		render_frame(rc, false)
		render_frame(rc, false)
		buf, _ := plat.gfx_readback_bgra(&h.gfx, context.temp_allocator)
		return {buf, int(h.gfx.width), int(h.gfx.height)}
	}

	@(private = "file")
	bt_is :: proc(f: Bt_Frame, x, y: int, c: [4]f32) -> bool {
		if x < 0 || y < 0 || x >= f.w || y >= f.h {return false}
		i := (y * f.w + x) * 4
		near :: proc(a: u8, b: f32) -> bool {return abs(int(a) - int(b * 255 + 0.5)) <= 4}
		return near(f.px[i + 2], c.r) && near(f.px[i + 1], c.g) && near(f.px[i], c.b)
	}

	// The bounding box of what is DRAWN inside `r`: every pixel that is not the
	// canvas (a rounded thumb's edge pixels are anti-aliased, so "is the thumb's
	// colour" would lose them). `n` counts the pixels that are exactly `c`: the
	// thing drawn there must be that colour, not merely something.
	@(private = "file")
	bt_box :: proc(f: Bt_Frame, r: ui.Rect, c: [4]f32) -> (b: ui.Rect, n: int) {
		x0, y0, x1, y1 := 1 << 30, 1 << 30, -1, -1
		bg := doc_canvas_clear()
		for y in int(r.y) ..< int(r.y + r.h + 0.999) {
			for x in int(r.x) ..< int(r.x + r.w + 0.999) {
				if x < 0 || y < 0 || x >= f.w || y >= f.h {continue}
				i := (y * f.w + x) * 4
				// More than a third of the way from the canvas to `c`: a covered pixel.
				d, full := 0, 0
				px3 := [3]u8{f.px[i + 2], f.px[i + 1], f.px[i]}
				for k in 0 ..< 3 {
					d += abs(int(px3[k]) - int(bg[k] * 255 + 0.5))
					full += abs(int(c[k] * 255 + 0.5) - int(bg[k] * 255 + 0.5))
				}
				if bt_is(f, x, y, c) {n += 1}
				if d * 3 <= full {continue}
				x0, y0, x1, y1 = min(x0, x), min(y0, y), max(x1, x), max(y1, y)
			}
		}
		if n == 0 {return}
		return {f32(x0), f32(y0), f32(x1 - x0 + 1), f32(y1 - y0 + 1)}, n
	}

	// A drawn box is the layout's rect: exact across the bar, and within a pixel
	// along it (the thumb's position along the axis is not snapped).
	@(private = "file")
	bt_same :: proc(got, want: ui.Rect, horizontal: bool) -> bool {
		if horizontal {
			return got.y == want.y && got.h == want.h && abs(got.x - want.x) <= 1 && abs(got.x + got.w - want.x - want.w) <= 1
		}
		return got.x == want.x && got.w == want.w && abs(got.y - want.y) <= 1 && abs(got.y + got.h - want.y - want.h) <= 1
	}

	// One bar: drawn == layout, drawn is clickable, the lane is the target.
	@(private = "file")
	bt_bar :: proc(bad: ^int, f: Bt_Frame, app: ^App, d: ^Document, t: ^plat.Text, char_w: f32, name: string, S: ui.Scrollbar, id: Bar_Id) {
		W, H := f32(f.w), f32(f.h)
		at :: proc(app: ^App, d: ^Document, t: ^plat.Text, W, H, char_w, x, y: f32) -> Bar_Id {
			return bar_at(d, t, W, H, app.settings.split_frac, char_w, x, y)
		}
		// The lane on screen (a narrow window can leave part of it off the edge).
		// Looked for 3 px past the lane on each side: a thumb drawn outside its own
		// target is the fault this test is for.
		lane := S.lane
		look := ui.Rect{lane.x - 3, lane.y, lane.w + 6, lane.h}
		if S.horizontal {look = {lane.x, lane.y - 3, lane.w, lane.h + 6}}
		box, n := bt_box(f, look, g_theme[.Scrollbar_Thumb])
		inside := box.x >= lane.x && box.x + box.w <= lane.x + lane.w && box.y >= lane.y && box.y + box.h <= lane.y + lane.h
		bt_chk(bad, inside, fmt.tprintf("%s: the thumb drawn %v is inside its lane %v", name, box, lane))
		bt_chk(bad, S.shown && n > 0 && bt_same(box, S.thumb, S.horizontal), fmt.tprintf("%s: the thumb drawn %v is the layout's thumb %v (%d px)", name, box, S.thumb, n))
		// No track fill: outside the thumb's run the lane is the canvas.
		{
			probe_ok := true
			across := int(S.thumb.y + S.thumb.h * 0.5) if S.horizontal else int(S.thumb.x + S.thumb.w * 0.5)
			lo, hi := int(S.track_lo), int(S.track_lo + S.track_len)
			for p in lo ..< hi {
				if f32(p) >= S.thumb_lo - 1 && f32(p) < S.thumb_lo + S.thumb_len + 1 {continue}
				x, y := across, p
				if S.horizontal {x, y = p, across}
				if !bt_is(f, x, y, doc_canvas_clear()) {probe_ok = false}
			}
			if S.thumb_len < S.track_len - 2 {bt_chk(bad, probe_ok, fmt.tprintf("%s: there is no track fill beside the thumb", name))}
		}
		// Every corner of what is drawn, and its centre, is this bar's.
		own := 0
		pts := [5][2]f32{{box.x, box.y}, {box.x + box.w - 1, box.y}, {box.x, box.y + box.h - 1}, {box.x + box.w - 1, box.y + box.h - 1}, {box.x + box.w * 0.5, box.y + box.h * 0.5}}
		for p in pts {
			if at(app, d, t, W, H, char_w, p.x, p.y) == id {own += 1}
		}
		bt_chk(bad, own == 5, fmt.tprintf("%s: every drawn thumb pixel is clickable as %v (%d of 5 probes)", name, id, own))
		// The lane, to its last pixel, and not one pixel more.
		mx, my := lane.x + lane.w * 0.5, lane.y + lane.h * 0.5
		in_ok := at(app, d, t, W, H, char_w, lane.x, my) == id && at(app, d, t, W, H, char_w, lane.x + lane.w - 1, my) == id && at(app, d, t, W, H, char_w, mx, lane.y) == id && at(app, d, t, W, H, char_w, mx, lane.y + lane.h - 1) == id
		out_ok := at(app, d, t, W, H, char_w, lane.x - 1, my) != id && at(app, d, t, W, H, char_w, lane.x + lane.w, my) != id && at(app, d, t, W, H, char_w, mx, lane.y - 1) != id && at(app, d, t, W, H, char_w, mx, lane.y + lane.h) != id
		bt_chk(bad, in_ok && out_ok, fmt.tprintf("%s: the lane %v is the target to its last pixel, and no pixel more (in %v, out %v)", name, lane, in_ok, out_ok))
		// A press level with the thumb, anywhere across the lane, grabs it.
		p := S.thumb_lo + S.thumb_len * 0.5
		gx, gy := lane.x, p
		if S.horizontal {gx, gy = p, lane.y}
		bt_chk(bad, ui.scrollbar_hit(S, gx, gy) == .Thumb && ui.scrollbar_grab(S, p, -1) == p - S.thumb_lo, fmt.tprintf("%s: a press level with the thumb at the lane's edge grabs it", name))
		// The thumb is 8 logical px thick and 3 from the pane's edge (spec §2.3).
		m := scrollbar_metrics()
		thick := S.thumb.h if S.horizontal else S.thumb.w
		bt_chk(bad, thick == f32(int(m.thumb + 0.5)) && S.radius == thick * 0.5, fmt.tprintf("%s: the thumb is %.0f px thick with radius %.1f (metric %.2f)", name, thick, S.radius, m.thumb))
	}

	@(private = "file")
	Bt_Case :: enum {
		Text,
		Long_Line,
		Split,
		Read,
	}

	@(private = "file")
	bt_doc :: proc(app: ^App, c: Bt_Case) -> ^Document {
		sb := strings.builder_make(context.temp_allocator)
		name := "a.txt"
		switch c {
		case .Text:
			for i in 0 ..< 400 {fmt.sbprintf(&sb, "l%d\n", i)}
		case .Long_Line:
			for _ in 0 ..< 60 {strings.write_string(&sb, "0123456789 ")}
			strings.write_string(&sb, "\nb\n")
		case .Split, .Read:
			name = "a.md"
			for i in 0 ..< 300 {fmt.sbprintf(&sb, "p%d\n\n", i)}
		}
		src := strings.to_string(sb)
		buf := make([]u8, len(src))
		copy(buf, src)
		d := new(Document)
		d^ = doc_from_content(buf, name, .UTF8)
		d.wrap = c == .Split || c == .Read
		app_activate(app, app_add(app, d))
		for !doc_index_done(d) {time.sleep(time.Millisecond)}
		if c == .Split {d.md_mode = .Split}
		if c == .Read {d.md_mode = .Preview}
		return d
	}

	bar_test :: proc() -> int {
		bad := 0
		fmt.println("bartest:")
		g_theme = theme_dark()
		sizes := [][2]i32{{360, 400}, {640, 480}, {641, 480}, {1280, 720}}
		for size in sizes {
			for dpi in ([]u32{96, 120, 144}) {
				for c in Bt_Case {
					bad += bt_run(size.x, size.y, dpi, c)
				}
			}
		}
		for dpi in ([]u32{96, 120, 144}) {
			for c in ([]Bt_Case{.Text, .Split, .Read}) {
				for at_end in ([]bool{false, true}) {
					bad += bt_box_run(1280, 720, dpi, c, at_end)
				}
			}
			bad += bt_fits_run(1280, 720, dpi)
		}
		g_bar_drag = .None
		return bad
	}

	// H15 (owner, 2026-12-13: "the vertical goes into the header bar"): every
	// thumb pixel in the REAL FRAME lies inside its pane's content box, kept the
	// spec's 3 px inset (§8) clear of the box's ends -- the title row's border
	// above and the footer below. Read from the presented pixels, not from the
	// layout, at scroll 0 and at the end, so a thumb glued to the header (or a
	// draw that leaves the layout's rect) fails here.
	@(private = "file")
	bt_box_run :: proc(width, height: i32, dpi: u32, c: Bt_Case, at_end: bool) -> (bad: int) {
		free_all(context.temp_allocator)
		tag := fmt.tprintf("%dx%d @%d %v %s", width, height, dpi, c, "end" if at_end else "top")
		saved_scale := UI_SCALE
		defer UI_SCALE = saved_scale
		h: Headless_Gpu
		if !headless_gpu_init(&h, width, height, "bartest") {return 1}
		defer headless_gpu_destroy(&h)
		h.window.dpi = dpi
		app: App
		menu_init(&app.menu)
		app.settings = settings_default()
		defer app_destroy(&app)
		rc := Render_Ctx{&h.gfx, &h.text, &h.quads, &app, &h.window, 0, 0, 0, true}
		active_render_ctx = &rc
		defer active_render_ctx = nil
		BASE_PX = f32(clamp(app.settings.font_size, FONT_SIZE_MIN, FONT_SIZE_MAX))
		metrics_recompute(&rc)
		W, H := f32(width), f32(height)
		t := &h.text
		d := bt_doc(&app, c)
		menu_bar_apply(&app, W)
		g_bar_drag = .None
		doc_update_top_inset(d)
		if at_end {
			rows := doc_scroll_rows(d, H, rc.line_h, rc.px)
			d.top = doc_max_top(d, t, rows)
			d.md_sync_top = d.top
			if c != .Text {
				if mc, ok := md_scroll_ctx(&h.gfx, t, md_pdoc(d), rc.px, W, H, app.settings.split_frac); ok {
					md_pdoc(d).md_top = md_max_anchor(&mc)
				}
			}
		}
		f := bt_frame(&rc, &h)
		// The pane: from the chrome's bottom edge (the title row's border) to the
		// footer's top, in Text, Split and Read alike (md_split's area).
		_, bot := doc_content_box(d, H)
		top := CHROME_TOP
		inset := scrollbar_metrics().inset
		check :: proc(bad: ^int, f: Bt_Frame, tag, name: string, S: ui.Scrollbar, top, bot, inset: f32) {
			if !S.shown {
				bt_chk(bad, false, fmt.tprintf("%s %s: the bar is drawn (a long document)", tag, name))
				return
			}
			// The column the thumb is drawn in, the whole window high: every pixel that
			// is the thumb's (more than a third of the way from the canvas to its colour).
			col := ui.Rect{S.thumb.x, 0, S.thumb.w, f32(f.h)}
			box, n := bt_box(f, col, g_theme[.Scrollbar_Thumb])
			lo, hi := top + inset, bot - inset
			ok := n > 0 && box.y >= lo && box.y + box.h <= hi
			bt_chk(bad, ok, fmt.tprintf("%s %s: thumb pixels y %.0f..%.0f inside the pane %.0f..%.0f kept %.0f px clear of its ends (%.0f..%.0f)", tag, name, box.y, box.y + box.h, top, bot, inset, lo, hi))
		}
		if c != .Read {check(&bad, f, tag, "editor bar", g_vbar_editor.S, top, bot, inset)}
		if c != .Text {check(&bad, f, tag, "preview bar", g_vbar_preview.S, top, bot, inset)}
		return
	}

	// D12 (owner, 2026-12-13): a document that fits its pane draws NO bar and has
	// no bar target -- a press where the bar would be goes to the content. Then
	// the same document grows past the pane (and a narrower window wraps it past
	// the pane): the bar comes back on the next frame.
	@(private = "file")
	bt_fits_run :: proc(width, height: i32, dpi: u32) -> (bad: int) {
		for c in ([]Bt_Case{.Text, .Split, .Read}) {
			free_all(context.temp_allocator)
			tag := fmt.tprintf("%dx%d @%d %v fits", width, height, dpi, c)
			saved_scale := UI_SCALE
			h: Headless_Gpu
			if !headless_gpu_init(&h, width, height, "bartest") {return bad + 1}
			h.window.dpi = dpi
			app: App
			menu_init(&app.menu)
			app.settings = settings_default()
			rc := Render_Ctx{&h.gfx, &h.text, &h.quads, &app, &h.window, 0, 0, 0, true}
			active_render_ctx = &rc
			BASE_PX = f32(clamp(app.settings.font_size, FONT_SIZE_MIN, FONT_SIZE_MAX))
			metrics_recompute(&rc)
			W, H := f32(width), f32(height)
			t := &h.text
			short := "a.md" if c != .Text else "a.txt"
			src := "# short\n\nfits\n"
			buf := make([]u8, len(src))
			copy(buf, src)
			d := new(Document)
			d^ = doc_from_content(buf, short, .UTF8)
			d.wrap = c != .Text
			app_activate(&app, app_add(&app, d))
			for !doc_index_done(d) {time.sleep(time.Millisecond)}
			if c == .Split {d.md_mode = .Split}
			if c == .Read {d.md_mode = .Preview}
			menu_bar_apply(&app, W)
			g_bar_drag = .None
			f := bt_frame(&rc, &h)
			er := doc_editor_right(d, W, app.settings.split_frac)
			top, bot := doc_content_box(d, H)
			mid := (top + bot) * 0.5
			// Nothing drawn in either lane's column, nothing latched, nothing to press.
			lanes := [2]f32{er, W}
			for edge, i in lanes {
				if c == .Read && i == 0 {continue}
				if c == .Text && i == 1 {continue}
				_, n := bt_box(f, {edge - SCROLLBAR_W, top, SCROLLBAR_W, bot - top}, g_theme[.Scrollbar_Thumb])
				bt_chk(&bad, n == 0, fmt.tprintf("%s: no thumb drawn at the %s edge (%d px)", tag, "editor" if i == 0 else "window", n))
				// 9 px in: inside the editor's lane in Text and in Split (where its
				// last 4 px are the divider's band), and inside the preview's.
				id := bar_at(d, t, W, H, app.settings.split_frac, rc.char_w, edge - sx(9), mid)
				bt_chk(&bad, id != .V_Editor && id != .V_Preview, fmt.tprintf("%s: a press where the %s bar would be is not a bar press (%v)", tag, "editor" if i == 0 else "preview", id))
			}
			bt_chk(&bad, !g_vbar_editor.shown && !g_vbar_preview.shown, fmt.tprintf("%s: no bar is latched for the press", tag))
			// It grows: the bar is back at once.
			more := strings.builder_make(context.temp_allocator)
			for i in 0 ..< 200 {fmt.sbprintf(&more, "line %d\n\n", i)}
			d.cursor = d.pt.length
			d.anchor = d.cursor
			doc_insert_text(d, transmute([]u8)strings.to_string(more))
			for !doc_index_done(d) {time.sleep(time.Millisecond)}
			d.top, d.md_sync_top = 0, 0
			_ = bt_frame(&rc, &h)
			want_e, want_p := c != .Read, c != .Text
			bt_chk(&bad, g_vbar_editor.shown == want_e && g_vbar_preview.shown == want_p, fmt.tprintf("%s: once it is longer than the pane the bar is back (editor %v, preview %v)", tag, g_vbar_editor.shown, g_vbar_preview.shown))
			if c == .Text {
				// Wrap: long lines fit as one row each; wrapped they are many rows, and the
				// bar comes on the very frame wrap does (and goes when it is turned off).
				long := strings.builder_make(context.temp_allocator)
				// Twelve lines of 500 characters: twelve rows unwrapped, ~50+ wrapped.
				for _ in 0 ..< 12 {
					for _ in 0 ..< 100 {strings.write_string(&long, "word ")}
					strings.write_string(&long, "\n")
				}
				lbuf := make([]u8, strings.builder_len(long))
				copy(lbuf, strings.to_string(long))
				d = new(Document)
				d^ = doc_from_content(lbuf, "long.txt", .UTF8)
				app_activate(&app, app_add(&app, d))
				for !doc_index_done(d) {time.sleep(time.Millisecond)}
				d.wrap = false
				_ = bt_frame(&rc, &h)
				off := g_vbar_editor.shown
				d.wrap = true
				_ = bt_frame(&rc, &h)
				on := g_vbar_editor.shown
				d.wrap = false
				_ = bt_frame(&rc, &h)
				bt_chk(&bad, !off && on && !g_vbar_editor.shown, fmt.tprintf("%s: twelve long lines -- no bar unwrapped, a bar the frame wrap turns on, none again when it is off (%v %v %v)", tag, off, on, g_vbar_editor.shown))
			}
			active_render_ctx = nil
			app_destroy(&app)
			headless_gpu_destroy(&h)
			UI_SCALE = saved_scale
		}
		return
	}

	@(private = "file")
	bt_run :: proc(width, height: i32, dpi: u32, c: Bt_Case) -> (bad: int) {
		free_all(context.temp_allocator)
		tag := fmt.tprintf("%dx%d @%d %v", width, height, dpi, c)
		saved_scale := UI_SCALE
		defer UI_SCALE = saved_scale
		h: Headless_Gpu
		if !headless_gpu_init(&h, width, height, "bartest") {return 1}
		defer headless_gpu_destroy(&h)
		h.window.dpi = dpi
		app: App
		menu_init(&app.menu)
		app.settings = settings_default()
		defer app_destroy(&app)
		rc := Render_Ctx{&h.gfx, &h.text, &h.quads, &app, &h.window, 0, 0, 0, true}
		active_render_ctx = &rc
		defer active_render_ctx = nil
		BASE_PX = f32(clamp(app.settings.font_size, FONT_SIZE_MIN, FONT_SIZE_MAX))
		metrics_recompute(&rc)
		W, H := f32(width), f32(height)
		t := &h.text
		d := bt_doc(&app, c)
		menu_bar_apply(&app, W)
		g_bar_drag = .None
		// The widest line on screen is the frame loop's to measure (frame_doc_resync).
		doc_update_max_hscroll(d, t, 12)
		f := bt_frame(&rc, &h)
		er := doc_editor_right(d, W, app.settings.split_frac)

		// --- the vertical bars ---------------------------------------------------
		if c == .Long_Line {
			// Two lines: the document fits, so there is no vertical bar (D12).
			bt_chk(&bad, !g_vbar_editor.shown, fmt.tprintf("%s: two lines fit -- no editor bar (D12)", tag))
		} else if c != .Read {
			bt_chk(&bad, g_vbar_editor.shown, fmt.tprintf("%s: the editor's bar is drawn", tag))
			bt_bar(&bad, f, &app, d, t, rc.char_w, fmt.tprintf("%s editor bar", tag), g_vbar_editor.S, .V_Editor)
			// 8 wide, its right side 3 logical px from the pane's edge.
			m := scrollbar_metrics()
			gap := er - (g_vbar_editor.thumb.x + g_vbar_editor.thumb.w)
			want_gap := m.inset
			// In Split the divider's band comes first: the thumb stops where it starts.
			if c == .Split {want_gap = max(m.inset, er - (g_vbar_editor.lane.x + g_vbar_editor.lane.w))}
			bt_chk(&bad, abs(gap - want_gap) < 1, fmt.tprintf("%s: the thumb ends %.1f px from the pane's edge (want %.2f)", tag, gap, want_gap))
		} else {
			bt_chk(&bad, !g_vbar_editor.shown && bar_at(d, t, W, H, app.settings.split_frac, rc.char_w, W - 2, H * 0.5) == .V_Preview, fmt.tprintf("%s: Read has no editor bar; the window edge is the preview's", tag))
		}
		if c == .Split || c == .Read {
			bt_chk(&bad, g_vbar_preview.shown, fmt.tprintf("%s: the preview's bar is drawn", tag))
			bt_bar(&bad, f, &app, d, t, rc.char_w, fmt.tprintf("%s preview bar", tag), g_vbar_preview.S, .V_Preview)
		} else {
			bt_chk(&bad, !g_vbar_preview.shown, fmt.tprintf("%s: no preview bar outside Split and Read (a bar not drawn leaves no latch)", tag))
		}

		// --- the horizontal bar --------------------------------------------------
		hb := hscrollbar_geo(d, er, H, hscroll_model(d, t, er, rc.char_w))
		if c == .Long_Line {
			bt_chk(&bad, hb.shown, fmt.tprintf("%s: a long line shows the horizontal bar", tag))
			if hb.shown {bt_bar(&bad, f, &app, d, t, rc.char_w, fmt.tprintf("%s horizontal bar", tag), hb.S, .H)}
		} else {
			bt_chk(&bad, !hb.shown, fmt.tprintf("%s: no horizontal bar", tag))
		}

		// --- the divider -----------------------------------------------------------
		S := md_split(d, W, H, app.settings.split_frac)
		if c == .Split {
			mid := S.hit.y + S.hit.h * 0.5
			probe := ui.Rect{S.hit.x - 6, mid, S.hit.w + 12, 1}
			line, n := bt_box(f, probe, g_theme[.Border_Subtle])
			bt_chk(&bad, n > 0 && line.x == S.line.x && line.w == S.line.w, fmt.tprintf("%s: the line drawn (x %.0f, %.0f wide) is the layout's line (x %.0f, %.0f wide)", tag, line.x, line.w, S.line.x, S.line.w))
			// ...over its whole height: its first and last rows too (the preview's
			// clip strip used to paint over the top of it).
			ends_ok := true
			for y in ([]f32{S.line.y, S.line.y + 3, S.line.y + S.line.h - 1}) {
				// (The band only: at the top the editor's thumb is right beside it.)
				e, en := bt_box(f, {S.hit.x, y, S.hit.w, 1}, g_theme[.Border_Subtle])
				if en == 0 || e.x != S.line.x || e.w != S.line.w {
					ends_ok = false
					fmt.printfln("    at y %.0f (line %.0f..%.0f): drawn x %.0f w %.0f, %d px", y, S.line.y, S.line.y + S.line.h, e.x, e.w, en)
				}
			}
			bt_chk(&bad, ends_ok, fmt.tprintf("%s: the line is drawn from the top of the content box to its bottom", tag))
			bt_chk(&bad, S.line.x >= S.hit.x && S.line.x + S.line.w <= S.hit.x + S.hit.w && S.x == er, fmt.tprintf("%s: the line is inside its hit band, on the pane boundary (%.0f, editor right %.0f)", tag, S.x, er))
			own, strays := 0, 0
			for x := S.hit.x - 20; x < S.hit.x + S.hit.w + 20; x += 1 {
				is := bar_at(d, t, W, H, app.settings.split_frac, rc.char_w, x, mid) == .Divider
				inside := x >= S.hit.x && x < S.hit.x + S.hit.w
				if is && inside {own += 1}
				if is != inside {strays += 1}
			}
			bt_chk(&bad, own == int(S.hit.w) && strays == 0, fmt.tprintf("%s: the divider has every pixel of its %.0f px band and none outside (%d owned, %d wrong)", tag, S.hit.w, own, strays))
			bt_chk(&bad, bar_at(d, t, W, H, app.settings.split_frac, rc.char_w, S.x, S.hit.y - 1) != .Divider && bar_at(d, t, W, H, app.settings.split_frac, rc.char_w, S.x, S.hit.y + S.hit.h) != .Divider, fmt.tprintf("%s: ...and nothing above or below the content box", tag))
			dq := md_divider_rect(d, W, H, app.settings.split_frac)
			bt_chk(&bad, dq.pos.x == S.hit.x && dq.size.x == S.hit.w && dq.pos.y == S.hit.y && dq.size.y == S.hit.h, fmt.tprintf("%s: md_divider_rect is the layout's band", tag))
			lo, hi := editor_scrollbar_hit_x(d, er)
			bt_chk(&bad, hi == S.hit.x && g_vbar_editor.lane.x == lo && g_vbar_editor.lane.x + g_vbar_editor.lane.w == hi, fmt.tprintf("%s: the editor bar's lane stops where the band starts (%.0f, %.0f)", tag, hi, S.hit.x))
			if width >= 640 {
				m := split_metrics()
				bt_chk(&bad, S.left.w >= m.min_pane - 1 && S.right.w >= m.min_pane - 1 || W < m.min_pane * 2, fmt.tprintf("%s: neither pane is narrower than the minimum (%.0f | %.0f, min %.0f)", tag, S.left.w, S.right.w, m.min_pane))
			}

			// Dragged: 2 px Border_Strong, from the layout's hot line.
			g_bar_drag = .Divider
			fh := bt_frame(&rc, &h)
			SH := md_split(d, W, H, app.settings.split_frac, true)
			hot, hn := bt_box(fh, probe, g_theme[.Border_Strong])
			bt_chk(&bad, hn > 0 && hot.x == SH.line.x && hot.w == SH.line.w && SH.line.w == 2 * S.line.w && SH.x == S.x, fmt.tprintf("%s: dragged, the line is %.0f px Border_Strong at x %.0f (layout: %.0f at %.0f)", tag, hot.w, hot.x, SH.line.w, SH.line.x))
			g_bar_drag = .None
		} else {
			bt_chk(&bad, !S.shown && md_divider_rect(d, W, H, app.settings.split_frac).size.x == 0, fmt.tprintf("%s: no divider outside Split", tag))
		}

		// --- dragged thumb: Text_Secondary on the same rect ----------------------------
		if c == .Text {
			g_bar_drag = .V_Editor
			fd := bt_frame(&rc, &h)
			box, n := bt_box(fd, g_vbar_editor.lane, g_theme[.Text_Secondary])
			bt_chk(&bad, n > 0 && bt_same(box, g_vbar_editor.thumb, false), fmt.tprintf("%s: dragged, the thumb is Text_Secondary on the same rect (%v)", tag, box))
			g_bar_drag = .None
		}
		return
	}
}
