// Layer: ui -- the line icons as geometry, and their rasterizer.
//
// WHY HERE AND NOT IN program/icons.odin, where the plan put them: an icon is
// pure geometry -- lines, arcs, circles in grid units -- and its raster is pure
// arithmetic over that, with no device, no theme and no font. That is exactly
// what `ui` is for, and it puts the rasterizer where `odin test src\ui` reaches
// it. program uploads the bytes into the platform atlas (plat.text_icon_put) and
// draws the glyph quad in a theme color; this file never sees either.
//
// THE TABLE IS HAND-TRANSLATED from the spec's SVG paths, not parsed. Every `a`
// in those paths is a quarter or half circle of radius 1-3.5 on whole or half
// grid units, so each became one Arc with its center and angle range written out;
// a path parser would be more code than the paths. Angles are in degrees with y
// DOWN (screen space): 0 = +x, 90 = +y (below the center), 270 = above. An arc
// runs from `a0` to `a1` increasing; a counter-clockwise SVG sweep is written as
// the same points traversed the other way.
package ui

import "core:math"

Icon_Id :: enum u8 {
	Plus,
	Close,
	Search,
	Open,
	Save,
	Undo,
	Redo,
	Cut,
	Copy,
	Paste,
	Replace,
	Lines,
	Goto_Line,
	Wrap,
	Options,
	Settings,
	Theme,
	Document,
	Check,
	Chevron, // down; the other three are rotations, below
	Menu,
	Alert,
	// The rotations of `chevron` (spec: "up, right and left are rotations").
	Chevron_Up,
	Chevron_Right,
	Chevron_Left,
	Sort_Up, // an arrow with a stem: beside a chevron it must not look like a second one
	Sort_Down,
	// The caption glyphs: a 10-unit box at a 1 px-per-scale stroke,
	// not the 16 grid at 1.5.
	Caption_Min,
	Caption_Max,
	Caption_Restore,
	Caption_Close,
}

// The spec's twenty-two (the design's table), in its order. The rotations and the
// caption glyphs are extra and not counted against it.
ICON_SPEC_COUNT :: 22

Prim_Kind :: enum u8 {
	Line, // a to b, round caps (a == b is a dot)
	Arc, // center c, radius r, angles a0..a1 (degrees, y down)
	Circle, // center c, radius r
	Rrect, // stroked rounded box: top-left a, size b, radius r
	Half, // FILLED left half of the disc at c, radius r
}

Prim :: struct {
	kind:   Prim_Kind,
	a, b:   [2]f32,
	r:      f32,
	a0, a1: f32,
}

@(private = "file")
L :: proc(x0, y0, x1, y1: f32) -> Prim {return {kind = .Line, a = {x0, y0}, b = {x1, y1}}}
@(private = "file")
A :: proc(cx, cy, r, a0, a1: f32) -> Prim {return {kind = .Arc, a = {cx, cy}, r = r, a0 = a0, a1 = a1}}
@(private = "file")
C :: proc(cx, cy, r: f32) -> Prim {return {kind = .Circle, a = {cx, cy}, r = r}}
@(private = "file")
R :: proc(x, y, w, h, r: f32) -> Prim {return {kind = .Rrect, a = {x, y}, b = {w, h}, r = r}}
@(private = "file")
D :: proc(x, y: f32) -> Prim {return {kind = .Line, a = {x, y}, b = {x, y}}}

// The grid an icon is drawn on: 16 for the set, 10 for the caption glyphs.
icon_grid :: proc(id: Icon_Id) -> f32 {
	#partial switch id {
	case .Caption_Min, .Caption_Max, .Caption_Restore, .Caption_Close:
		return 10
	}
	return 16
}

// Stroke width in PIXELS at a raster of `px`: 1.5 * s for the
// set, where s = px / 16; max(1, round(s)) for a caption glyph, s = px / 10.
icon_stroke :: proc(id: Icon_Id, px: int) -> f32 {
	s := f32(px) / icon_grid(id)
	if icon_grid(id) == 10 {return max(1, math.round(s))}
	return 1.5 * s
}

