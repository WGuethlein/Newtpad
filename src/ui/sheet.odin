// Layer: ui -- the Settings sheet's geometry.
//
// ONE PRODUCER. settings_sheet_layout places the sheet, the section navigation
// (a column, or a row of segments below 640 px), the close button, the body's
// heading (or the Font screen's breadcrumb) and every setting row: its label, its
// wrapped description and each of its controls, inner geometry included (the
// segments of a segmented control, a stepper's three boxes, a switch's knob, a
// list's visible rows). program feeds it the window, the rows as text and control
// kinds, the scroll offset and a way to measure text; the draw, the click, the
// hover, the pointer shape, the keyboard focus ring, the scroll and the driver's
// `layout` all read the rects it returns. Nothing else computes a coordinate on
// the sheet.
//
// THE BODY SCROLLS ALONE, and the chrome pass has no scissor (renderer.odin), so
// an element is shown only when it lies WHOLLY inside the body's viewport. That
// is one predicate (`inside`), set here, and both the paint and the hit-test read
// it: a control that is not drawn cannot be clicked, and one that is drawn is
// whole. An element leaving the viewport therefore disappears a few pixels early
// rather than being cut -- the price of no scissor, recorded as owed.
//
// Pure arithmetic over f32 in device pixels: the caller scales the metrics.
package ui

SHEET_SECTIONS_MAX :: 6
SHEET_ROWS_MAX :: 24
SHEET_PARTS_MAX :: 4
SHEET_DESC_LINES :: 2
SHEET_LIST_MAX :: 10

Sheet_Part_Kind :: enum u8 {
	None,
	Switch,
	Segments,
	Stepper,
	Select,
	Button, // secondary
	Primary, // the accent button
	Link, // text in Accent_Text, no fill
	Field, // a one-line text field
	List, // a list box of `rows` items, `vis` shown
	Box, // a caller-drawn area `h` tall (the Font screen's preview)
}

Sheet_Part_In :: struct {
	kind:    Sheet_Part_Kind,
	labels:  []string, // segments: one each; select: [0] the value shown; button / link: [0]
	options: []string, // select: every option, so its width does not follow the value
	on:      bool, // switch: on
	rows:    int, // list: items in all
	vis:     int, // list: items shown at once
	first:   int, // list: the first item shown (clamped here)
	h:       f32, // box: height
	full:    bool, // field / list / box: as wide as the body
}

Sheet_Row_In :: struct {
	label: string,
	desc:  string, // wraps, at most SHEET_DESC_LINES (the last ellipsized when cut)
	parts: [SHEET_PARTS_MAX]Sheet_Part_In,
	n:     int,
}

Sheet_In :: struct {
	win:      Rect, // the client area
	title:    string, // "Settings"
	sections: []string, // the nav, in order
	section:  int, // the one shown
	heading:  string, // the body's title: the section's name, or the Font screen's leaf
	sub:      string, // the line under it ("Changes apply at once.")
	crumb:    string, // non-empty: the heading is "crumb › heading" and crumb is a link back
	rows:     []Sheet_Row_In,
	scroll:   f32, // the body's offset, clamped here
}

Sheet_Metrics :: struct {
	w_max, h_max:      f32, // 800, 560
	margin:            f32, // 24: min(w_max, W - 2 margin)
	narrow_w:          f32, // 640: below it the nav becomes segments
	narrow_margin:     f32, // 16
	nav_w:             f32, // 200
	nav_pad_y:         f32, // 16
	nav_pad_x:         f32, // 8
	title_h:           f32, // 22
	title_pad_t:       f32, // 4
	title_pad_b:       f32, // 12
	title_pad_x:       f32, // 12
	nav_row_h:         f32, // 32
	nav_row_gap:       f32, // 2
	bar_h:             f32, // 44: the narrow nav row
	seg:               Seg_Metrics, // a Settings segmented control (26 tall)
	pad_t, pad_x:      f32, // 24, 32: the body's padding
	pad_b:             f32, // 24
	narrow_pad:        f32, // 16: the body's padding below narrow_w
	close:             f32, // 28
	close_in:          f32, // 12
	head_h:            f32, // 24
	sub_gap, sub_h:    f32, // 4, 16
	rows_gap:          f32, // 12: the sub line to the first row
	row_pad:           f32, // 14: above and below a row's content
	label_h, desc_h:   f32, // 20, 16
	label_min:         f32, // 200: the label column's minimum beside a control
	col_gap:           f32, // 24: label column to control column
	part_gap:          f32, // 8: between controls in a row
	line_gap:          f32, // 8: the label block to stacked controls, and between their lines
	ctl_h:             f32, // 30: stepper, select, button, field
	sw:                Switch_Metrics,
	step_btn_w:        f32, // 30
	step_val_w:        f32, // 48
	select_min:        f32, // 160
	select_max:        f32, // 260
	select_pad_l:      f32, // 12
	select_pad_r:      f32, // 10
	chev:              f32, // 12
	btn_pad:           f32, // 14
	list_row_h:        f32, // 28
	bar_w, bar_in:     f32, // 8, 3: the body's scrollbar
	bar_min:           f32, // 24: its thumb's minimum
}

