// Layer: ui -- the title-bar row: app mark, File / Edit / View
// (or their ☰), the raised-card tabs, the "+N" overflow, +, the drag area, the
// search button and the three caption buttons. Hearth batch 3.
//
// ONE PRODUCER FOR THE WHOLE ROW, and that is the point of this file. The row used
// to be three geometries that met at a boundary nobody owned: the tab rail
// (`tabs_layout`), the menu bar's titles (`menu_title_rect`) and the window's
// non-client hit-test (`window_nc_hit`, which only knew one x -- `tabs_right` --
// left of which everything was client). Merging the menus into the tab row makes
// that boundary a set of holes: the gaps between tabs, the mark and the divider
// are drag area (HTCAPTION) while the controls between them are not. Three
// producers would have to agree about every hole; one cannot disagree with
// itself. The draw, the client hit-test, the hover, the cursor, the platform's
// WM_NCHITTEST (through the rects `title_controls` publishes) and the driver's
// `layout` dump all read this.
//
// Pure arithmetic, like the rest of the package: widths come in as metrics already
// scaled to device pixels and the labels are measured through `Metrics.measure`.
// Every coordinate leaves this file on a whole pixel, so the rects the platform
// receives as integers are exactly the rects the draw fills.
package ui

// A box. Half-open: the pixel at x + w is outside.
Rect :: struct {
	x, y, w, h: f32,
}

@(optimization_mode = "favor_size")
rect_hit :: #force_no_inline proc(r: Rect, x, y: f32) -> bool {
	return x >= r.x && x < r.x + r.w && y >= r.y && y < r.y + r.h
}

Title_Mode :: enum u8 {
	Merged, // File / Edit / View share the row with the tabs (the default)
	Own_Row, // they sit in a 30 px row of their own below it
}

// The narrow rule, as data. The row is fitted with the first N steps
// of TITLE_GIVE_WAY taken, for the smallest N that fits -- so a step is taken only
// when every step before it was not enough.
//
// THE ORDER LIVES HERE AND NOWHERE ELSE. The owner has not answered open question
// S4 (do the tabs or the menus give way first?); the spec's default is "tabs
// first, menus last", and moving `.Menus` to the front of this array is the whole
// of switching to the other answer. narrowtest reads the array, not a copy of it.
Title_Step :: enum u8 {
	Tabs_Shrink, // 1. tabs shrink together from natural width toward the minimum
	Tabs_Overflow, // 2. tabs past the space go behind "+N" (the active one stays)
	Search, // 3. the search button drops (Ctrl+P, View > Search commands remain)
	Menus, // 4. File / Edit / View fold into one ☰ (merged mode only)
	Plus, // 5. + drops (Ctrl+N, File > New tab remain)
	Mark, // 6. the app mark drops, and the drag minimum falls to its floor
	Divider, // 7. (not in the spec) the 1 px divider and its margins, see below
}

// Step 7 is ours. At the 360 px floor the spec's own row -- ☰, a 96 px tab, "+N",
// a 24 px drag area, the captions -- needs about 360 px with a one-digit count and
// more with two, so a "+12" would push the only tab out. The divider between ☰
// and the tabs is the one decorative thing left; dropping it last keeps the active
// tab on screen at the floor.
TITLE_GIVE_WAY := [?]Title_Step{.Tabs_Shrink, .Tabs_Overflow, .Search, .Menus, .Plus, .Mark, .Divider}
#assert(len(TITLE_GIVE_WAY) == len(Title_Step))