// The primitives of `id`, in grid units. A fresh array per call on the stack of
// the caller (returned by value), so nothing here is global mutable state.
icon_prims :: proc(id: Icon_Id, buf: ^[16]Prim) -> []Prim {
	n := 0
	add :: #force_no_inline proc(buf: ^[16]Prim, n: ^int, ps: ..Prim) {
		for p in ps {
			if n^ < len(buf) {buf[n^] = p; n^ += 1}
		}
	}
	switch id {
	case .Plus:
		add(buf, &n, L(8, 3.5, 8, 12.5), L(3.5, 8, 12.5, 8))
	case .Close:
		add(buf, &n, L(4.5, 4.5, 11.5, 11.5), L(11.5, 4.5, 4.5, 11.5))
	case .Search:
		add(buf, &n, C(7, 7, 4.5), L(10.5, 10.5, 14, 14))
	case .Open:
		add(buf, &n, A(3, 4.5, 1, 180, 270), L(3, 3.5, 6, 3.5), L(6, 3.5, 7.5, 5), L(7.5, 5, 13, 5), A(13, 6, 1, 270, 360), L(14, 6, 14, 12), A(13, 12, 1, 0, 90), L(13, 13, 3, 13), A(3, 12, 1, 90, 180), L(2, 12, 2, 4.5))
	case .Save:
		add(buf, &n, L(3.5, 2.5, 10.5, 2.5), L(10.5, 2.5, 12.5, 4.5), L(12.5, 4.5, 12.5, 12.5), A(11.5, 12.5, 1, 0, 90), L(11.5, 13.5, 3.5, 13.5), A(3.5, 12.5, 1, 90, 180), L(2.5, 12.5, 2.5, 3.5), A(3.5, 3.5, 1, 180, 270), L(5.5, 13.5, 5.5, 9.5), L(5.5, 9.5, 10.5, 9.5), L(10.5, 9.5, 10.5, 13.5))
	case .Undo:
		add(buf, &n, L(5.5, 3.5, 2.5, 6.5), L(2.5, 6.5, 5.5, 9.5), L(2.5, 6.5, 10, 6.5), A(10, 10, 3.5, 270, 450), L(10, 13.5, 7.5, 13.5))
	case .Redo:
		add(buf, &n, L(10.5, 3.5, 13.5, 6.5), L(13.5, 6.5, 10.5, 9.5), L(13.5, 6.5, 6, 6.5), A(6, 10, 3.5, 90, 270), L(6, 13.5, 8.5, 13.5))
	case .Cut:
		add(buf, &n, C(4.5, 11.5, 2), C(11.5, 11.5, 2), L(6, 10, 12, 2.5), L(10, 10, 4, 2.5))
	case .Copy:
		add(buf, &n, R(5.5, 5.5, 8, 8, 1.5), L(10.5, 5.5, 10.5, 4), A(9, 4, 1.5, 270, 360), L(9, 2.5, 4, 2.5), A(4, 4, 1.5, 180, 270), L(2.5, 4, 2.5, 9), A(4, 9, 1.5, 90, 180), L(4, 10.5, 5.5, 10.5))
	case .Paste:
		add(buf, &n, L(5.5, 3, 4, 3), A(4, 4, 1, 180, 270), L(3, 4, 3, 13), A(4, 13, 1, 90, 180), L(4, 14, 12, 14), A(12, 13, 1, 0, 90), L(13, 13, 13, 4), A(12, 4, 1, 270, 360), L(12, 3, 10.5, 3), R(5.5, 1.75, 5, 2.5, 1))
	case .Replace:
		add(buf, &n, L(2.5, 5.5, 11.5, 5.5), L(9, 3, 11.5, 5.5), L(11.5, 5.5, 9, 8), L(13.5, 10.5, 4.5, 10.5), L(7, 8, 4.5, 10.5), L(4.5, 10.5, 7, 13))
	case .Lines:
		add(buf, &n, L(2.5, 4, 13.5, 4), L(5.5, 8, 13.5, 8), L(5.5, 12, 13.5, 12), D(2.5, 8), D(2.5, 12))
	case .Goto_Line:
		add(buf, &n, L(2.5, 8, 10.5, 8), L(8, 5, 11, 8), L(11, 8, 8, 11), L(13.5, 3, 13.5, 13))
	case .Wrap:
		add(buf, &n, L(2.5, 4, 13.5, 4), L(2.5, 8, 11.5, 8), A(11.5, 10, 2, 270, 450), L(11.5, 12, 8.5, 12), L(10, 10.5, 8.5, 12), L(8.5, 12, 10, 13.5), L(2.5, 12, 5.5, 12))
	case .Options:
		add(buf, &n, L(2.5, 5, 8.5, 5), L(11.5, 5, 13.5, 5), L(2.5, 11, 4.5, 11), L(7.5, 11, 13.5, 11), C(10, 5, 1.5), C(6, 11, 1.5))
	case .Settings:
		add(buf, &n, C(8, 8, 2), L(8, 1.75, 8, 3.25), L(8, 12.75, 8, 14.25), L(1.75, 8, 3.25, 8), L(12.75, 8, 14.25, 8), L(3.6, 3.6, 4.65, 4.65), L(11.35, 11.35, 12.4, 12.4), L(3.6, 12.4, 4.65, 11.35), L(11.35, 4.65, 12.4, 3.6))
	case .Theme:
		add(buf, &n, C(8, 8, 5.5), Prim{kind = .Half, a = {8, 8}, r = 5.5})
	case .Document:
		add(buf, &n, L(4, 1.75, 9, 1.75), L(9, 1.75, 12, 4.75), L(12, 4.75, 12, 13.25), A(11, 13.25, 1, 0, 90), L(11, 14.25, 4, 14.25), A(4, 13.25, 1, 90, 180), L(3, 13.25, 3, 2.75), A(4, 2.75, 1, 180, 270), L(9, 1.75, 9, 4.75), L(9, 4.75, 12, 4.75))
	case .Check:
		add(buf, &n, L(3.5, 8.5, 6.5, 11.5), L(6.5, 11.5, 12.5, 4.5))
	case .Chevron:
		add(buf, &n, L(4, 6, 8, 10), L(8, 10, 12, 6))
	case .Chevron_Up:
		add(buf, &n, L(4, 10, 8, 6), L(8, 6, 12, 10))
	case .Chevron_Right:
		add(buf, &n, L(6, 4, 10, 8), L(10, 8, 6, 12))
	case .Chevron_Left:
		add(buf, &n, L(10, 4, 6, 8), L(6, 8, 10, 12))
	case .Sort_Up:
		add(buf, &n, L(8, 12.5, 8, 3.5), L(4.5, 7, 8, 3.5), L(8, 3.5, 11.5, 7))
	case .Sort_Down:
		add(buf, &n, L(8, 3.5, 8, 12.5), L(4.5, 9, 8, 12.5), L(8, 12.5, 11.5, 9))
	case .Menu:
		add(buf, &n, L(2.5, 4, 13.5, 4), L(2.5, 8, 13.5, 8), L(2.5, 12, 13.5, 12))
	case .Alert:
		add(buf, &n, C(8, 8, 6), L(8, 5, 8, 8.5), D(8, 11))
	case .Caption_Min:
		add(buf, &n, L(0, 5.5, 10, 5.5))
	case .Caption_Max:
		add(buf, &n, R(0.5, 0.5, 9, 9, 1.5))
	case .Caption_Restore:
		add(buf, &n, R(0.5, 2.5, 7, 7, 1.5), L(2.5, 0.5, 8, 0.5), A(8, 2, 1.5, 270, 360), L(9.5, 2, 9.5, 7.5))
	case .Caption_Close:
		add(buf, &n, L(0.5, 0.5, 9.5, 9.5), L(9.5, 0.5, 0.5, 9.5))
	}
	return buf[:n]
}