Sheet_Part :: struct {
	kind:    Sheet_Part_Kind,
	r:       Rect, // the whole control: what a click on it hits
	inside:  bool, // wholly inside the body's viewport: drawn and clickable
	seg:     Seg_Geo, // segments
	sw:      Switch_Geo, // switch
	st:      Stepper_Geo, // stepper
	sel:     Select_Geo, // select
	items:   [SHEET_LIST_MAX]Rect, // list: the visible rows
	n_items: int,
	first:   int, // list: the item items[0] shows
	vis:     int, // list: the rows it has room for (what was asked, or fewer: see the producer)
}

Sheet_Row :: struct {
	r:        Rect, // the row, its padding included
	label:    Rect,
	label_in: bool,
	desc:     [SHEET_DESC_LINES]Rect,
	desc_in:  [SHEET_DESC_LINES]bool,
	lines:    [SHEET_DESC_LINES]Question_Line,
	n_desc:   int,
	cut:      bool, // the description did not fit: the last line runs to the end
	parts:    [SHEET_PARTS_MAX]Sheet_Part,
	n:        int,
	stacked:  bool, // the controls sit under the label, not beside it
	rule:     Rect, // the hairline under the row (h 0 on the last)
	rule_in:  bool,
}

Sheet_Layout :: struct {
	shown:      bool,
	narrow:     bool,
	sheet:      Rect, // border included
	nav:        Rect, // the column (wide) or the segments' row (narrow)
	title:      Rect, // "Settings" (wide only)
	nav_items:  [SHEET_SECTIONS_MAX]Rect,
	n_nav:      int,
	nav_seg:    Seg_Geo, // narrow: the nav as segments (nav_items are its cells)
	body:       Rect, // the viewport the rows scroll in
	close:      Rect,
	heading:    Rect,
	heading_in: bool,
	crumb:      Rect, // the breadcrumb's link (w 0 with none)
	sub:        Rect,
	sub_in:     bool,
	rows:       [SHEET_ROWS_MAX]Sheet_Row,
	n_rows:     int,
	content_h:  f32, // the body's content, its padding included
	scroll:     f32, // the offset used (clamped)
	max_scroll: f32,
	bar_on:     bool,
	track:      Rect, // the scrollbar's lane
	thumb:      Rect,
}

@(private = "file")
sr :: proc(v: f32) -> f32 {return f32(int(v + 0.5)) if v >= 0 else -f32(int(-v + 0.5))}

@(private = "file")
@(optimization_mode = "favor_size")
srect :: proc(x, y, w, h: f32) -> Rect {return {sr(x), sr(y), sr(w), sr(h)}}

// The width a part wants before it is placed (`avail` for a full-width one).
sheet_part_width :: proc(p: Sheet_Part_In, m: Sheet_Metrics, mm: Metrics, avail: f32) -> f32 {
	switch p.kind {
	case .None:
		return 0
	case .Switch:
		return m.sw.w
	case .Segments:
		return seg_text_width(p.labels, m.seg, mm)
	case .Stepper:
		return 2 * m.step_btn_w + max(m.step_val_w, (measure(mm, p.labels[0], .Body_Strong) + 16) if len(p.labels) > 0 else 0)
	case .Select:
		w := f32(0)
		for o in p.options {w = max(w, measure(mm, o, .Body))}
		if len(p.labels) > 0 {w = max(w, measure(mm, p.labels[0], .Body))}
		return clamp(m.select_pad_l + w + 8 + m.chev + m.select_pad_r, m.select_min, m.select_max)
	case .Button, .Primary:
		return 2 * m.btn_pad + measure(mm, p.labels[0] if len(p.labels) > 0 else "", .Body_Strong if p.kind == .Primary else .Body)
	case .Link:
		return 8 + measure(mm, p.labels[0] if len(p.labels) > 0 else "", .Body)
	case .Field, .List, .Box:
		return avail if p.full else min(avail, m.select_max)
	}
	return 0
}

