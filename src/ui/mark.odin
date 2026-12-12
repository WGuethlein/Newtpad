// Layer: ui -- the app mark (UI spec §4.5, §16a): caret on paper.
//
// ONE PRODUCER for the drawing, at any size: the 16 px mark in the title row
// (program's mark_draw) and every entry of the application icon
// (tools/gen_icon, which imports this package). The spec asks that the window
// and the icon match; they did not while each had its own table of rectangles
// (the icon had its caret beside the lines, in another colour, and no border).
//
// The drawing is 16 units square: paper from (2, 1), 12 x 14, with a border and
// rounded corners; two text lines, 7 x 1.2 and 5 x 1.2; a 1.6 x 3 caret under
// them. Every rectangle lands on whole pixels, each coordinate rounded on its
// own, so nothing is soft at 16 px.
//
// Pure arithmetic over f32 in device pixels.
package ui

// The paper's corner radius in units. The spec says 2; at 16 px that reads as
// a square (HANDOFF §6eh), and direction D's board draws it softer, so it has
// been 3 since Hearth batch 2. An owner question (q-owed-mark.png).
APP_MARK_RADIUS_UNITS :: f32(3)

// The colours that do not follow the theme (spec §16a). The caret is the live
// Accent in the window and APP_MARK_CARET in the icon, which never changes.
APP_MARK_PAPER :: [3]u8{0xF2, 0xEB, 0xE0}
APP_MARK_EDGE :: [3]u8{0xB9, 0xB0, 0xA2}
APP_MARK_INK :: [3]u8{0x8A, 0x80, 0x76}
APP_MARK_CARET :: [3]u8{0xB0, 0x54, 0x2A}

App_Mark :: struct {
	paper:  Rect, // the border's outer edge
	border: f32, // the border's thickness; the paper fill is inset by it
	radius: f32, // of `paper`; the fill's is radius - border
	line1:  Rect,
	line2:  Rect,
	caret:  Rect,
}

// THE PRODUCER. `box` is the square the mark is drawn in; `border` is the
// border's thickness in pixels (a hairline in the window).
app_mark_layout :: proc(box: Rect, border: f32) -> (M: App_Mark) {
	u := box.w / 16
	at :: proc(box: Rect, u, x, y, w, h: f32) -> Rect {
		return {f32(int(box.x + x * u + 0.5)), f32(int(box.y + y * u + 0.5)), max(1, f32(int(w * u + 0.5))), max(1, f32(int(h * u + 0.5)))}
	}
	M.paper = at(box, u, 2, 1, 12, 14)
	M.border = border
	M.radius = max(2, f32(int(APP_MARK_RADIUS_UNITS * u + 0.5)))
	M.line1 = at(box, u, 4.5, 4.5, 7, 1.2)
	M.line2 = at(box, u, 4.5, 7.5, 5, 1.2)
	M.caret = at(box, u, 4.5, 10.2, 1.6, 3)
	return
}

// The icon's border for a `size` px entry: 1 px up to 32, then half a unit.
app_icon_border :: proc(size: int) -> f32 {
	return max(1, f32(int(f32(size) / 32 + 0.5)))
}
