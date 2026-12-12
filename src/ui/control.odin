// Layer: ui — control GEOMETRY. Where things are; not what they look like.
//
// This is the package's first real occupant (Wyatt, 2026-08-04), and the split
// that finally made it possible is worth stating because it is not the split the
// stub anticipated.
//
// The stub said "produces draw intent for the renderer". A ui package that draws
// needs plat.Gfx, plat.Text and the theme — and the theme lives in `program`. So
// every previous attempt at this extraction had to move the theme down first,
// which is how a button turns into a rewrite. That is why this package sat empty
// for sixteen batches.
//
// CLAUDE.md's actual rule is narrower than "ui draws":
//
//     A widget's geometry is produced by exactly one *_layout() procedure,
//     consumed by the draw AND the hit-test AND the hover AND the cursor.
//
// It never says the producer must draw. Splitting there gives a package that is
// pure arithmetic over f32 and strings: no COM, no device, no theme, no
// Document. It satisfies "never calls Win32/COM directly" by construction rather
// than by discipline, and it is the first layer besides `base` that
// `odin test` can reach.
//
// THE BOUNDARY, for whoever extends this: **ui decides where things are;
// program decides what they look like.** Colours, fonts and quads stay up there.
// Text advances come DOWN as numbers, in Metrics — a number crossing the seam,
// not a type.
package ui

// The chrome's type roles (UI spec §2.5). ui names a ROLE; program maps it to a
// pixel size and a face. Sizes are not ui's business -- they scale with DPI, and
// DPI is a platform fact.
Text_Size :: enum u8 {
	Body, // 13: menu titles, tabs, menu rows, buttons, the band, notices
	Caption, // 12: footer, key hints, descriptions, counts, chips
	Query, // 15: the palette's query
	Row, // 14: a Settings row label
	Title, // 16 / 600: the sheet nav title, a dialog title
	Heading, // 18 / 600: a Settings section title
	Body_Strong, // 13 / 600: emphasis inside chrome body text
}

// How wide `s` is at `size`, in pixels. A FUNCTION VALUE, so no platform type
// crosses into ui (UI spec §2.5): program passes a proc that asks DirectWrite,
// `odin test` passes one with a fixed advance or a table. `ctx` is whatever the
// caller's proc needs (program's Text); ui only hands it back. There are no
// closures in Odin, and a global would make two Texts in one test process one.
Measure_Proc :: #type proc(ctx: rawptr, s: string, size: Text_Size) -> f32

// Text width through the metrics' measure, or 0 with none (a Metrics built for
// boxes only).
measure :: proc(m: Metrics, s: string, size: Text_Size) -> f32 {
	if m.measure == nil || s == "" {return 0}
	return m.measure(m.measure_ctx, s, size)
}

// The box metrics a control is built from, and how to measure its text.
//
// PROPORTIONAL since Hearth batch 2. This used to carry `label_cw` / `chord_cw`,
// one advance per character for each size, and every width in every control was
// `cells * cw` -- correct only while the chrome was a monospace face. The chrome
// is Segoe UI now (spec §2.5), so a width is a measurement of the string, and the
// only way ui can have one without depending on platform is to be handed the
// measuring procedure. Removing the two fields made every producer that read them
// a compile error, which is how the sites were found (the plan's risk 3).
Metrics :: struct {
	h:           f32, // box height
	pad:         f32, // horizontal padding inside the box, each side
	gap:         f32, // between a label and its chord
	label:       Text_Size, // the label's type role
	chord:       Text_Size, // the chord's type role
	measure:     Measure_Proc,
	measure_ctx: rawptr,
	baseline:    f32, // from the box's top edge down to the text baseline
	// Round every coordinate to a whole pixel.
	//
	// A rendering concern reaching into a geometry package, and it belongs here
	// anyway: the alternative is the DRAW rounding while the hit-test does not, and
	// half a pixel of divergence between them is the same seam bug as thirty, just
	// harder to see. One producer means one rounding.
	//
	// Opt-in because it is not free: rounding a CENTRED glyph moves it up to half a
	// pixel off centre, which is the right trade for chrome text (a blurry label is
	// worse than a half-pixel lean) and the wrong one for a test asserting exact
	// symmetry. find_actions and menu_bar_command set it; the unit tests do not.
	snap:     bool,
}