sheet_part_height :: proc(p: Sheet_Part_In, m: Sheet_Metrics) -> f32 {
	switch p.kind {
	case .None:
		return 0
	case .Switch:
		return m.sw.hit_h
	case .Segments:
		return m.seg.h + 2 * m.seg.track_pad
	case .Stepper, .Select, .Button, .Primary, .Link, .Field:
		return m.ctl_h
	case .List:
		return f32(max(1, min(p.vis, SHEET_LIST_MAX))) * m.list_row_h
	case .Box:
		return p.h
	}
	return 0
}

// The fewest rows a list keeps when it gives rows up to fit the first screen.
SHEET_LIST_MIN :: 3

// THE PRODUCER.
//
// A LIST GIVES ROWS UP SO ITS ROW ENDS ON THE FIRST SCREEN. The Font screen is
// a preview, then the family list: at 1280 x 800 the sheet's body is 560 tall
// and a seven-row list ran below it, so choosing a family and seeing it took a
// scroll between the two. The list is laid out at the height asked for; when
// its row's bottom is below the body's (at scroll 0) it is laid out again with
// that many rows fewer -- unless that would leave fewer than SHEET_LIST_MIN,
// in which case nothing is cut and the body scrolls as before. Sheet_Part.vis
// says what it got, and the caller's keyboard reads that (the reveal, the page
// keys).
settings_sheet_layout :: proc(in_: Sheet_In, m: Sheet_Metrics, mm: Metrics) -> (L: Sheet_Layout) {
	L = sheet_layout_pass(in_, m, mm, 0)
	if !L.shown || m.list_row_h <= 0 {return}
	for ri in 0 ..< L.n_rows {
		for k in 0 ..< L.rows[ri].n {
			p := L.rows[ri].parts[k]
			if p.kind != .List {continue}
			// The row as placed at scroll 0 (the pass shifted it by -scroll).
			over := (L.rows[ri].r.y + L.scroll + L.rows[ri].r.h) - (L.body.y + L.body.h)
			if over <= 0 {return}
			// Only when it helps: a list that would still end below the fold at
			// its fewest rows keeps what it asked for, and the body scrolls.
			cut := int(over / m.list_row_h + 0.999)
			if cut > p.vis - SHEET_LIST_MIN {return}
			return sheet_layout_pass(in_, m, mm, cut)
		}
	}
	return
}