// The row's sizes, in DEVICE pixels (the caller scales the spec's the design values).
Title_Metrics :: struct {
	row_h:          f32, // 40: the title-bar row
	menu_row_h:     f32, // 30: the own menu row (Own_Row mode only)
	pad_l:          f32, // 12: before the mark
	mark:           f32, // 16: the app mark's box
	mark_gap:       f32, // 6: after the mark
	title_h:        f32, // 26: a menu title's box
	title_pad:      f32, // 8: inside a title, each side
	own_pad:        f32, // 8: the own menu row's left padding
	menu_btn:       f32, // 28: the ☰ button, square
	div_ml, div_mr: f32, // 6, 10: the divider's margins
	div_w, div_h:   f32, // hairline x 16
	tab_h:          f32, // 30
	tab_min:        f32, // 96
	tab_max:        f32, // 280
	tab_gap:        f32, // 4
	tab:            Tab_Metrics, // a tab's inside (tab_layout)
	over_h:         f32, // 26: the "+N" button
	over_pad:       f32, // 6: inside it, each side
	over_chev:      f32, // 12: its chevron
	over_chev_gap:  f32, // 2: between the count and the chevron
	plus:           f32, // 28: the + button, square
	plus_ml:        f32, // 2: its left margin
	drag_min:       f32, // 40: the drag area never goes below this ...
	drag_min_floor: f32, // 24: ... until the mark drops (step 6)
	search_w:       f32, // 32
	search_h:       f32, // 28
	search_mr:      f32, // 4: between it and the caption buttons
	cap_w:          f32, // 46 at 96 DPI, AS THE PLATFORM COMPUTES IT (it hit-tests them itself)
}

// What the row is fitted from.
Title_In :: struct {
	width:  f32,
	mode:   Title_Mode,
	titles: []string, // the menu titles, in order ("File", "Edit", ...)
	tabs:   []string, // each live tab's label, in display order
	active: int, // index into `tabs` of the active tab, or -1
	hold:   Title_Hold,
}

// Tabs are being closed one after another with the mouse, so the row keeps the widths it
// had: the next tab takes the place AND the width of the closed one, and its x comes to
// lie under the pointer. Nothing is held when `ws` is empty.
Title_Hold :: struct {
	ws:    []f32, // the widths of the first shown tabs
	taken: bit_set[Title_Step], // the steps the row had taken: they move the first tab
}

// One tab the row shows: its card, and the card's inside.
Title_Tab :: struct {
	index: int, // into Title_In.tabs
	card:  Rect,
	parts: Tab_Parts,
}

// Every tab the row can show at once. Past this the rest go behind "+N" like any
// other overflow -- a bounded layout that SAYS it was bounded (the count), not one
// that silently stops (the project notes, Shape A). The platform's control table is sized
// from it.
TITLE_TABS_MAX :: 96
// The menu titles the row can hold.
TITLE_MENUS_MAX :: 8
// Every HTCLIENT rect the row can publish: each title, each tab, ☰, "+N", +,
// search, and the own menu row's strip.
TITLE_CONTROLS_MAX :: TITLE_TABS_MAX + TITLE_MENUS_MAX + 8

Title_Layout :: struct {
	mode:          Title_Mode,
	width:         f32,
	row:           Rect, // the 40 px row
	menu_row:      Rect, // the own menu row (h = 0 in Merged mode)
	height:        f32, // the whole title area: row + menu row
	mark:          Rect,
	mark_on:       bool,
	titles:        [TITLE_MENUS_MAX]Rect, // in the row (Merged) or the menu row (Own_Row)
	title_tx:      [TITLE_MENUS_MAX]f32, // each title's label origin
	n_titles:      int,
	titles_on:     bool, // false when folded into ☰
	menu_btn:      Rect, // ☰
	menu_btn_on:   bool,
	divider:       Rect,
	divider_on:    bool,
	tabs:          []Title_Tab, // the tabs SHOWN, left to right
	hidden:        int, // tabs behind "+N"
	over:          Rect, // "+N ▾"
	over_tx:       f32, // the count's origin
	over_chev:     Rect, // the chevron's box (the count is "+hidden", drawn at over_tx)
	over_on:       bool,
	plus:          Rect,
	plus_on:       bool,
	drag:          Rect, // the drag area in the row
	menu_row_drag: Rect, // the empty right part of the own menu row (h = 0 in Merged)
	search:        Rect,
	search_on:     bool,
	caps:          [3]Rect, // minimize, maximize, close
	taken:         bit_set[Title_Step], // the narrow-rule steps the fit needed
	fits:          bool, // false: even with every step taken the row does not hold its minimum
}

// Round to a whole pixel, half away from zero, as the rest of the chrome does.
@(private = "file")
px :: proc(v: f32) -> f32 {
	return f32(int(v + 0.5)) if v >= 0 else -f32(int(-v + 0.5))
}