@(private = "file")
seg_dist :: proc(p, a, b: [2]f32) -> f32 {
	ab := b - a
	l2 := ab.x * ab.x + ab.y * ab.y
	t := f32(0)
	if l2 > 0 {t = clamp(((p.x - a.x) * ab.x + (p.y - a.y) * ab.y) / l2, 0, 1)}
	q := a + ab * t
	return math.sqrt((p.x - q.x) * (p.x - q.x) + (p.y - q.y) * (p.y - q.y))
}

@(private = "file")
len2 :: proc(v: [2]f32) -> f32 {return math.sqrt(v.x * v.x + v.y * v.y)}

// Distance from p to the primitive's CENTER LINE (strokes), and the signed
// distance into its filled region (Half only; +inf for the rest), in grid units.
@(private = "file")
prim_dist :: proc(pr: Prim, p: [2]f32) -> (stroke_d: f32, fill_sd: f32) {
	fill_sd = max(f32)
	switch pr.kind {
	case .Line:
		stroke_d = seg_dist(p, pr.a, pr.b)
	case .Circle:
		stroke_d = abs(len2(p - pr.a) - pr.r)
	case .Arc:
		d := p - pr.a
		ang := math.to_degrees(math.atan2(d.y, d.x))
		// Bring the point's angle into [a0, a0 + 360) and test the range.
		for ang < pr.a0 {ang += 360}
		for ang >= pr.a0 + 360 {ang -= 360}
		if ang <= pr.a1 {
			stroke_d = abs(len2(d) - pr.r)
		} else {
			e0 := pr.a + {math.cos(math.to_radians(pr.a0)), math.sin(math.to_radians(pr.a0))} * pr.r
			e1 := pr.a + {math.cos(math.to_radians(pr.a1)), math.sin(math.to_radians(pr.a1))} * pr.r
			stroke_d = min(len2(p - e0), len2(p - e1))
		}
	case .Rrect:
		// Signed distance to a rounded box (Quilez), absolute for a stroke.
		half := pr.b * 0.5
		c := pr.a + half
		q := [2]f32{abs(p.x - c.x), abs(p.y - c.y)} - half + {pr.r, pr.r}
		outside := len2({max(q.x, 0), max(q.y, 0)})
		inside := min(max(q.x, q.y), 0)
		stroke_d = abs(outside + inside - pr.r)
	case .Half:
		disc := len2(p - pr.a) - pr.r
		fill_sd = max(disc, p.x - pr.a.x)
		stroke_d = max(f32)
	}
	return
}