@(private = "file")
@(optimization_mode = "favor_size")
sheet_layout_pass :: proc(in_: Sheet_In, m: Sheet_Metrics, mm: Metrics, list_cut: int) -> (L: Sheet_Layout) {
	W, H := in_.win.w, in_.win.h
	if W <= 0 || H <= 0 {return}
	L.shown = true
	L.narrow = W < m.narrow_w
	if L.narrow {
		// The smallest windows: the names of the sections need the room more than the margin.
		mg := m.narrow_margin
		seg := m.seg
		seg.size, seg.pad = .Body, m.seg.pad_min
		if seg_text_width(in_.sections[:min(len(in_.sections), SHEET_SECTIONS_MAX)], seg, mm) > W - 2 * mg - 3 * m.nav_pad_x - m.close {mg = sr(mg * 0.5)}
		L.sheet = srect(in_.win.x + mg, in_.win.y + mg, max(0, W - 2 * mg), max(0, H - 2 * mg))
	} else {
		w := min(m.w_max, W - 2 * m.margin)
		h := max(0, min(m.h_max, H - 2 * m.margin))
		L.sheet = srect(in_.win.x + (W - w) * 0.5, in_.win.y + (H - h) * 0.5, w, h)
	}
	S := L.sheet
	n_sec := min(len(in_.sections), SHEET_SECTIONS_MAX)
	L.n_nav = n_sec
	pad_x, pad_t, pad_b := m.pad_x, m.pad_t, m.pad_b
	if L.narrow {
		// The nav is a row of segments with the close button at its right end.
		L.nav = {S.x, S.y, S.w, sr(m.bar_h)}
		L.close = srect(S.x + S.w - m.nav_pad_x - m.close, S.y + (m.bar_h - m.close) * 0.5, m.close, m.close)
		avail := L.close.x - m.nav_pad_x - (S.x + m.nav_pad_x)
		sm := m.seg
		sm.size = .Body
		segh := sm.h + 2 * sm.track_pad
		L.nav_seg = seg_text_layout(S.x + m.nav_pad_x, S.y + (m.bar_h - segh) * 0.5, in_.sections[:n_sec], sm, mm, avail)
		for i in 0 ..< n_sec {L.nav_items[i] = L.nav_seg.cells[i]}
		L.body = {S.x, S.y + L.nav.h + 1, S.w, max(0, S.h - L.nav.h - 1)}
		pad_x, pad_t, pad_b = m.narrow_pad, m.narrow_pad, m.narrow_pad
	} else {
		L.nav = {S.x, S.y, sr(m.nav_w), S.h}
		L.title = srect(S.x + m.nav_pad_x + m.title_pad_x, S.y + m.nav_pad_y + m.title_pad_t, m.nav_w - 2 * (m.nav_pad_x + m.title_pad_x), m.title_h)
		ny := S.y + m.nav_pad_y + m.title_pad_t + m.title_h + m.title_pad_b
		for i in 0 ..< n_sec {
			L.nav_items[i] = srect(S.x + m.nav_pad_x, ny, m.nav_w - 2 * m.nav_pad_x, m.nav_row_h)
			ny += m.nav_row_h + m.nav_row_gap
		}
		L.body = {S.x + L.nav.w, S.y, S.w - L.nav.w, S.h}
		L.close = srect(L.body.x + L.body.w - m.close_in - m.close, S.y + m.close_in, m.close, m.close)
	}
	B := L.body
	iw := max(0, B.w - 2 * pad_x)
	x0 := B.x + pad_x

	// Place everything at scroll 0, then shift once the scroll is clamped.
	y := B.y + pad_t
	// The heading stops short of the close button, which does not scroll.
	head_w := min(iw, L.close.x - 8 - x0) if !L.narrow else iw
	L.heading = srect(x0, y, max(0, head_w), m.head_h)
	if in_.crumb != "" {
		L.crumb = srect(x0, y, min(measure(mm, in_.crumb, .Heading), head_w), m.head_h)
	}
	y += m.head_h
	if in_.sub != "" {
		L.sub = srect(x0, y + m.sub_gap, iw, m.sub_h)
		y += m.sub_gap + m.sub_h
	}
	y += m.rows_gap

	// A list or a box taller than the viewport could never be shown whole, so it
	// is cut to what one screen holds beside its label.
	tall_max := max(m.list_row_h, B.h - pad_t - pad_b - 2 * m.row_pad - m.label_h - m.line_gap)
	n_rows := min(len(in_.rows), SHEET_ROWS_MAX)
	L.n_rows = n_rows
	for ri in 0 ..< n_rows {
		rin := in_.rows[ri]
		for k in 0 ..< min(rin.n, SHEET_PARTS_MAX) {
			p := &rin.parts[k]
			if p.kind == .List {
				p.vis = max(1, min(p.vis, SHEET_LIST_MAX, int(tall_max / m.list_row_h)))
				p.vis = max(min(p.vis, SHEET_LIST_MIN), p.vis - list_cut)
			}
			if p.kind == .Box {p.h = min(p.h, tall_max)}
		}
		row := &L.rows[ri]
		np := min(rin.n, SHEET_PARTS_MAX)
		row.n = np
		pw: [SHEET_PARTS_MAX]f32
		ph: [SHEET_PARTS_MAX]f32
		full := false
		ctl_w := f32(0)
		ctl_h := f32(0)
		for k in 0 ..< np {
			p := rin.parts[k]
			pw[k] = sheet_part_width(p, m, mm, iw)
			ph[k] = sheet_part_height(p, m)
			if p.full {full = true}
			ctl_w += pw[k] + (m.part_gap if k > 0 else 0)
			ctl_h = max(ctl_h, ph[k])
		}
		row.stacked = full || (np > 0 && m.label_min + m.col_gap + ctl_w > iw)
		lw := iw if row.stacked || np == 0 else iw - ctl_w - m.col_gap
		// The description, wrapped to the label column.
		lines: [8]Question_Line
		total := question_wrap(rin.desc, lw, mm, .Caption, lines[:]) if rin.desc != "" else 0
		nd := min(total, SHEET_DESC_LINES)
		row.n_desc = nd
		for k in 0 ..< nd {row.lines[k] = lines[k]}
		if total > nd && nd > 0 {
			row.cut = true
			row.lines[nd - 1].hi = len(rin.desc)
		}
		tb := (m.label_h if rin.label != "" else 0) + f32(nd) * m.desc_h
		top := y + m.row_pad
		content := f32(0)
		if row.stacked {
			// Label block, then the controls in lines, left-aligned, wrapping.
			ty := top
			if rin.label != "" {row.label = srect(x0, ty, lw, m.label_h); ty += m.label_h}
			for k in 0 ..< nd {row.desc[k] = srect(x0, ty, lw, m.desc_h); ty += m.desc_h}
			cy := ty + (m.line_gap if tb > 0 && np > 0 else 0)
			cx := x0
			line_h := f32(0)
			for k in 0 ..< np {
				if cx > x0 && cx + pw[k] > x0 + iw {
					cy += line_h + m.line_gap
					cx = x0
					line_h = 0
				}
				sheet_place_part(&row.parts[k], rin.parts[k], cx, cy, pw[k], ph[k], m, mm)
				cx += pw[k] + m.part_gap
				line_h = max(line_h, ph[k])
			}
			content = (cy + line_h) - top if np > 0 else tb
		} else {
			content = max(tb, ctl_h)
			ty := top + (content - tb) * 0.5
			if rin.label != "" {row.label = srect(x0, ty, lw, m.label_h); ty += m.label_h}
			for k in 0 ..< nd {row.desc[k] = srect(x0, ty, lw, m.desc_h); ty += m.desc_h}
			// Right-aligned, in order, each centered on the row.
			cx := x0 + iw - ctl_w
			for k in 0 ..< np {
				sheet_place_part(&row.parts[k], rin.parts[k], cx, top + (content - ph[k]) * 0.5, pw[k], ph[k], m, mm)
				cx += pw[k] + m.part_gap
			}
		}
		row.r = srect(x0, y, iw, content + 2 * m.row_pad)
		y = row.r.y + row.r.h
		if ri < n_rows - 1 {
			row.rule = {x0, y, sr(iw), 1}
			y += 1
		}
	}
	L.content_h = (y + pad_b) - B.y
	L.max_scroll = max(0, L.content_h - B.h)
	L.scroll = sr(clamp(in_.scroll, 0, L.max_scroll))
	dy := -L.scroll

	inside :: proc(B, r: Rect) -> bool {return r.h > 0 && r.y >= B.y && r.y + r.h <= B.y + B.h}
	// In the wide sheet the close button sits over the body's top right and does
	// not scroll: a label or a control that scrolls under it is not shown (it
	// would be drawn under the x, and a press there is the x's).
	keep := Rect{}
	if !L.narrow {keep = {L.close.x - 4, L.close.y - 4, L.close.w + 8, L.close.h + 8}}
	shown :: proc(B, keep, r: Rect) -> bool {
		if !inside(B, r) {return false}
		if keep.w <= 0 {return true}
		return !(r.x < keep.x + keep.w && r.x + r.w > keep.x && r.y < keep.y + keep.h && r.y + r.h > keep.y)
	}
	shift :: proc(r: ^Rect, dy: f32) {r.y += dy}
	shift(&L.heading, dy)
	shift(&L.crumb, dy)
	shift(&L.sub, dy)
	L.heading_in = inside(B, L.heading)
	L.sub_in = in_.sub != "" && shown(B, keep, L.sub)
	for ri in 0 ..< n_rows {
		row := &L.rows[ri]
		shift(&row.r, dy)
		shift(&row.label, dy)
		shift(&row.rule, dy)
		row.label_in = in_.rows[ri].label != "" && shown(B, keep, row.label)
		row.rule_in = inside(B, row.rule)
		for k in 0 ..< row.n_desc {
			shift(&row.desc[k], dy)
			row.desc_in[k] = shown(B, keep, row.desc[k])
		}
		for k in 0 ..< row.n {
			p := &row.parts[k]
			shift(&p.r, dy)
			shift(&p.seg.track, dy)
			for c in 0 ..< p.seg.n {shift(&p.seg.cells[c], dy)}
			shift(&p.sw.hit, dy)
			shift(&p.sw.track, dy)
			shift(&p.sw.knob, dy)
			shift(&p.st.box, dy)
			shift(&p.st.minus, dy)
			shift(&p.st.value, dy)
			shift(&p.st.plus, dy)
			shift(&p.sel.box, dy)
			shift(&p.sel.label, dy)
			shift(&p.sel.chevron, dy)
			for c in 0 ..< p.n_items {shift(&p.items[c], dy)}
			p.inside = shown(B, keep, p.r)
		}
	}
	if L.max_scroll > 0 {
		L.bar_on = true
		L.track = srect(B.x + B.w - m.bar_in - m.bar_w, B.y + m.bar_in, m.bar_w, B.h - 2 * m.bar_in)
		th := max(m.bar_min, L.track.h * B.h / L.content_h)
		th = min(th, L.track.h)
		ty := L.track.y + (L.track.h - th) * (L.scroll / L.max_scroll)
		L.thumb = srect(L.track.x, ty, m.bar_w, th)
	}
	return
}