// "+N" into the layout's own buffer.
@(private = "file")
over_text :: proc(buf: ^[12]u8, n: int) -> string {
	tmp: [10]u8
	k := 0
	v := max(n, 0)
	for {
		tmp[k] = u8('0' + v % 10)
		k += 1
		v /= 10
		if v == 0 || k == len(tmp) {break}
	}
	buf[0] = '+'
	for i in 0 ..< k {buf[1 + i] = tmp[k - 1 - i]}
	return string(buf[:1 + k])
}

// The natural width of every tab, measured and clamped, into `out`.
@(private = "file")
tab_naturals :: proc(labels: []string, m: Title_Metrics, mm: Metrics, out: []f32) {
	for l, i in labels {
		if i >= len(out) {break}
		out[i] = tab_natural_w(measure(mm, l, .Body), m.tab, m.tab_min, m.tab_max)
	}
}

// Fit `ws` (natural widths, in place) into `avail` with `gap` between them:
// the widest shrink first, to a common cap, never below `lo`. Whole pixels.
// Returns false when even every tab at `lo` does not fit.
@(private = "file")
shrink_fit :: proc(ws: []f32, avail, gap, lo: f32) -> bool {
	n := len(ws)
	if n == 0 {return true}
	need := f32(0)
	for w in ws {need += w}
	need += gap * f32(n - 1)
	if need <= avail {return true}
	floor_need := lo * f32(n) + gap * f32(n - 1)
	if floor_need > avail {return false}
	// Water-fill: the largest cap c with sum(min(w, max(c, lo))) + gaps <= avail.
	// Bisection over a monotone sum; 40 rounds is far past a pixel.
	room := avail - gap * f32(n - 1)
	c_lo, c_hi := lo, f32(0)
	for w in ws {c_hi = max(c_hi, w)}
	for _ in 0 ..< 40 {
		c := (c_lo + c_hi) * 0.5
		s := f32(0)
		for w in ws {s += min(w, max(c, lo))}
		if s <= room {c_lo = c} else {c_hi = c}
	}
	for &w in ws {w = f32(int(min(w, max(c_lo, lo))))} // floor: never round over the room
	return true
}

