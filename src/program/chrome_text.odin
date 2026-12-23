// Layer: program -- the chrome's proportional text: sizes, measuring, drawing,
// fitting and the width cache.
//
// Until v0.118.0 the chrome was a monospace face on the cell grid and every width
// was `len * cw`. It is Segoe UI Variable Text now (plat.text_load_ui_faces), so a
// width is a MEASUREMENT of the string, and this file is the one place the chrome
// asks for one:
//
//   chrome_text_w   the width of a string at a size, through the width cache
//   chrome_measure  the same, as the ui.Measure_Proc every ui.Metrics carries
//   chrome_text     draw a string, origin rounded to a whole pixel
//   chrome_text_fit an ellipsized string that fits a width (middle or end)
//   chrome_baseline the spec's vertical centering for a row
//
// The rule every producer follows: a chrome width is measured here, in the
// widget's one *_layout procedure, and the draw draws the string the layout
// measured at the x the layout chose. Nothing multiplies a length by an advance.
package main

import "core:hash"
import "core:strings"
import "core:unicode/utf8"
import base "src:base"
import plat "src:platform"
import rd "src:renderer"
import "src:ui"

// --- sizes (the UI design chrome scale) ------------------------------------
//
// UI_PX and UI_SMALL_PX keep their names (they are read in ~150 places) and take
// the spec's body and caption sizes. The other four roles are new with D.
UI_QUERY_PX_96 :: f32(15) // the palette's query
UI_ROW_PX_96 :: f32(14) // a Settings row label
UI_TITLE_PX_96 :: f32(16) // the sheet nav title, a dialog title (600)
UI_HEAD_PX_96 :: f32(18) // a Settings section title (600)
UI_QUERY_PX := UI_QUERY_PX_96
UI_ROW_PX := UI_ROW_PX_96
UI_TITLE_PX := UI_TITLE_PX_96
UI_HEAD_PX := UI_HEAD_PX_96

// The pixel size and face of a type role, at the current DPI.
chrome_size :: proc(size: ui.Text_Size) -> (px: f32, set: plat.Font_Set) {
	switch size {
	case .Body:
		return UI_PX, .UI
	case .Caption:
		return UI_SMALL_PX, .UI
	case .Query:
		return UI_QUERY_PX, .UI
	case .Row:
		return UI_ROW_PX, .UI
	case .Title:
		return UI_TITLE_PX, .UI_Semibold
	case .Heading:
		return UI_HEAD_PX, .UI_Semibold
	case .Body_Strong:
		return UI_PX, .UI_Semibold
	}
	return UI_PX, .UI
}

// --- the width cache ---------------------------------------------------------
//
// the project rules: every repeated fetch gets a cache with an eviction scheme. A chrome
// frame measures the same few hundred strings every frame (every tab title, every
// menu row and hint, every status cell), and a measurement is a COM call per rune
// (rune_face's GetGlyphIndices) plus a map lookup per glyph. The key is the
// string's hash, its byte length, the face, the size in 1/64 px (which carries
// the DPI: a DPI change changes every px) and the face generation (a font reload
// changes every advance). TWO GENERATIONS: lookups hit `cur`, then `old` (and
// promote); when `cur` reaches CHROME_W_CAP the older generation is dropped whole
// and `cur` becomes `old`. A string still in use survives at most one rotation
// before it is promoted again, so steady state is all hits and the memory is
// bounded at 2 x CAP entries whatever the user types into the palette.
CHROME_W_CAP :: 1024

@(private = "file")
W_Key :: struct {
	h:   u64,
	n:   u32,
	set: u8,
	px:  u32,
	gen: u64,
}

Chrome_W_Cache :: struct {
	cur, old:     map[W_Key]f32,
	hits, misses: int,
	rotations:    int,
}
g_chrome_w: Chrome_W_Cache

// The cache's counters, for drawcount and the tests.
chrome_w_stats :: proc() -> (hits, misses, rotations, entries: int) {
	c := &g_chrome_w
	return c.hits, c.misses, c.rotations, len(c.cur) + len(c.old)
}
chrome_w_reset_stats :: proc() {g_chrome_w.hits, g_chrome_w.misses = 0, 0}