// A labelled control: a box with its label and optional chord already placed.
//
// `tag` is an int and not a Command_Id on purpose. That type belongs to
// `program`, and a ui that named it would be a ui that depends upward — the
// exact inversion this package exists to avoid. The caller maps tags to whatever
// it dispatches.
Button :: struct {
	x, y, w, h:   f32, // the box: the hover fill and the hit-test read exactly this
	tx, ty:       f32, // label origin; ty is the baseline
	cx:           f32, // chord origin, on the same baseline
	label, chord: string,
	tag:          int,
}

// The natural width of a button with this label and chord, before it is placed.
// Split out so a caller can measure a control for `pack` without building it.
button_width :: proc(label, chord: string, m: Metrics) -> f32 {
	w := m.pad + measure(m, label, m.label) + m.pad
	if chord != "" {w += m.gap + measure(m, chord, m.chord)}
	return w
}

@(private = "file")
rnd :: proc(v: f32, on: bool) -> f32 {
	return f32(int(v + 0.5)) if on else v
}

// The width `button_layout` will actually produce for a given natural width,
// rounding included.
//
// Exists because a caller that PLACES controls itself -- the status bar walks its
// right group leftwards from the window edge -- has to step by the same number
// this package will round to, or the box it steps past and the box it lays out
// differ by up to a pixel and adjacent controls overlap. `rnd` is private and the
// rounding does not depend on x, so this is the whole of what such a caller needs.
snap_w :: proc(w: f32, m: Metrics) -> f32 {return rnd(w, m.snap)}

// THE ONE PRODUCER. `x, y` is the box's top-left.
button_layout :: proc(x, y: f32, label, chord: string, m: Metrics, tag := 0) -> Button {
	b := Button {
		x     = x,
		y     = y,
		w     = button_width(label, chord, m),
		h     = m.h,
		label = label,
		chord = chord,
		tag   = tag,
	}
	b.tx = x + m.pad
	b.ty = y + m.baseline
	b.cx = b.tx + measure(m, label, m.label) + m.gap
	if m.snap {
		b.x, b.y, b.w, b.h = rnd(b.x, true), rnd(b.y, true), rnd(b.w, true), rnd(b.h, true)
		b.tx, b.ty, b.cx = rnd(b.tx, true), rnd(b.ty, true), rnd(b.cx, true)
	}
	return b
}

// A square control — a stepper, a close glyph — whose label is centred rather
// than left-padded. Same struct, so the draw and the hit-test do not branch.
button_square :: proc(x, y, size: f32, label: string, m: Metrics, tag := 0) -> Button {
	b := Button {
		x     = x,
		y     = y,
		w     = size,
		h     = size,
		label = label,
		tag   = tag,
	}
	b.tx = x + (size - measure(m, label, m.label)) * 0.5
	b.ty = y + m.baseline
	b.cx = b.tx
	if m.snap {
		b.x, b.y, b.w, b.h = rnd(b.x, true), rnd(b.y, true), rnd(b.w, true), rnd(b.h, true)
		b.tx, b.ty, b.cx = rnd(b.tx, true), rnd(b.ty, true), rnd(b.cx, true)
	}
	return b
}

// Consumed by the click, the hover and the pointer cursor. Half-open on both
// axes, so two controls sharing an edge cannot both claim it.
button_hit :: proc(b: Button, mx, my: f32) -> bool {
	return mx >= b.x && mx < b.x + b.w && my >= b.y && my < b.y + b.h
}

// --- the drop rule -------------------------------------------------------
//
// One control in a strip, as a width and a priority, for `pack`.
Item :: struct {
	w:    f32, // natural width
	drop: int, // HIGHER goes first. Ties break toward the later item.
	tag:  int,
}