// THE ONE PRODUCER. `tabs_buf` holds the shown tabs (its length bounds how many
// can be shown, on top of TITLE_TABS_MAX).
title_bar_layout :: proc(in_: Title_In, m: Title_Metrics, mm: Metrics, tabs_buf: []Title_Tab) -> (L: Title_Layout) {
	W := in_.width
	L.mode = in_.mode
	L.width = W
	L.row = {0, 0, W, m.row_h}
	if in_.mode == .Own_Row {L.menu_row = {0, m.row_h, W, m.menu_row_h}}
	L.height = m.row_h + L.menu_row.h

	// The caption buttons: fixed, from the right edge, at the platform's width.
	for i in 0 ..< 3 {
		L.caps[i] = {W - f32(3 - i) * m.cap_w, 0, m.cap_w, m.row_h}
	}
	caps_x := W - 3 * m.cap_w

	n_titles := min(len(in_.titles), TITLE_MENUS_MAX)
	title_w: [TITLE_MENUS_MAX]f32
	titles_sum := f32(0)
	for i in 0 ..< n_titles {
		title_w[i] = px(measure(mm, in_.titles[i], .Body) + 2 * m.title_pad)
		titles_sum += title_w[i]
	}

	n := len(in_.tabs)
	nat_all := make([]f32, n, context.temp_allocator)
	tab_naturals(in_.tabs, m, mm, nat_all)
	active := in_.active if in_.active >= 0 && in_.active < n else (0 if n > 0 else -1)

	// The count's width is sized for the LARGEST count this many tabs can produce,
	// so it does not change width (and shift + and the drag area) as tabs come and
	// go behind it.
	over_buf: [12]u8
	max_label := over_text(&over_buf, max(n - 1, 1))
	over_w := px(m.over_pad + measure(mm, max_label, .Body) + m.over_chev_gap + m.over_chev + m.over_pad)

	// The room for the tabs and the "+N", with these steps taken.
	tabs_room :: proc(in_: Title_In, m: Title_Metrics, taken: bit_set[Title_Step], W, caps_x, titles_sum: f32) -> f32 {
		x := m.pad_l // left of the tabs
		if .Mark not_in taken {x += m.mark + m.mark_gap}
		if in_.mode == .Merged {
			if .Menus in taken {x += m.menu_btn} else {x += titles_sum}
			if .Divider not_in taken {x += m.div_ml + m.div_w + m.div_mr} else {x += m.tab_gap}
		}
		right := caps_x
		if .Search not_in taken {right -= m.search_w + m.search_mr}
		drag_min := m.drag_min_floor if .Mark in taken else m.drag_min
		plus_w := f32(0) if .Plus in taken else m.plus_ml + m.plus
		return right - drag_min - x - plus_w
	}

	// One trial per number of steps taken, smallest first.
	Trial :: struct {
		taken:  bit_set[Title_Step],
		shown:  [dynamic]int, // tab indices shown, in display order
		widths: [dynamic]f32,
		over:   bool,
		ok:     bool,
	}
	try :: proc(in_: Title_In, m: Title_Metrics, taken: bit_set[Title_Step], W, caps_x, titles_sum, over_w: f32, nat_all: []f32, active, cap_n: int) -> (t: Trial) {
		t.taken = taken
		t.shown = make([dynamic]int, 0, len(nat_all), context.temp_allocator)
		t.widths = make([dynamic]f32, 0, len(nat_all), context.temp_allocator)
		avail := tabs_room(in_, m, taken, W, caps_x, titles_sum)
		n := len(nat_all)
		if n == 0 {
			t.ok = avail >= 0
			return
		}
		fit_all := n <= cap_n
		if fit_all {
			ws := make([]f32, n, context.temp_allocator)
			copy(ws, nat_all)
			need := f32(0)
			for w in ws {need += w}
			need += m.tab_gap * f32(n - 1)
			if need > avail {
				fit_all = .Tabs_Shrink in taken && shrink_fit(ws, avail, m.tab_gap, m.tab_min)
			}
			if fit_all {
				for i in 0 ..< n {append(&t.shown, i);append(&t.widths, ws[i])}
				t.ok = true
				return
			}
		}
		if .Tabs_Overflow not_in taken {return}
		// Overflow: the most tabs that fit at the minimum beside the "+N".
		room := avail - (m.tab_gap + over_w)
		k := 0
		for k < n - 1 && k < cap_n && f32(k + 1) * m.tab_min + f32(k) * m.tab_gap <= room {k += 1}
		if k == 0 {return} // not even the active tab: the next step
		// The first k in display order -- and if the active tab is not among them,
		// the last shown slot shows it instead (spec: always visible).
		for i in 0 ..< k {append(&t.shown, i)}
		if active >= k {t.shown[k - 1] = active}
		ws := make([]f32, k, context.temp_allocator)
		for i, j in t.shown {ws[j] = nat_all[i]}
		if !shrink_fit(ws, room, m.tab_gap, m.tab_min) {return}
		for w in ws {append(&t.widths, w)}
		t.over = true
		t.ok = true
		return
	}

	// The held widths, and after them the tabs that a closed one made room for.
	try_hold :: proc(in_: Title_In, m: Title_Metrics, W, caps_x, titles_sum, over_w: f32, nat_all: []f32, active, cap_n: int) -> (t: Trial) {
		h := in_.hold
		n := len(nat_all)
		if len(h.ws) == 0 || len(h.ws) > min(n, cap_n) {return}
		avail := tabs_room(in_, m, h.taken, W, caps_x, titles_sum)
		t.taken = h.taken
		t.shown = make([dynamic]int, 0, n, context.temp_allocator)
		t.widths = make([dynamic]f32, 0, n, context.temp_allocator)
		used := -m.tab_gap
		for w, i in h.ws {
			append(&t.shown, i)
			append(&t.widths, w)
			used += m.tab_gap + w
		}
		for k := len(h.ws); k < min(n, cap_n); k += 1 {
			room := avail - used - m.tab_gap - (m.tab_gap + over_w if k + 1 < n else 0)
			if room < m.tab_min {break}
			append(&t.shown, k)
			append(&t.widths, min(nat_all[k], room))
			used += m.tab_gap + min(nat_all[k], room)
		}
		k := len(t.shown)
		t.over = k < n
		if active >= k {t.shown[k - 1] = active}
		t.ok = used + (m.tab_gap + over_w if t.over else 0) <= avail
		return
	}

	cap_n := min(TITLE_TABS_MAX, len(tabs_buf))
	steps := TITLE_GIVE_WAY
	best := try_hold(in_, m, W, caps_x, titles_sum, over_w, nat_all, active, cap_n)
	for level in 0 ..= len(steps) {
		if best.ok {break}
		taken: bit_set[Title_Step]
		for i in 0 ..< level {
			s := steps[i]
			// Own_Row has no menus in the row to fold and no divider to drop: those
			// steps are skipped, not taken (spec's last paragraph).
			if in_.mode == .Own_Row && (s == .Menus || s == .Divider) {continue}
			taken += {s}
		}
		best = try(in_, m, taken, W, caps_x, titles_sum, over_w, nat_all, active, cap_n)
	}
	L.taken = best.taken
	L.fits = best.ok
	if !best.ok && n > 0 {
		// Below the floor (the window manager enforces 360 x 240; a headless caller
		// can ask for less): every step taken, nothing fits. Show no tab rather than
		// one that runs under the caption buttons -- everything goes behind "+N".
		clear(&best.shown)
		clear(&best.widths)
		best.over = true
	}

	merged := in_.mode == .Merged
	taken := L.taken
	cy :: proc(row_y, row_h, h: f32) -> f32 {return row_y + px((row_h - h) * 0.5)}

	// --- place, left to right ---
	x := m.pad_l
	if .Mark not_in taken {
		L.mark = {x, cy(0, m.row_h, m.mark), m.mark, m.mark}
		L.mark_on = true
		x += m.mark + m.mark_gap
	}
	L.n_titles = n_titles
	if merged {
		if .Menus in taken {
			L.menu_btn = {x, cy(0, m.row_h, m.menu_btn), m.menu_btn, m.menu_btn}
			L.menu_btn_on = true
			x += m.menu_btn
		} else {
			L.titles_on = true
			for i in 0 ..< n_titles {
				L.titles[i] = {x, cy(0, m.row_h, m.title_h), title_w[i], m.title_h}
				L.title_tx[i] = x + m.title_pad
				x += title_w[i]
			}
		}
		if .Divider not_in taken {
			x += m.div_ml
			L.divider = {x, cy(0, m.row_h, m.div_h), m.div_w, m.div_h}
			L.divider_on = true
			x += m.div_w + m.div_mr
		} else {
			x += m.tab_gap
		}
	} else {
		// Own row: the menus have their own row and never fold.
		L.titles_on = true
		tx := m.own_pad
		for i in 0 ..< n_titles {
			L.titles[i] = {tx, cy(m.row_h, m.menu_row_h, m.title_h), title_w[i], m.title_h}
			L.title_tx[i] = tx + m.title_pad
			tx += title_w[i]
		}
		L.menu_row_drag = {tx, m.row_h, max(0, W - tx), m.menu_row_h}
	}

	shown := min(len(best.shown), len(tabs_buf))
	for j in 0 ..< shown {
		w := best.widths[j]
		card := Rect{x, cy(0, m.row_h, m.tab_h), w, m.tab_h}
		tabs_buf[j] = {
			index = best.shown[j],
			card  = card,
			parts = tab_layout(card, m.tab),
		}
		x += w + m.tab_gap
	}
	L.tabs = tabs_buf[:shown]
	L.hidden = n - shown
	if shown > 0 {x -= m.tab_gap}
	if best.over && L.hidden > 0 {
		if shown > 0 {x += m.tab_gap}
		L.over ={x, cy(0, m.row_h, m.over_h), over_w, m.over_h}
		L.over_tx = x + m.over_pad
		L.over_chev = {x + over_w - m.over_pad - m.over_chev, cy(0, m.row_h, m.over_chev), m.over_chev, m.over_chev}
		L.over_on = true
		x += over_w
	}
	if .Plus not_in taken {
		x += m.plus_ml
		L.plus = {x, cy(0, m.row_h, m.plus), m.plus, m.plus}
		L.plus_on = true
		x += m.plus
	}
	right := caps_x
	if .Search not_in taken {
		L.search = {caps_x - m.search_mr - m.search_w, cy(0, m.row_h, m.search_h), m.search_w, m.search_h}
		L.search_on = true
		right = L.search.x
	}
	L.drag = {x, 0, max(0, right - x), m.row_h}
	return
}