// The width of `s` drawn by chrome_text at `px` in `set`.
chrome_text_w :: proc(t: ^plat.Text, s: string, px: f32, set := plat.Font_Set.UI) -> f32 {
	if t == nil || s == "" {return 0}
	k := W_Key{hash.fnv64a(transmute([]u8)s), u32(len(s)), u8(set), u32(px * 64 + 0.5), plat.text_face_gen(t)}
	c := &g_chrome_w
	if c.cur == nil {
		c.cur = make(map[W_Key]f32, CHROME_W_CAP, context.allocator)
		c.old = make(map[W_Key]f32, CHROME_W_CAP, context.allocator)
	}
	if w, ok := c.cur[k]; ok {
		c.hits += 1
		return w
	}
	w, ok := c.old[k]
	if ok {
		c.hits += 1
	} else {
		c.misses += 1
		w = plat.text_measure(t, s, px, set)
	}
	if len(c.cur) >= CHROME_W_CAP {
		// Rotate: the older generation goes whole, the current becomes the older.
		clear(&c.old)
		c.cur, c.old = c.old, c.cur
		c.rotations += 1
	}
	c.cur[k] = w
	return w
}

// A type role's width (the ui.Measure_Proc shape, without the ctx).
chrome_w :: proc(t: ^plat.Text, s: string, size: ui.Text_Size) -> f32 {
	px, set := chrome_size(size)
	return chrome_text_w(t, s, px, set)
}

// THE ui.Measure_Proc. `ctx` is the ^plat.Text the metrics were built for.
chrome_measure :: proc(ctx: rawptr, s: string, size: ui.Text_Size) -> f32 {
	return chrome_w((^plat.Text)(ctx), s, size)
}

// The same shape measuring in the DOCUMENT face (.Doc) at the role's px. For
// the one chrome control whose labels are pictures Segoe UI does not carry: the
// Markdown column control's block glyphs (U+2588 etc.), which stay in Consolas
// until they become icons. Measured, not counted, all the same.
chrome_measure_doc :: proc(ctx: rawptr, s: string, size: ui.Text_Size) -> f32 {
	px, _ := chrome_size(size)
	return plat.text_measure((^plat.Text)(ctx), s, px, .Doc)
}

// A ui.Metrics measuring with this Text. Every producer builds its metrics through
// this, so none of them can carry a monospace advance by accident.
chrome_metrics :: proc(t: ^plat.Text, h, pad, gap, baseline: f32, label := ui.Text_Size.Body, chord := ui.Text_Size.Caption, snap := false) -> ui.Metrics {
	return ui.Metrics{h = h, pad = pad, gap = gap, label = label, chord = chord, measure = chrome_measure, measure_ctx = t, baseline = baseline, snap = snap}
}

// --- vertical centering ---------------------------------------------------------
//
// the UI design: baseline = row_y + round((row_h - (ascent + descent)) / 2 + ascent),
// ascent and descent from text_vmetrics at the scaled pixel size. Returned
// RELATIVE to the row's top, so it can be a ui.Metrics.baseline.
chrome_baseline_off :: proc(t: ^plat.Text, row_h, px: f32, set := plat.Font_Set.UI) -> f32 {
	if t == nil {return row_h * 0.5 + px * 0.35}
	a, d, _ := plat.text_vmetrics(t, px, set)
	v := (row_h - (a + d)) * 0.5 + a
	return f32(int(v + 0.5)) if v >= 0 else v
}

// The same, as an absolute y for a row whose top is `row_y`.
chrome_baseline :: proc(t: ^plat.Text, row_y, row_h, px: f32, set := plat.Font_Set.UI) -> f32 {
	return row_y + chrome_baseline_off(t, row_h, px, set)
}

// --- drawing ----------------------------------------------------------------

// Draw `s` with its baseline at `y`, its origin at `x` rounded to a whole pixel
// (spec: "the pen x of each run starts on a whole pixel"; glyphs inside keep
// fractional advances). Returns the x where the run ends (the origin plus its
// measured width) -- the number a caller placing the next run must use.
chrome_text :: proc(dl: ^rd.Draw_List, s: string, x, y, px: f32, color: [4]f32, set := plat.Font_Set.UI) -> f32 {
	ox := f32(int(x + 0.5)) if x >= 0 else -f32(int(-x + 0.5))
	if s == "" {return ox}
	rd.text(dl, s, ox, y, px, color, set)
	return ox + chrome_text_w(dl.txt, s, px, set)
}