// Decide which items survive in `avail`, dropping by priority, and return the
// width the survivors need (gaps included).
//
// TWO PASSES, DELIBERATELY: this decides survival and does NOT place anything.
// The status bar learned that the hard way — it placed right-to-left and then
// dropped, which meant a dropped cell left a hole at the flush edge and the drop
// order was forced to be positional rather than intentional. Deciding first lets
// a right-aligned group stay flush and lets the caller declare an order that has
// nothing to do with position (the find bar drops its Filter pill before its
// close button, because Ctrl+L and Esc both still work and neither reports
// state).
//
// SHAPE A (HANDOFF §4): a bounded scan must not report a confident wrong answer.
// This one cannot claim "everything fits" after stopping early — it recomputes
// the total from the survivor set on each removal rather than subtracting as it
// goes, so the returned width always describes exactly the set `keep` marks.
pack :: proc(items: []Item, avail, gap: f32, keep: []bool) -> (used: f32) {
	n := min(len(items), len(keep))
	for i in 0 ..< n {keep[i] = true}

	total :: proc(items: []Item, keep: []bool, n: int, gap: f32) -> f32 {
		w := f32(0)
		seen := 0
		for i in 0 ..< n {
			if !keep[i] {continue}
			w += items[i].w
			if seen > 0 {w += gap}
			seen += 1
		}
		return w
	}

	used = total(items, keep, n, gap)
	for used > avail {
		// The surviving item with the highest drop priority; the LATER one wins a
		// tie, so a caller listing controls left to right gets right-to-left
		// removal for free when every priority is equal.
		victim := -1
		for i in 0 ..< n {
			if !keep[i] {continue}
			if victim < 0 || items[i].drop >= items[victim].drop {victim = i}
		}
		if victim < 0 {break} // nothing left to give up
		keep[victim] = false
		used = total(items, keep, n, gap)
	}
	return used
}

// A SEGMENTED CONTROL: N equal square cells in a row, one of them current.
//
// Built for the markdown preview's column control (Full / Left / Centre /
// Right), which is the first control in the product that sits OVER the content
// rather than in the chrome. That is why it is square-celled and label-driven
// rather than another `pack` group: the cells are glyphs, they are all the same
// width by construction, and the whole strip has to be placeable from its RIGHT
// edge, since it hangs off the top-right corner of a pane whose left edge moves.
//
// Returns the cells into `out` and the strip's own box, so the caller can draw a
// background behind the group and hit-test the group as a whole (for the hover
// that reveals it) without re-deriving either from the cells.
//
// `tag` is the cell's index, which is what makes the caller's mapping to its own
// enum a single cast at one site rather than a switch here. ui does not know what
// a column state is.
Segmented :: struct {
	x, y, w, h: f32, // the whole strip
	n:          int,
}

// The strip's width for `n` cells, before placing it. A caller that positions
// from the right edge needs this before it can choose an x.
segmented_width :: proc(n: int, size, gap: f32) -> f32 {
	if n <= 0 {return 0}
	return f32(n) * size + f32(n - 1) * gap
}

// THE ONE PRODUCER. `right, y` is the strip's top-RIGHT corner, because that is
// how the caller places it: flush to a pane's right margin, whatever the pane's
// width. Placing from the left would make every caller compute
// `right - segmented_width(..)` itself, which is this arithmetic copied out.
//
// `out` must hold at least `n` entries; the count actually written is returned in
// the strip's `n`, so a short slice truncates rather than overruns.
segmented_layout :: proc(right, y, size, gap: f32, labels: []string, m: Metrics, out: []Button) -> (s: Segmented) {
	n := min(len(labels), len(out))
	if n <= 0 {return}
	w := segmented_width(n, size, gap)
	x := right - w
	s = Segmented {
		x = x,
		y = y,
		w = w,
		h = size,
		n = n,
	}
	for i in 0 ..< n {
		// From the UNSNAPPED x, then snapped per cell by button_square. Accumulating
		// from a snapped origin would let each cell's rounding compound into the
		// next, so the last cell of a four-cell strip could sit two pixels from
		// where the strip's own right edge says it ends.
		out[i] = button_square(x + f32(i) * (size + gap), y, size, labels[i], m, i)
	}
	// THE STRIP'S BOX IS DERIVED FROM ITS CELLS under snap, not rounded on its own.
	// Rounding the two independently let `s.x + s.w` differ from the last cell's
	// right edge -- the strip's background quad and the thing it sits behind
	// disagreeing by a pixel, which is a one-producer routine producing two
	// answers. Caught by the whole-branch review, which also noted the snapped path
	// had no test: every case in control_test.odin used a Metrics with snap false
	// while the product sets it true.
	if m.snap && n > 0 {
		s.x = out[0].x
		s.w = (out[n - 1].x + out[n - 1].w) - s.x
		s.y, s.h = rnd(s.y, true), rnd(s.h, true)
	}
	return
}