// Every HTCLIENT rect of the title area, into `out`; returns the count. What the
// platform's WM_NCHITTEST answers HTCLIENT for, and nothing else in the title area
// is. Everything the row does not list here is drag area (HTCAPTION) or a caption
// button -- the mark, the 12 px pad, the divider, the gaps between tabs, the strip
// above and below each card, and the drag area itself.
title_controls :: proc(L: Title_Layout, out: []Rect) -> int {
	k := 0
	put :: proc(out: []Rect, k: ^int, r: Rect) {
		if k^ < len(out) && r.w > 0 && r.h > 0 {out[k^] = r;k^ += 1}
	}
	if L.mode == .Merged {
		if L.titles_on {for i in 0 ..< L.n_titles {put(out, &k, L.titles[i])}}
		if L.menu_btn_on {put(out, &k, L.menu_btn)}
	} else if L.n_titles > 0 {
		// The own menu row is client from its left edge to the last title's right
		// edge, and drag area past it.
		last := L.titles[L.n_titles - 1]
		put(out, &k, {0, L.menu_row.y, last.x + last.w, L.menu_row.h})
	}
	for t in L.tabs {put(out, &k, t.card)}
	if L.over_on {put(out, &k, L.over)}
	if L.plus_on {put(out, &k, L.plus)}
	if L.search_on {put(out, &k, L.search)}
	return k
}