// --- icons -----------------------------------------------------
//
// An icon is drawn at a whole-pixel size `px` with its box's top-left at (x, y),
// both rounded to whole pixels: the raster is made for exactly that grid, so a
// fractional origin would resample it and blur the 1.5 px strokes it was made to
// keep crisp. Rasterized once per (icon, px) by ui.icon_raster and kept in the
// glyph atlas under the reserved .Icon key; a DPI change re-keys it by px, and
// text_reset_atlas drops it with every glyph.
//
// Returns the drawn box size (px), 0 when nothing was drawn.
icon_draw :: proc(dl: ^rd.Draw_List, id: ui.Icon_Id, x, y, px: f32, color: [4]f32) -> f32 {
	ipx := int(px + 0.5)
	if ipx <= 0 || dl == nil || dl.txt == nil {return 0}
	fpx := f32(ipx)
	g, ok := plat.text_icon_cached(dl.txt, u16(id), fpx)
	if !ok {
		a := ui.icon_raster(id, ipx, context.temp_allocator)
		g = plat.text_icon_put(dl.gfx, dl.txt, u16(id), fpx, a, i32(ipx), i32(ipx), 0, 0)
		g_icon_rasters += 1
	}
	if g.w <= 0 || g.h <= 0 {return 0}
	ox := f32(int(x + 0.5)) if x >= 0 else -f32(int(-x + 0.5))
	oy := f32(int(y + 0.5)) if y >= 0 else -f32(int(-y + 0.5))
	rd.glyph(dl, plat.Text_Instance{pos = {ox, oy}, size = {f32(g.w), f32(g.h)}, color = color, uv_min = g.uv_min, uv_max = g.uv_max})
	return fpx
}

// The selected segment of a segmented control. Segment_On and the track are both
// COLOR_WINDOW in high contrast (the design's table) and both labels WindowText, so
// there the selected one gets a 1 px WindowText outline: the shape carries the
// state. Nothing is drawn otherwise.
segment_on_mark :: proc(dl: ^rd.Draw_List, r: ui.Rect, radius: f32) {
	if !g_high_contrast {return}
	rd.rect(dl, {pos = {r.x, r.y}, size = {r.w, r.h}, color = g_theme[.Border_Strong], radius = {radius, radius, radius, radius}, stroke = hairline()})
}

// Icons rasterized since start (a miss in the atlas). lineicontest reads it: a
// steady frame rasterizes nothing.
g_icon_rasters: int

// --- fitting ------------------------------------------------------------------

Fit_Mode :: enum u8 {
	End, // "a very long na…"
	Middle, // "2026-07-27-b…the project notes" -- file names keep their extension
	Start, // "…\Code\Newtpad" -- a folder keeps the end that tells two apart
}

// `s`, or an ellipsized version of it, whose measured width is at most `max_w`.
// Measured, never counted: a run of 'W's and a run of 'i's of one length differ
// by a factor of three in Segoe UI. The cut lands on rune boundaries. Returns "…"
// alone when even that is all that fits, and "" when not even that does.
chrome_text_fit :: proc(t: ^plat.Text, s: string, max_w, px: f32, set := plat.Font_Set.UI, mode := Fit_Mode.End, allocator := context.temp_allocator) -> string {
	if chrome_text_w(t, s, px, set) <= max_w {return s}
	ELL :: "…"
	ew := chrome_text_w(t, ELL, px, set)
	if ew > max_w {return ""}
	budget := max_w - ew
	// Rune advances, so the cut is a walk over numbers rather than a re-measure of
	// every prefix (each prefix measurement would be a distinct cache key).
	n := base.char_count(s)
	adv := make([]f32, n, context.temp_allocator)
	offs := make([]int, n + 1, context.temp_allocator)
	{
		i := 0
		it := base.char_iter(s)
		for r, off in base.char_next(&it) {
			offs[i] = off
			buf, bn := utf8.encode_rune(r)
			adv[i] = plat.text_measure(t, string(buf[:bn]), px, set)
			i += 1
		}
		offs[n] = len(s)
	}
	switch mode {
	case .End:
		w := f32(0)
		k := 0
		for k < n && w + adv[k] <= budget {
			w += adv[k]
			k += 1
		}
		return strings.concatenate({s[:offs[k]], ELL}, allocator)
	case .Start:
		w := f32(0)
		k := 0
		for k < n && w + adv[n - 1 - k] <= budget {
			w += adv[n - 1 - k]
			k += 1
		}
		return strings.concatenate({ELL, s[offs[n - k]:]}, allocator)
	case .Middle:
		// The larger half at the front: the front names the file, the back keeps
		// its type. Alternate head and tail while both still fit.
		head, tail := 0, 0
		w := f32(0)
		for head + tail < n {
			if head <= tail {
				if w + adv[head] > budget {break}
				w += adv[head]
				head += 1
			} else {
				if w + adv[n - 1 - tail] > budget {break}
				w += adv[n - 1 - tail]
				tail += 1
			}
		}
		return strings.concatenate({s[:offs[head]], ELL, s[offs[n - tail]:]}, allocator)
	}
	return s
}
