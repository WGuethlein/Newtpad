// Layer: ui -- the scrollbar (UI spec §8, §2.3; Hearth batch 9c).
//
// ONE PRODUCER for every overlay scrollbar in the window: the editor's vertical
// bar, the preview's, and the horizontal one. scrollbar_layout places the LANE
// (the hit area, 14 px) and the THUMB inside it (8 px, inset 3 from the pane's
// edge, never shorter than 24), and every consumer reads what it returns: the
// draw (the thumb), the press (the lane), the hover and the drag (the thumb's
// run along the axis), the driver's `layout`. Nothing else computes a scrollbar
// coordinate.
//
// There is no track fill and there are no arrows: the lane is invisible, and it
// is still the whole target (a press beside the thumb grabs it; a press above or
// below it jumps).
//
// Pure arithmetic over f32 in device pixels: the caller scales the metrics.
package ui

Scrollbar_Metrics :: struct {
	thumb:     f32, // 8: the thumb's thickness
	inset:     f32, // 3: from the pane's edge to the thumb
	min_thumb: f32, // 24: the thumb's least length
	// 3 for the document's bars, 0 for a menu or palette panel (its lane is
	// already inside the panel's padding): how far the thumb's RUN stops short of
	// each end of the lane. Without it a thumb at the top of the range sat flush
	// on the title row's border and read as part of it (owner, 2026-12-13, H15:
	// "the vertical goes into the header bar"). The lane -- the hit area -- keeps
	// its full length; only the thumb's travel is shorter.
	ends:      f32,
}

Scrollbar_In :: struct {
	horizontal: bool,
	// The hit area. The thumb travels its long side: y..y+h for a vertical bar,
	// x..x+w for a horizontal one. The caller may narrow its short side (the
	// editor's bar in Split gives the divider's band up) without moving the thumb.
	lane:       Rect,
	// The pane's edge the thumb is inset from: the right x of a vertical bar's
	// pane, the bottom y of a horizontal bar's.
	edge:       f32,
	size:       f32, // the share of the content on screen, 0..1 (the thumb's length)
	frac:       f32, // where the view is in its scrollable range, 0..1
}

Scrollbar :: struct {
	shown:      bool,
	horizontal: bool,
	lane:       Rect, // the hit area
	thumb:      Rect, // what is drawn
	radius:     f32, // half the thumb's thickness
	// The same thumb along the axis. track_* is the lane's long side; the thumb
	// travels track_len - thumb_len.
	track_lo:   f32,
	track_len:  f32,
	thumb_lo:   f32,
	thumb_len:  f32,
}

// THE PRODUCER. Not shown when the lane has no length.
scrollbar_layout :: proc(in_: Scrollbar_In, m: Scrollbar_Metrics) -> (S: Scrollbar) {
	lo, length := in_.lane.y, in_.lane.h
	if in_.horizontal {lo, length = in_.lane.x, in_.lane.w}
	if length <= 0 {return}
	S.shown = true
	S.horizontal = in_.horizontal
	S.lane = in_.lane
	// The run, `ends` in from both ends of the lane -- unless that would leave it
	// shorter than the least thumb, when the run is the whole lane as before.
	if e := max(0, m.ends); e > 0 && length - 2 * e >= m.min_thumb {
		lo += e
		length -= 2 * e
	}
	S.track_lo, S.track_len = lo, length
	S.thumb_len = clamp(clamp(in_.size, 0, 1) * length, min(m.min_thumb, length), length)
	// The thumb travels the track MINUS its own length: at the end of the range
	// its far end meets the track's far end. scrollbar_frac_at is the exact
	// inverse, which is what makes "grab it and it does not move" true.
	S.thumb_lo = lo + clamp(in_.frac, 0, 1) * (length - S.thumb_len)
	// Whole pixels across the bar, so the thumb's long edges are crisp.
	across := f32(int(in_.edge - m.inset - m.thumb + 0.5))
	thick := max(1, f32(int(m.thumb + 0.5)))
	if in_.horizontal {
		S.thumb = {S.thumb_lo, across, S.thumb_len, thick}
	} else {
		S.thumb = {across, S.thumb_lo, thick, S.thumb_len}
	}
	S.radius = thick * 0.5
	return
}

Scrollbar_Part :: enum u8 {
	None, // outside the lane
	Lane, // in the lane, before or after the thumb: a press jumps
	Thumb, // level with the thumb, anywhere across the lane: a press grabs it
}

scrollbar_hit :: proc(S: Scrollbar, x, y: f32) -> Scrollbar_Part {
	if !S.shown || !rect_hit(S.lane, x, y) {return .None}
	p := x if S.horizontal else y
	if p >= S.thumb_lo && p < S.thumb_lo + S.thumb_len {return .Thumb}
	return .Lane
}

// Where in the thumb a press at `p` (along the axis) took hold. On the thumb,
// that offset, so the thumb stays under the pointer. On the bare lane, `rail`:
// 0 puts the thumb's start at the pointer, half the thumb centers it.
scrollbar_grab :: proc(S: Scrollbar, p, rail: f32) -> f32 {
	if S.shown && p >= S.thumb_lo && p < S.thumb_lo + S.thumb_len {return p - S.thumb_lo}
	return rail
}

// The fraction of the scrollable range a drag points at: the THUMB's start
// (pointer minus the grab) over its travel. The inverse of scrollbar_layout.
scrollbar_frac_at :: proc(S: Scrollbar, p, grab: f32) -> f32 {
	return clamp(((p - grab) - S.track_lo) / max(1, S.track_len - S.thumb_len), 0, 1)
}