// What a point in the title area is, by the same rects. The client hit-test, the
// hover and the cursor ask this; it never re-derives a coordinate.
Title_Hit_Kind :: enum u8 {
	None, // outside the title area
	Caption, // the drag area, the mark, a gap: the window's, not ours
	Menu_Row, // the own menu row's client strip, but not on a title (does nothing)
	Title, // a menu title (index)
	Menu_Button, // ☰
	Tab, // a tab's card outside its close area (index into L.tabs)
	Tab_Close, // a tab's close area (index into L.tabs)
	Overflow,
	Plus,
	Search,
	Cap_Min,
	Cap_Max,
	Cap_Close,
}

Title_Hit :: struct {
	kind:  Title_Hit_Kind,
	index: int,
}

@(optimization_mode = "favor_size")
title_hit :: proc(L: Title_Layout, x, y: f32) -> Title_Hit {
	if y < 0 || y >= L.height || x < 0 || x >= L.width {return {}}
	for c, i in L.caps {
		if rect_hit(c, x, y) {return {Title_Hit_Kind(int(Title_Hit_Kind.Cap_Min) + i), -1}}
	}
	if L.titles_on {
		for i in 0 ..< L.n_titles {if rect_hit(L.titles[i], x, y) {return {.Title, i}}}
	}
	if L.menu_btn_on && rect_hit(L.menu_btn, x, y) {return {.Menu_Button, -1}}
	for t, i in L.tabs {
		if !rect_hit(t.card, x, y) {continue}
		if rect_hit(t.parts.close_hit, x, y) {return {.Tab_Close, i}}
		return {.Tab, i}
	}
	if L.over_on && rect_hit(L.over, x, y) {return {.Overflow, -1}}
	if L.plus_on && rect_hit(L.plus, x, y) {return {.Plus, -1}}
	if L.search_on && rect_hit(L.search, x, y) {return {.Search, -1}}
	if L.mode == .Own_Row && L.n_titles > 0 && y >= L.menu_row.y {
		last := L.titles[L.n_titles - 1]
		if x < last.x + last.w {return {.Menu_Row, -1}} // the menu row's client strip, off a title
	}
	return {.Caption, -1}
}
