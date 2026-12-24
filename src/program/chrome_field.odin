// Layer: program -- a caret and a selection for the chrome's one-line text
// fields: the find query, the replace field and the palette query (Hearth
// batch 2, the UI design / the design).
//
// Until v0.118.0 these fields were append-only: typing added at the end,
// Backspace took the last rune, and the "caret" was drawn at `len(query) * cw`.
// With proportional chrome text that x is wrong for every string that is not
// all one advance, and a field you cannot click into is half a field. Each field
// now has a caret and an anchor (byte offsets where a whole character begins; anchor ==
// caret means no selection). The geometry is ui.field_layout over the string's
// glyph x-stops (plat.text_x_stops), so the drawn caret, the selection and a
// click all read one set of numbers.
//
// WRITTEN FROM OUTSIDE TOO. Several paths replace a field's bytes wholesale --
// find_open seeding the query from the selection, palette_open clearing it, the
// `>` prefix -- and teaching every one of them about the caret is how one gets
// missed. `known` is the length the field ops last left; a field whose length
// changed behind their back (field_sync) puts the caret at the end, which is
// what each of those writers means.
//
// IME: not supported, as before this batch -- there is no composition path in
// the platform layer for the chrome fields to use.
package main

import base "src:base"
import plat "src:platform"
import rd "src:renderer"
import "src:ui"

// Which chrome field a held button is drag-selecting in. A latch like the ones
// in Drag_Latches, kept beside them rather than in that struct because it is
// not a read-only surface's (ro_surface_swallows never sees a field press: the
// field consumes it first). main.odin's editor drag-select excludes it.
Field_Drag :: enum u8 {
	None,
	Find_Query,
	Find_Replace,
	Palette,
	// The Settings sheet holds the button: its font search field's drag-select
	// or its scrollbar's thumb (settings_sheet.odin). One member for both --
	// what the editor needs to know is only that the button is not its.
	Sheet,
}
g_field_drag: Field_Drag

Field_State :: struct {
	caret, anchor: int,
	known:         int, // len(buf) as the field ops last left it
	typed:         int, // the end of the text just put in, when the caret had to go after more (Typed_End)
}

// Adopt an outside write: a buffer whose length the field ops did not produce
// gets its caret at the end, and no offset stays inside a whole character.
@(optimization_mode = "favor_size")
field_sync :: #force_no_inline proc(st: ^Field_State, buf: []u8) {
	if st.known != len(buf) {
		st.caret, st.anchor, st.known, st.typed = len(buf), len(buf), len(buf), 0
	}
	st.caret = base.whole_floor(buf, st.caret)
	st.anchor = base.whole_floor(buf, st.anchor)
}

field_sel :: proc(st: Field_State) -> (lo, hi: int) {
	return min(st.caret, st.anchor), max(st.caret, st.anchor)
}

// Delete the selection, if any. True when something was deleted.
@(private = "file")
@(optimization_mode = "favor_size")
field_cut_sel :: proc(st: ^Field_State, buf: ^[dynamic]u8) -> bool {
	lo, hi := field_sel(st^)
	if hi <= lo {return false}
	remove_range(buf, lo, hi)
	st.caret = base.whole_land(buf[:], lo)
	st.anchor = st.caret
	return true
}

// Insert `s` at the caret, replacing the selection.
@(optimization_mode = "favor_size")
field_insert :: proc(st: ^Field_State, buf: ^[dynamic]u8, s: string) {
	field_sync(st, buf[:])
	at, _ := field_sel(st^)
	if hi := max(st.caret, st.anchor); hi > at {
		remove_range(buf, at, hi)
	} else if q := st.typed; q > 0 && q < at && base.char_floor(buf[:], q) == q && base.whole_land(buf[:], q) == at {
		at = q // right behind the text before it, as doc_insert_text does
	}
	inject_at(buf, at, ..transmute([]u8)s)
	st.typed = at + len(s)
	st.caret = base.whole_land(buf[:], st.typed)
	st.anchor = st.caret
	st.known = len(buf)
}