// Which cell is at (mx, my), or -1. The STRIP's own hit, not a loop over the
// cells, is `segmented_hit_strip` below -- the two answer different questions and
// the preview needs both: the strip decides whether the control is hovered (and
// so drawn at all), a cell decides what a click does.
segmented_cell_at :: proc(cells: []Button, n: int, mx, my: f32) -> int {
	for i in 0 ..< min(n, len(cells)) {
		if button_hit(cells[i], mx, my) {return i}
	}
	return -1
}

// --- the Settings sheet's controls (UI spec §2.2, §11.2; Hearth batch 8) --------
//
// One producer each, as the spec's table names them. Each returns the rects its
// paint draws and its click reads; nothing about colour or state lives here.

// A SEGMENTED CONTROL WITH TEXT: a track with `track_pad` around equal-height
// cells, each as wide as its label plus `pad` either side, `gap` apart. Unlike
// segmented_layout's square glyph cells, each cell is measured -- in the
// SEMIBOLD role, so the selected segment's 600 label fits the cell it was
// measured for and no segment changes width when the selection moves.
SEG_MAX :: 8

Seg_Geo :: struct {
	track: Rect,
	cells: [SEG_MAX]Rect,
	n:     int,
	pad:   f32, // the padding the cells got (less than asked when squeezed)
}

Seg_Metrics :: struct {
	h:         f32, // a cell's height (26 in Settings)
	track_pad: f32, // 2
	gap:       f32, // 2
	pad:       f32, // 12: either side of a label
	pad_min:   f32, // squeezing stops here; then the cells share the width
	size:      Text_Size, // the label role it is measured in
}

// The natural width of the whole track.
seg_text_width :: proc(labels: []string, m: Seg_Metrics, mm: Metrics) -> f32 {
	n := min(len(labels), SEG_MAX)
	if n == 0 {return 0}
	w := 2 * m.track_pad + f32(n - 1) * m.gap
	for i in 0 ..< n {w += 2 * m.pad + measure(mm, labels[i], m.size)}
	return w
}

// THE PRODUCER. `max_w` > 0 squeezes the track to fit: first the padding comes
// down toward pad_min, then the cells share what is left in proportion to their
// labels (the paint fits each label to its cell). Whole pixels throughout.
seg_text_layout :: proc(x, y: f32, labels: []string, m: Seg_Metrics, mm: Metrics, max_w: f32 = 0) -> (g: Seg_Geo) {
	n := min(len(labels), SEG_MAX)
	if n == 0 {return}
	g.n = n
	lw: [SEG_MAX]f32
	text := f32(0)
	for i in 0 ..< n {
		lw[i] = measure(mm, labels[i], m.size)
		text += lw[i]
	}
	fixed := 2 * m.track_pad + f32(n - 1) * m.gap
	pad := m.pad
	if max_w > 0 && fixed + text + 2 * pad * f32(n) > max_w {
		pad = max(m.pad_min, (max_w - fixed - text) / (2 * f32(n)))
	}
	cw: [SEG_MAX]f32
	total := fixed
	for i in 0 ..< n {
		cw[i] = lw[i] + 2 * pad
		total += cw[i]
	}
	if max_w > 0 && total > max_w {
		room := max(max_w - fixed, f32(n))
		sum := total - fixed
		for i in 0 ..< n {cw[i] = cw[i] * room / sum}
		total = max_w
	}
	g.pad = pad
	tx := rnd(x, true)
	g.track = {tx, rnd(y, true), 0, rnd(m.h + 2 * m.track_pad, true)}
	cx := x + m.track_pad
	for i in 0 ..< n {
		l := rnd(cx, true)
		r := rnd(cx + cw[i], true)
		g.cells[i] = {l, g.track.y + rnd(m.track_pad, true), r - l, rnd(m.h, true)}
		cx += cw[i] + m.gap
	}
	g.track.w = (g.cells[n - 1].x + g.cells[n - 1].w + rnd(m.track_pad, true)) - g.track.x
	return
}