@(private = "file")
@(optimization_mode = "favor_size")
sheet_place_part :: proc(p: ^Sheet_Part, pin: Sheet_Part_In, x, y, w, h: f32, m: Sheet_Metrics, mm: Metrics) {
	p.kind = pin.kind
	p.r = srect(x, y, w, h)
	#partial switch pin.kind {
	case .Switch:
		p.sw = switch_layout(x, y, pin.on, m.sw)
		p.r = p.sw.hit
	case .Segments:
		p.seg = seg_text_layout(x, y, pin.labels, m.seg, mm)
		p.r = p.seg.track
	case .Stepper:
		p.st = stepper_layout(x, y, m.step_btn_w, w - 2 * m.step_btn_w, h)
		p.r = p.st.box
	case .Select:
		p.sel = select_layout(x, y, w, h, m.select_pad_l, m.select_pad_r, m.chev)
		p.r = p.sel.box
	case .List:
		vis := max(1, min(pin.vis, SHEET_LIST_MAX))
		p.vis = vis
		p.first = clamp(pin.first, 0, max(0, pin.rows - vis))
		p.n_items = min(vis, max(0, pin.rows - p.first))
		for i in 0 ..< p.n_items {p.items[i] = srect(x, y + f32(i) * m.list_row_h, w, m.list_row_h)}
	}
}