// Backspace: the selection, else what base.whole_back says. True when the
// buffer changed.
@(optimization_mode = "favor_size")
field_backspace :: proc(st: ^Field_State, buf: ^[dynamic]u8) -> bool {
	field_sync(st, buf[:])
	defer st.known, st.typed = len(buf), 0
	if field_cut_sel(st, buf) {return true}
	if st.caret <= 0 {return false}
	p := base.whole_back(buf[:], st.caret)
	remove_range(buf, p, st.caret)
	st.caret = base.whole_land(buf[:], p)
	st.anchor = st.caret
	return true
}

// Delete: the selection, else the whole character after the caret.
@(optimization_mode = "favor_size")
field_delete :: proc(st: ^Field_State, buf: ^[dynamic]u8) -> bool {
	field_sync(st, buf[:])
	defer st.known, st.typed = len(buf), 0
	if field_cut_sel(st, buf) {return true}
	if st.caret >= len(buf) {return false}
	remove_range(buf, st.caret, base.whole_next(buf[:], st.caret))
	st.caret = base.whole_land(buf[:], st.caret)
	st.anchor = st.caret
	return true
}

Field_Move :: enum u8 {
	Left,
	Right,
	Home,
	End,
}

// Move the caret; `extend` (Shift) keeps the anchor, so the selection grows.
// Without it, Left/Right on a selection collapse it to that side, as every
// Windows edit control does.
@(optimization_mode = "favor_size")
field_move :: proc(st: ^Field_State, buf: []u8, mv: Field_Move, extend: bool) {
	field_sync(st, buf)
	st.typed = 0
	lo, hi := field_sel(st^)
	switch mv {
	case .Left:
		st.caret = lo if (!extend && hi > lo) else base.whole_prev(buf, st.caret)
	case .Right:
		st.caret = hi if (!extend && hi > lo) else base.whole_next(buf, st.caret)
	case .Home:
		st.caret = 0
	case .End:
		st.caret = len(buf)
	}
	if !extend {st.anchor = st.caret}
}

field_select_all :: proc(st: ^Field_State, buf: []u8) {
	field_sync(st, buf)
	st.anchor, st.caret = 0, len(buf)
}

// --- geometry -------------------------------------------------------------

// A field's geometry: the box, the stops of the string it shows, and where its
// caret is. `buf` is drawn at `px` in the chrome face; `pad` is the inset either
// side. Stops come from the same glyph walk the draw uses (plat.text_x_stops),
// byte offsets alongside so a stop index converts back to a caret. A stop is where a whole
// character begins: a click cannot land inside one.
Chrome_Field :: struct {
	using f: ui.Field,
	offs:    []int, // offs[k] = byte offset of stop k (len(stops) == len(offs))
	caret_k: int,
	sel_k0:  int,
	sel_k1:  int,
}

@(optimization_mode = "favor_size")
chrome_field_layout :: proc(t: ^plat.Text, buf: []u8, st: Field_State, x, y, w, h, pad, px: f32) -> (cf: Chrome_Field) {
	s := string(buf)
	n := base.char_count(s)
	stops := make([]f32, n + 1, context.temp_allocator)
	offs := make([]int, n + 1, context.temp_allocator)
	plat.text_x_stops(t, s, px, .UI, stops)
	{
		k, kept := 0, 0
		walk: base.Whole_Walk
		it := base.char_iter(s)
		for r, off in base.char_next(&it) {
			if base.whole_step(&walk, r) {
				offs[kept], stops[kept] = off, stops[k]
				kept += 1
			}
			k += 1
		}
		offs[kept], stops[kept] = len(s), stops[n]
		offs, stops = offs[:kept + 1], stops[:kept + 1]
	}
	cf.offs = offs
	k_of :: proc(offs: []int, b: int) -> int {
		for o, k in offs {if o >= b {return k}}
		return len(offs) - 1
	}
	cf.caret_k = k_of(offs, st.caret)
	lo, hi := field_sel(st)
	cf.sel_k0, cf.sel_k1 = k_of(offs, lo), k_of(offs, hi)
	cf.f = ui.field_layout(x, y, w, h, pad, chrome_baseline_off(t, h, px), stops, cf.caret_k)
	return
}