// Rasterize `id` into a `px` x `px` coverage bitmap (row-major, 0..255).
//
// Per pixel, the distance from its center to the nearest primitive, in PIXELS,
// and coverage = clamp(0.5 + stroke/2 - d, 0, 1): the same one-pixel analytic edge
// the rect shader uses for its stroke. A filled region uses
// clamp(0.5 - sd, 0, 1). Round caps and joins fall out of the distance itself --
// the distance to a segment's endpoint is a circle around it.
icon_raster :: proc(id: Icon_Id, px: int, allocator := context.allocator) -> []u8 {
	if px <= 0 {return nil}
	out := make([]u8, px * px, allocator)
	buf: [16]Prim
	prims := icon_prims(id, &buf)
	k := f32(px) / icon_grid(id) // pixels per grid unit
	sw := icon_stroke(id, px)
	for y in 0 ..< px {
		for x in 0 ..< px {
			p := [2]f32{(f32(x) + 0.5) / k, (f32(y) + 0.5) / k}
			best := max(f32)
			fill := max(f32)
			for pr in prims {
				d, sd := prim_dist(pr, p)
				best = min(best, d)
				fill = min(fill, sd)
			}
			cov := clamp(0.5 + sw * 0.5 - best * k, 0, 1)
			if fill < max(f32) {cov = max(cov, clamp(0.5 - fill * k, 0, 1))}
			out[y * px + x] = u8(cov * 255 + 0.5)
		}
	}
	return out
}

// The bounding box of every primitive, in grid units, before the stroke. For the
// icon test: no coverage may fall outside this grown by half a stroke and one
// pixel of edge.
icon_bounds :: proc(id: Icon_Id) -> (lo, hi: [2]f32) {
	buf: [16]Prim
	lo, hi = {max(f32), max(f32)}, {-max(f32), -max(f32)}
	grow :: proc(lo, hi: ^[2]f32, p: [2]f32) {
		lo.x, lo.y = min(lo.x, p.x), min(lo.y, p.y)
		hi.x, hi.y = max(hi.x, p.x), max(hi.y, p.y)
	}
	for pr in icon_prims(id, &buf) {
		switch pr.kind {
		case .Line:
			grow(&lo, &hi, pr.a);grow(&lo, &hi, pr.b)
		case .Circle, .Half, .Arc:
			grow(&lo, &hi, pr.a - {pr.r, pr.r});grow(&lo, &hi, pr.a + {pr.r, pr.r})
		case .Rrect:
			grow(&lo, &hi, pr.a);grow(&lo, &hi, pr.a + pr.b)
		}
	}
	return
}