// What a point is over. Part hits only reach a part that is wholly inside the
// viewport (`inside`), so what is clickable is exactly what is drawn.
Sheet_Hit_Kind :: enum u8 {
	None, // outside the sheet: the scrim
	Sheet, // the sheet's own background: eaten
	Close,
	Nav, // `index` is the section
	Crumb,
	Thumb,
	Track, // the scrollbar's lane outside the thumb
	Part, // `row`, `part`, and `cell` (a segment, a stepper's 0 − / 1 value / 2 +, a list item; -1 elsewhere)
}

Sheet_Hit :: struct {
	kind:  Sheet_Hit_Kind,
	index: int,
	row:   int,
	part:  int,
	cell:  int,
}

@(optimization_mode = "favor_size")
sheet_hit :: proc(L: Sheet_Layout, x, y: f32) -> (h: Sheet_Hit) {
	h.index, h.row, h.part, h.cell = -1, -1, -1, -1
	if !L.shown || !rect_hit(L.sheet, x, y) {return}
	h.kind = .Sheet
	if rect_hit(L.close, x, y) {h.kind = .Close;return}
	if L.narrow {
		if c := seg_text_hit(L.nav_seg, x, y); c >= 0 {h.kind, h.index = .Nav, c;return}
	} else {
		for i in 0 ..< L.n_nav {if rect_hit(L.nav_items[i], x, y) {h.kind, h.index = .Nav, i;return}}
	}
	if !rect_hit(L.body, x, y) {return}
	if L.bar_on && rect_hit(L.track, x, y) {
		h.kind = .Thumb if rect_hit(L.thumb, x, y) else .Track
		return
	}
	if L.crumb.w > 0 && L.heading_in && rect_hit(L.crumb, x, y) {h.kind = .Crumb;return}
	for ri in 0 ..< L.n_rows {
		row := L.rows[ri]
		for k in 0 ..< row.n {
			p := row.parts[k]
			if !p.inside || !rect_hit(p.r, x, y) {continue}
			h.kind, h.row, h.part = .Part, ri, k
			#partial switch p.kind {
			case .Segments:
				h.cell = seg_text_hit(p.seg, x, y)
			case .Stepper:
				if rect_hit(p.st.minus, x, y) {h.cell = 0} else if rect_hit(p.st.plus, x, y) {h.cell = 2} else {h.cell = 1}
			case .List:
				for c in 0 ..< p.n_items {if rect_hit(p.items[c], x, y) {h.cell = c}}
			}
			return
		}
	}
	return
}