// The byte offset a pointer x lands on: the nearest stop.
@(optimization_mode = "favor_size")
chrome_field_offset_at :: proc(cf: Chrome_Field, mx: f32) -> int {
	return cf.offs[ui.field_stop_at(cf.f, mx)]
}

// Draw a field's text (only the glyphs wholly inside the box -- there is no
// scissor in the chrome pass), its selection and, when `focused`, its caret.
@(optimization_mode = "favor_size")
chrome_field_draw :: proc(dl: ^rd.Draw_List, cf: Chrome_Field, s: string, px: f32, fg, sel_col, caret_col: [4]f32, focused: bool) {
	chrome_field_draw_marks(dl, cf, sel_col, caret_col, focused)
	chrome_field_draw_text(dl, cf, s, px, fg)
}

// The field's rects -- the selection and the caret -- apart from its text, so a
// surface can put them in the run of rects it is already drawing (the palette
// draws them with its panel). Each switch between a rect and a glyph is another
// draw call in the draw list; a caret drawn after the text cost the palette two.
@(optimization_mode = "favor_size")
chrome_field_draw_marks :: proc(dl: ^rd.Draw_List, cf: Chrome_Field, sel_col, caret_col: [4]f32, focused: bool) {
	if cf.sel_k1 > cf.sel_k0 {
		x0, x1 := ui.field_sel_span(cf.f, cf.sel_k0, cf.sel_k1)
		if x1 > x0 {
			rd.rect(dl, {pos = {x0, cf.y + (cf.h - sx(18)) * 0.5}, size = {x1 - x0, sx(18)}, color = sel_col})
		}
	}
	if focused {
		x, y, w, h := chrome_field_caret_x(cf), cf.y + (cf.h - sx(15)) * 0.5, max(1, sx(2)), sx(15)
		rd.rect(dl, {pos = {x, y}, size = {w, h}, color = caret_col})
		caret_drawn(x, y, w, h)
	}
}

@(optimization_mode = "favor_size")
chrome_field_draw_text :: proc(dl: ^rd.Draw_List, cf: Chrome_Field, s: string, px: f32, fg: [4]f32) {
	k0, k1 := ui.field_visible(cf.f)
	if k1 <= k0 {return}
	// The selected run is On_Selection, as in the editor. Each run starts at its own
	// stop, so the glyphs do not move.
	a, b := clamp(cf.sel_k0, k0, k1), clamp(cf.sel_k1, k0, k1)
	if b <= a {
		chrome_text(dl, s[cf.offs[k0]:cf.offs[k1]], cf.tx + cf.stops[k0], cf.ty, px, fg)
		return
	}
	if a > k0 {chrome_text(dl, s[cf.offs[k0]:cf.offs[a]], cf.tx + cf.stops[k0], cf.ty, px, fg)}
	chrome_text(dl, s[cf.offs[a]:cf.offs[b]], cf.tx + cf.stops[a], cf.ty, px, theme_on_selection(fg))
	if k1 > b {chrome_text(dl, s[cf.offs[b]:cf.offs[k1]], cf.tx + cf.stops[b], cf.ty, px, fg)}
}

// The x the caret is DRAWN at: the layout's stop, on a whole pixel. The seam
// test (chromefieldtest) compares this with the stop a click there resolves to.
chrome_field_caret_x :: proc(cf: Chrome_Field) -> f32 {
	cx := ui.field_caret_x(cf.f, cf.caret_k)
	return f32(int(cx + 0.5)) if cx >= 0 else cx
}
