// Layer: ui -- where a footer flyout hangs (UI spec §13.2).
//
// ONE PRODUCER for the box of every flyout: the file-type list (a palette pick
// shown as a flyout) and the encoding, line-ending and tab-size lists (menu
// panels, menu_panel_layout's `.Above` kind, which calls this). The flyout's
// rows are laid out by the producer that owns its row model; this decides only
// where its box goes, so both row models hang from a cell by one rule:
//
//     bottom edge `gap` above the footer, right edge on the cell's right edge,
//     slid left to stay `edge` inside the window, and never taller than the room
//     above the footer.
//
// `anchor` is the cell's HIT rect (the full footer height), so `anchor.y` is the
// footer's top edge whatever the cell's drawn height.
//
// Pure arithmetic over f32 in device pixels: the caller scales the numbers.
package ui

Picker_Box :: struct {
	box:     Rect, // border included
	slid:    bool, // it could not keep its right edge on the cell's and moved left
	clamped: bool, // it was cut to the room above the footer
}

@(private = "file")
pk_whole :: proc(v: f32) -> f32 {return f32(int(v + 0.5)) if v >= 0 else -f32(int(-v + 0.5))}

// THE PRODUCER. `w`, `h` are the flyout's natural size, border included.
picker_layout :: proc(anchor: Rect, w, h: f32, work: Rect, gap, edge: f32) -> (P: Picker_Box) {
	lo_x, hi_x := work.x + edge, work.x + work.w - edge
	lo_y := work.y + edge
	ww := min(w, max(0, hi_x - lo_x))
	x := anchor.x + anchor.w - ww
	if x + ww > hi_x {x = hi_x - ww;P.slid = true}
	if x < lo_x {x = lo_x;P.slid = true}
	bottom := anchor.y - gap
	hh := h
	if bottom - hh < lo_y {
		hh = max(0, bottom - lo_y)
		P.clamped = true
	}
	P.box = {pk_whole(x), pk_whole(bottom - hh), pk_whole(ww), pk_whole(hh)}
	return
}