// Which cell is at (x, y), or -1 (the 2 px gaps and the track's padding are no
// cell's).
seg_text_hit :: proc(g: Seg_Geo, x, y: f32) -> int {
	for i in 0 ..< g.n {if rect_hit(g.cells[i], x, y) {return i}}
	return -1
}

// A SWITCH: a 32 x 18 track (radius 9) with a 12 px knob 3 in from the end it is
// on. `hit` is taller than the track (24, spec §18.4's minimum target), the track
// centred in it; the click and the hover read `hit`, the paint the other two.
Switch_Geo :: struct {
	hit, track, knob: Rect,
}

Switch_Metrics :: struct {
	w, h, hit_h, knob, inset: f32,
}

switch_layout :: proc(x, y: f32, on: bool, m: Switch_Metrics) -> (g: Switch_Geo) {
	g.hit = {rnd(x, true), rnd(y, true), rnd(m.w, true), rnd(m.hit_h, true)}
	g.track = {g.hit.x, g.hit.y + rnd((m.hit_h - m.h) * 0.5, true), g.hit.w, rnd(m.h, true)}
	k := rnd(m.knob, true)
	kin := rnd(m.inset, true)
	kx := g.track.x + kin if !on else g.track.x + g.track.w - kin - k
	g.knob = {kx, g.track.y + rnd((g.track.h - k) * 0.5, true), k, k}
	return
}

// A STEPPER: [−][value][+] in one bordered box.
Stepper_Geo :: struct {
	box, minus, value, plus: Rect,
}

stepper_layout :: proc(x, y, btn_w, value_w, h: f32) -> (g: Stepper_Geo) {
	bx, by := rnd(x, true), rnd(y, true)
	bw, vw, hh := rnd(btn_w, true), rnd(value_w, true), rnd(h, true)
	g.minus = {bx, by, bw, hh}
	g.value = {bx + bw, by, vw, hh}
	g.plus = {bx + bw + vw, by, bw, hh}
	g.box = {bx, by, 2 * bw + vw, hh}
	return
}

// A SELECT: a bordered box with its value on the left and a chevron on the right.
Select_Geo :: struct {
	box, label, chevron: Rect,
}

select_layout :: proc(x, y, w, h, pad_l, pad_r, chev: f32) -> (g: Select_Geo) {
	g.box = {rnd(x, true), rnd(y, true), rnd(w, true), rnd(h, true)}
	c := rnd(chev, true)
	g.chevron = {g.box.x + g.box.w - rnd(pad_r, true) - c, g.box.y + rnd((g.box.h - c) * 0.5, true), c, c}
	lx := g.box.x + rnd(pad_l, true)
	g.label = {lx, g.box.y, max(0, g.chevron.x - 8 - lx), g.box.h}
	return
}

// Is the pointer over the strip as a whole? Deliberately NOT "over any cell":
// with a gap between cells there are pixels inside the strip that belong to no
// cell, and a control that flickers out when the pointer crosses a one-pixel gap
// between its own buttons is worse than one that never appears.
segmented_hit_strip :: proc(s: Segmented, mx, my: f32) -> bool {
	return mx >= s.x && mx < s.x + s.w && my >= s.y && my < s.y + s.h
}
