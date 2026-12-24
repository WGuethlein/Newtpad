// Layer: program -- EVERY CONTROL ON THE SCREEN, once.
//
// A name, a place, what a click there does, and what it is called. Two readers: the test
// driver, which clicks a control by its name (drive.odin), and a screen reader, which is told
// what there is and can press it (a11y.odin). So each test that clicks a control also holds
// what a person who cannot see is told, and neither has a list of its own.
//
// Each rect is FROM THE PRODUCER that the frame hit-tests against (title_bar, find_card,
// menu_chain ...), and each word from the procedure that draws it or from its tooltip.
// Nothing here computes a place of its own. It costs nothing until somebody asks.
package main

import fmt "src:say"
import "core:strings"
import base "src:base"
import plat "src:platform"
import ui "src:ui"

Control :: struct {
	name:       string, // temp
	x, y, w, h: f32,
	effect:     string, // what a plain left click does, in the seam test's words
	cmd:        Command_Id, // the command that click dispatches, when it is one
	slot:       int, // the tab slot, column, row or index the click names; -1 if none
	label:      string, // temp; the visible text, where there is one
	enabled:    bool,
	// A palette row: what Palette_Confirm picks from it -- the command, or (the
	// tab switcher) the tab slot. So a click that lands on the NEIGHBORING row,
	// which also dispatches Palette_Confirm, is told apart by what it picked.
	pick_cmd:   Command_Id,
	pick_slot:  int,
	// A context-menu row (`ctxmenu.item[k]`): reported with its enabled, hover
	// (the pointer's row) and kbd (the keyboard cursor's) states always, and
	// `sep` for a rule -- spec's row shape.
	menu_row:   bool,
	sep:        bool,
	hover, kbd: bool,
	// --- for a screen reader; role .None is a control that it is not told of ---
	role:       plat.Uia_Role,
	is:         plat.Uia_Flags,
	words:      string, // what it is called
	help:       string, // the sentence beside it
	value:      string,
	chord:      string, // its key
	parent:     string, // the name of the part it is in; "": the window
	on:         Acts, // WHAT IT ACTS ON, and so which control it is (acts_on)
	pos, of:    int, // the third of twelve, also when the others are scrolled away
	dim:        bool, // drawn dimmed: a click does nothing now
	passive:    bool, // no control: a text, or the part that holds the others. Not the driver's
}

// WHAT A CONTROL ACTS ON IS WHICH CONTROL IT IS. A screen reader holds a control for as long as
// it likes and presses it later. The button on the same place, with the same words, can act on
// another tab or another row by then, and that is another control: the one it holds is gone.
//
// So the identity is the thing and never the place. A kind of thing for each kind of control;
// the switch in acts_on has no way past it, and tell() does not compile without one.
Thing :: enum u8 {
	Window, // nothing else than the window: New tab, a menu's title, a page of Settings
	Front, // the text in front: Find's buttons, the footer
	Replace, // ...and what is searched for and what comes in its place
	Hidden_Text, // one text of the lines that are hidden, in the text in front
	Tab, // a tab, in front or not
	Menu_Row, // a row of a menu, and what the menu was opened on
	Palette_Row,
	History_Row, // a step of the undo history as it is now
	Setting, // a setting, one of its values, a trusted computer, a font
	Notice, // the card
	Note, // a message of the text in front
	Question,
	Found, // a tab or a line in the list of all tabs
}

Acts :: struct {
	thing: Thing,
	told:  bool, // made by acts_on
	id:    u64,
}

@(private = "file")
mix_text :: proc(h: ^u64, s: string) {
	for b in transmute([]u8)s {h^ = (h^ ~ u64(b)) * 0x100000001b3}
	mix_id(h, u64(len(s))) // "ab" and "c" are not "a" and "bc"
}
@(private = "file")
mix_id :: proc(h: ^u64, v: u64) {
	h^ = (h^ ~ v) * 0x9E3779B97F4A7C15
	h^ ~= h^ >> 29
}

// THE ONE PROCEDURE that makes an identity. `which` is a number that stays with the thing (a
// command, a tab's gen); `text` is its content, where a number would only be its place in a
// list: two rows of a list never differ in the number alone.
@(optimization_mode = "favor_size")
acts_on :: proc(app: ^App, thing: Thing, which: u64 = 0, text := "") -> (a: Acts) {
	h := u64(0xcbf29ce484222325)
	mix_id(&h, u64(thing))
	mix_id(&h, which)
	mix_text(&h, text)
	doc := app_active(app)
	front := doc.gen if doc != nil else 0
	switch thing {
	case .Window, .Setting:
	case .Tab, .Found: // `which`: its gen
	case .Front, .Hidden_Text:
		mix_id(&h, front)
	case .Replace:
		mix_id(&h, front)
		if doc != nil {
			f := &doc.find
			mix_text(&h, string(f.query[:]))
			mix_text(&h, string(f.replace[:]))
			mix_id(&h, u64(f.case_sens) | u64(f.whole_word) << 1 | u64(f.regex) << 2 | u64(find_scope(app).on) << 3)
		}
	case .Menu_Row:
		mix_id(&h, front)
		m := &app.menu
		if m.ctx {
			// The tab, the text's state, the row, the column, the link that was clicked.
			// Its bytes: src/say prints no struct, and every menu would then be the same one.
			mix_text(&h, string((cast([^]u8)&m.target)[:size_of(m.target)]))
			if m.target.has_link {mix_text(&h, string(m.link_buf[:clamp(m.target.link_len, 0, len(m.link_buf))]))}
			if m.sel {mix_id(&h, u64(app.sheet.menu_ctl))}
		}
	case .Palette_Row:
		mix_id(&h, front)
		mix_id(&h, u64(app.palette.mode) | u64(app.palette.pick) << 8)
		mix_id(&h, app.palette.pick_gen)
	case .History_Row:
		mix_id(&h, front)
		if doc != nil {
			mix_id(&h, doc.revision)
			mix_id(&h, doc.offset_epoch)
			mix_id(&h, u64(doc_history_len(doc)) << 32 | u64(doc_history_current(doc)))
		}
	case .Notice:
		mix_id(&h, app.notice_serial)
	case .Note:
		mix_id(&h, front)
		if doc != nil {if run := save_run_of(doc); run != nil {mix_id(&h, u64(run.started._nsec))}}
	case .Question:
		if q := question_head(app); q != nil {mix_id(&h, u64(q.number))}
	}
	return {thing, true, h}
}

// The control says what it is, for a screen reader.
@(private = "file")
@(optimization_mode = "favor_size")
tell :: #force_no_inline proc(c: ^Control, role: plat.Uia_Role, words, parent: string, on: Acts, is := plat.Uia_Flags{}, help := "", value := "", chord := "") {
	c.role, c.words, c.parent, c.on, c.is, c.help, c.value, c.chord = role, words, parent, on, is, help, value, chord
}

// Which control it is, for a client: what it is (its name without the places in it) and what
// it acts on. The same control on another place is the same one.
@(optimization_mode = "favor_size")
control_id :: proc(c: ^Control) -> u64 {
	h := c.on.id
	place := false
	for b in transmute([]u8)c.name {
		if b == ']' {place = false}
		if !place {mix_id(&h, u64(b))}
		if b == '[' {place = true}
	}
	return h | CONTROL_ID
}
CONTROL_ID :: u64(1) << 63 // else the gen of a tab

// A tooltip's words without the key at their end, which a reader is told by itself.
@(private = "file")
no_chord :: proc(tip: string, cmd: Command_Id) -> string {
	if ch := command_chord(cmd); ch != "" {return strings.trim_suffix(tip, fmt.tprintf(" (%s)", ch))}
	return tip
}

@(private = "file")
if_flag :: proc(on: bool, f: plat.Uia_Flag) -> plat.Uia_Flags {return {f} if on else {}}

// `table_rows`: the grid's row budget (frame_doc_resync). `reader`: without the text and what
// lies in it (table cells, links, the panes), which a screen reader has another way to.
@(optimization_mode = "favor_size")
controls_all :: proc(rc: ^Render_Ctx, table_rows, drawn: int, reader := false) -> [dynamic]Control {
	out := make([dynamic]Control, context.temp_allocator)
	app, w, text := rc.app, rc.window, rc.text
	doc := app_active(app)
	if doc == nil {return out}
	W, H := f32(w.width), f32(w.height)
	px, char_w := rc.px, rc.char_w

	// The result is good until the next one is added.
	add :: proc(out: ^[dynamic]Control, name: string, x, y, ww, hh: f32, effect: string, cmd := Command_Id.None, slot := -1, label := "", enabled := true, pick_cmd := Command_Id.None, pick_slot := -1) -> ^Control {
		@(static) nowhere: Control // it has no place now: what is said of it goes nowhere
		if ww <= 0 || hh <= 0 {return &nowhere}
		append(out, Control{name = name, x = x, y = y, w = ww, h = hh, effect = effect, cmd = cmd, slot = slot, label = label, enabled = enabled, pick_cmd = pick_cmd, pick_slot = pick_slot})
		return &out[len(out) - 1]
	}
	// A text or a part that holds others: nothing that a click finds.
	part :: proc(out: ^[dynamic]Control, name: string, b: ui.Rect, role: plat.Uia_Role, words: string, on: Acts, parent := "") {
		if b.w <= 0 || b.h <= 0 {return}
		append(out, Control{name = name, x = b.x, y = b.y, w = b.w, h = b.h, effect = "none", slot = -1, pick_slot = -1, enabled = true, passive = true})
		tell(&out[len(out) - 1], role, words, parent, on)
	}

	// THE QUESTION DIALOG owns the window while it shows: its
	// card and buttons are the only things a click can reach (question_mouse
	// eats every other press), so they are the whole layout. From the dialog's
	// one producer, question_layout_for.
	if question_active(app) {
		QL, qv := question_layout_for(app, text, W, H)
		add(&out, "question.card", QL.card.x, QL.card.y, QL.card.w, QL.card.h, "eaten")
		q := acts_on(app, .Question)
		tell(&out[len(out) - 1], .Dialog, qv.title, "", q)
		part(&out, "question.text", QL.body, .Text, qv.body, q, "question.card")
		for k in 0 ..< QL.n {
			b := QL.buttons[k]
			add(&out, fmt.tprintf("question.button[%d]", k), b.x, b.y, b.w, b.h, "answer", slot = k, label = qv.labels[k])
			letter := strings.to_upper(fmt.tprintf("%v", qv.keys[k]), context.temp_allocator) if qv.keys[k] != 0 else ""
			tell(&out[len(out) - 1], .Button, qv.labels[k], "question.card", acts_on(app, .Question, u64(qv.answers[k]), qv.labels[k]), {.Press}, chord = fmt.tprintf("Alt+%s", letter) if qv.destructive[k] && letter != "" else letter)
		}
		return out
	}
	// The notice card: eaten, its close, its actions.
	if NL := notice_layout_for(app, text, W, H); NL.shown {
		tell(add(&out, "notice.card", NL.card.x, NL.card.y, NL.card.w, NL.card.h, "eaten"), .Group, app.notice, "", acts_on(app, .Notice))
		tell(add(&out, "notice.close", NL.close.x, NL.close.y, NL.close.w, NL.close.h, "eaten"), .Button, "Close", "notice.card", acts_on(app, .Notice), {.Press})
		for k in 0 ..< NL.n_acts {
			r := NL.acts[k]
			tell(add(&out, fmt.tprintf("notice.action[%d]", k), r.x, r.y, r.w, r.h, "command", cmd = app.notice_acts[k].cmd, label = app.notice_acts[k].label), .Button, app.notice_acts[k].label, "notice.card", acts_on(app, .Notice, u64(app.notice_acts[k].cmd), app.notice_acts[k].label), {.Press})
		}
	}
	// The row above a file that another program waits for (waited.odin): eaten, and its button.
	if WV := wait_row_view(app, doc, text, W); WV.shown {
		tell(add(&out, "wait", WV.row.x, WV.row.y, WV.row.w, WV.row.h, "eaten", label = WV.said), .Group, WV.words, "", acts_on(app, .Note, text = "wait"))
		tell(add(&out, "wait.button", WV.button.x, WV.button.y, WV.button.w, WV.button.h, "command", cmd = .Wait_Save_Close, label = WAIT_LABEL), .Button, WAIT_LABEL, "wait", acts_on(app, .Note, u64(Command_Id.Wait_Save_Close), WAIT_LABEL), {.Press})
	}
	// The tab's message rows (tab_note.odin): eaten, and their buttons.
	TV := tab_note_view(app, doc, text, W, H)
	for r in 0 ..< TV.n {
		R := &TV.rows[r]
		tell(add(&out, fmt.tprintf("tabnote[%d]", r), R.row.x, R.row.y, R.row.w, R.row.h, "eaten", label = TV.notes[r].text), .Group, TV.notes[r].text, "", acts_on(app, .Note, u64(TV.notes[r].kind)))
		for k in 0 ..< R.n_acts {
			b := R.acts[k]
			tell(add(&out, fmt.tprintf("tabnote[%d].action[%d]", r, k), b.x, b.y, b.w, b.h, "command", cmd = TV.notes[r].acts[k].cmd, label = TV.notes[r].acts[k].label), .Button, TV.notes[r].acts[k].label, fmt.tprintf("tabnote[%d]", r), acts_on(app, .Note, u64(TV.notes[r].kind) << 32 | u64(TV.notes[r].acts[k].cmd), TV.notes[r].acts[k].label), {.Press})
		}
	}
	// Runs of one probe answer along a vertical line, as rects [x0, x1).
	Probe :: proc(data: rawptr, x, y: f32) -> int
	probe_rows :: proc(out: ^[dynamic]Control, data: rawptr, p: Probe, x0, x1, ytop, ybot: f32) -> (runs: [dynamic][3]f32) {
		runs = make([dynamic][3]f32, context.temp_allocator) // y0, y1, idx
		cx := (x0 + x1) * 0.5
		cur, start := -1, ytop
		for y := ytop; y <= ybot; y += 1 {
			v := p(data, cx, y) if y < ybot else -1
			if v != cur {
				if cur >= 0 {append(&runs, [3]f32{start, y, f32(cur)})}
				cur, start = v, y
			}
		}
		return
	}

	// The caption buttons, probed from the window's own WM_NCHITTEST answer.
	bw := f32(plat.window_caption_btn_w(w))
	if !reader {
		hits := [3]string{"close", "max", "min"}
		codes := [3]int{plat.HT_CLOSE, plat.HT_MAXBUTTON, plat.HT_MINBUTTON}
		for k in 0 ..< 3 {
			cx := i32(W - bw * (f32(k) + 0.5))
			y0, y1 := f32(-1), f32(-1)
			for y := f32(0); y < TAB_STRIP_H * 2; y += 1 {
				if plat.window_nc_hit(w, cx, i32(y), w.maximized) != codes[k] {
					if y0 >= 0 {break}
					continue
				}
				if y0 < 0 {y0 = y}
				y1 = y + 1
			}
			if y0 < 0 {continue}
			// Only close is delivered; min and max are refused (platform
			// drive_press_allowed says why), so naming them is still useful --
			// the reply says so instead of the agent finding a blank spot.
			eff := "close_window" if k == 0 else "refused"
			add(&out, fmt.tprintf("caption.%s", hits[k]), W - bw * f32(k + 1), y0, bw, y1 - y0, eff)
		}
	}

	// The palette is modal: a click anywhere else only dismisses it, so while it
	// is up it is the whole table.
	if app.palette.active {
		l := palette_layout(app, W, H)
		// Every shown RESULT row, from the layout's own rects: `palette.row[k]`
		// with k the result index (headings, messages and help lines are not
		// rows). A command row in the unprefixed palette picks a command.
		for o in l.P.rows {
			if o.kind != .Item || o.i >= len(app.palette.disp) {continue}
			idx := app.palette.disp[o.i].res
			if idx < 0 || idx >= len(app.palette.results) {continue}
			r := app.palette.results[idx]
			label := ""
			pick_cmd := Command_Id.None
			pick_slot := -1
			#partial switch app.palette.mode {
			case .Commands:
				label, pick_cmd = command_table[r.cmd].title, r.cmd
			case .Tabs:
				if r.is_cmd {
					label, pick_cmd = command_table[r.cmd].title, r.cmd
				} else if r.slot >= 0 && r.slot < len(app.docs) && app.docs[r.slot] != nil {
					label, pick_slot = tab_label(app, app.docs[r.slot]), r.slot
				}
			case .Pick:
				if app.palette.pick == .Recent_Files && r.item >= 0 && r.item < len(app.palette.recent) {
					label = app.palette.recent[r.item]
				} else if app.palette.pick == .File_Type {
					label = "Detect from content" if r.item == PICK_DETECT else FILE_TYPES[File_Type(r.item)].name
				}
			case .Goto:
				label = fmt.tprintf("Go to line %s", string(app.palette.query[1:]))
			}
			c := add(&out, fmt.tprintf("palette.row[%d]", idx), o.r.x, o.r.y, o.r.w, o.r.h, "palette_pick", .Palette_Confirm, idx, label, pick_cmd = pick_cmd, pick_slot = pick_slot)
			pw := palette_row_words(app, r)
			// A command, a tab by its gen, or what the row says: a file with its folder, a type, a line.
			row := acts_on(app, .Palette_Row, text = fmt.tprintf("%s\n%s", pw.label, app.palette.recent[r.item] if app.palette.pick == .Recent_Files && r.item >= 0 && r.item < len(app.palette.recent) else ""))
			if pick_cmd != .None {row = acts_on(app, .Palette_Row, u64(pick_cmd))} else if pick_slot >= 0 {row = acts_on(app, .Palette_Row, app.docs[pick_slot].gen, "tab")}
			tell(c, .List_Item, pw.label, "palette.list", row, {.Press, .Choice} | if_flag(idx == app.palette.selected, .Chosen), pw.sub if pick_slot < 0 else "", chord = pw.hint) // of a tab only its name
			c.pos, c.of = idx + 1, len(app.palette.results)
		}
		// A list with no row says why.
		say := ""
		for d in app.palette.disp {if d.kind == .Message {say = palette_message(&app.palette, d.text)}}
		tell(add(&out, "palette.query", l.P.input.x, l.P.input.y, l.P.input.w, l.P.input.h, "palette_stays_open"), .Edit, palette_field_name(&app.palette), "palette", acts_on(app, .Window), {.Field}, help = say if say != "" else palette_hint_text(app), value = string(app.palette.query[:]))
		part(&out, "palette.list", {l.x0, l.P.input.y + l.P.input.h, l.w, max(l.h - l.P.input.h, 1)}, .List, palette_field_name(&app.palette), acts_on(app, .Window), "palette")
		tell(add(&out, "palette", l.x0, l.y0, l.w, l.h, "palette_stays_open"), .Group, palette_field_name(&app.palette), "", acts_on(app, .Window))
		return out
	}

	// An open dropdown (a bar menu, ☰'s root list or a context menu) and any
	// submenus open beside it: every panel and every row straight from
	// menu_chain, the one producer the draw, the hit-test and the hover read.
	// Rows are the row RECTS (inside the panel's padding, the lane excluded).
	if app.menu.open >= 0 || app.menu.ctx || app.menu.root {
		C := menu_chain(text, app, W, H)
		ctx := app.menu.ctx
		// Level 0 keeps its old names -- `ctxmenu.item[k]` (k the index into the
		// item slice, separators INCLUDED and reported `sep`, so an index means
		// the same row every time it opens) and `menu.item[k]` (command rows
		// only). A submenu at level n is `<root>.sub[n].item[k]`, indexed the
		// same way as its level-0 sibling.
		root := "ctxmenu" if ctx else "menu"
		for lv in 0 ..< C.n {
			L := C.L[lv]
			pre := root if lv == 0 else fmt.tprintf("%s.sub[%d]", root, lv)
			hover := menu_level_hover(app, lv)^
			kbd := menu_level_item(app, lv)^
			panel := pre if ctx || lv > 0 else "menu.dropdown"
			n_items, at := 0, 0
			for it in L.items {if menu_row_kind(it) == .Item {n_items += 1}}
			for r in L.rows {
				it := L.items[r.i]
				rr, _ := ui.menu_panel_row_rect(L.P, r.i)
				label := menu_row_label(app, it)
				if it.cmd == .None {
					if !ctx && lv == 0 {continue} // separators and labels pick nothing
					append(&out, Control{name = fmt.tprintf("%s.item[%d]", pre, r.i), x = rr.x, y = rr.y, w = rr.w, h = rr.h, effect = "menu_stays_open", slot = r.i, label = label, enabled = false, menu_row = true, sep = label == "", pick_slot = -1})
					if label != "" {
						search := menu_is_filter_dropdown(app) && menu_row_kind(it) == .Label && !it.note
						tell(&out[len(out) - 1], .Edit if search else .Text, "Search" if search else label, panel, acts_on(app, .Menu_Row, u64(menu_row_twin(app, L.items, r.i)) << 40, "" if search else label), value = string(app.menu.query[:app.menu.query_len]) if search else "")
						out[len(out) - 1].enabled = false
					}
					continue
				}
				en := item_enabled(app, it)
				eff := "submenu" if it.cmd == .Menu_Sub else "command"
				if !en {eff = "disabled"}
				append(&out, Control{name = fmt.tprintf("%s.item[%d]", pre, r.i), x = rr.x, y = rr.y, w = rr.w, h = rr.h, effect = eff, cmd = it.cmd, slot = r.i, label = label if label != "" else command_table[it.cmd].title, enabled = en, menu_row = true, hover = r.i == hover, kbd = r.i == kbd, pick_slot = -1})
				c := &out[len(out) - 1]
				is := plat.Uia_Flags{.Press}
				if it.cmd == .Menu_Sub {is |= {.Opens} | if_flag(lv < app.menu.depth && app.menu.subs[lv].parent == r.i, .Opened)}
				if it.checked != nil {is |= {.Toggle} | if_flag(it.checked(app, it), .On)}
				tell(c, .Menu_Item, c.label, panel, acts_on(app, .Menu_Row, u64(it.cmd) | u64(it.sub) << 32 | u64(menu_row_twin(app, L.items, r.i)) << 40, menu_row_raw(app, it)), is, chord = command_chord(it.cmd))
				if !en {c.help = menu_row_trailing(app, it) if menu_row_trailing(app, it) != c.chord else ""}
				if it.cross {c.help = HIDE_ROW_HELP}
				at = 0
				for x in L.items[:r.i + 1] {if menu_row_kind(x) == .Item {at += 1}}
				c.pos, c.of = at, n_items
			}
			if L.vbar.shown {add(&out, fmt.tprintf("%s.vbar", pre), L.vbar.lane.x, L.vbar.thumb_y, L.vbar.lane.w, L.vbar.thumb_h, "menu_stays_open")}
			title := "Menu"
			switch {
			case lv > 0:
				title = menu_row_label(app, C.L[lv - 1].items[app.menu.subs[lv - 1].parent])
			case !ctx && !app.menu.root:
				title = menus[app.menu.open].title
			case find_options_menu_open(app):
				title = TIP_OPTIONS
			case ctx && app.menu.sel:
				title = sheet_row_name(app, app.sheet.menu_ctl)
			}
			tell(add(&out, panel, L.x0, L.y0, L.w, L.h, "menu_stays_open"), .Menu, title, "", acts_on(app, .Menu_Row, text = title))
		}
	}
	// THE SETTINGS SHEET is modal: what is clickable is the
	// sheet's own controls (and a select's panel, above), from its one producer,
	// sheet_layout_for. Only controls the producer marks `inside` the body's
	// viewport are listed -- the same predicate the draw and the hit-test read.
	// `settings.row[k]` is row k (label = its label); `settings.ctl[k]` its
	// first control and `settings.ctl[k].part[j]` the others; a segmented
	// control's cells, a stepper's buttons and a list's rows come first, as
	// they are what a click on the control acts on.
	if sheet_is_open(app) {
		SL, sm := sheet_layout_for(app, text, W, H)
		for ri in 0 ..< SL.n_rows {
			row := SL.rows[ri]
			rin := &sm.rows[ri]
			for j in 0 ..< row.n {
				p := row.parts[j]
				if !p.inside {continue}
				ctl := sm.ctl[ri][j]
				base_name := fmt.tprintf("settings.ctl[%d]", ri) if j == 0 else fmt.tprintf("settings.ctl[%d].part[%d]", ri, j)
				lbl := fmt.tprintf("%v", ctl)
				pin := &rin.parts[j]
				own := pin.labels[0] if len(pin.labels) > 0 else "" // a button's words, or the value shown
				// The row's words too: "Remove" is another button when another computer is in its row.
				cid := acts_on(app, .Setting, u64(ctl), rin.label)
				#partial switch p.kind {
				case .Segments:
					for c in 0 ..< p.seg.n {
						r := p.seg.cells[c]
						add(&out, fmt.tprintf("%s.seg[%d]", base_name, c), r.x, r.y, r.w, r.h, "settings_set", slot = c, label = sm.rows[ri].parts[j].labels[c])
						tell(&out[len(out) - 1], .Radio, pin.labels[c], base_name, acts_on(app, .Setting, u64(ctl), pin.labels[c]), {.Press, .Choice} | if_flag(sm.sel[ri][j] == c, .Chosen))
					}
				case .Stepper:
					add(&out, fmt.tprintf("%s.minus", base_name), p.st.minus.x, p.st.minus.y, p.st.minus.w, p.st.minus.h, "settings_set", slot = 0, label = lbl, enabled = !sm.lo[ri][j])
					tell(&out[len(out) - 1], .Button, "Less", base_name, cid, {.Press})
					add(&out, fmt.tprintf("%s.plus", base_name), p.st.plus.x, p.st.plus.y, p.st.plus.w, p.st.plus.h, "settings_set", slot = 2, label = lbl, enabled = !sm.hi[ri][j])
					tell(&out[len(out) - 1], .Button, "More", base_name, cid, {.Press})
				case .List:
					for c in 0 ..< p.n_items {
						r := p.items[c]
						j2 := p.first + c
						name := font_choices[sm.fonts[j2]] if j2 >= 0 && j2 < len(sm.fonts) else ""
						add(&out, fmt.tprintf("%s.item[%d]", base_name, j2), r.x, r.y, r.w, r.h, "settings_set", slot = j2, label = name)
						tell(&out[len(out) - 1], .List_Item, name, base_name, acts_on(app, .Setting, u64(ctl), name), {.Press, .Choice} | if_flag(sm.sel[ri][j] == j2, .Chosen))
						out[len(out) - 1].pos, out[len(out) - 1].of = j2 + 1, len(sm.fonts)
					}
				}
				eff := "settings_set"
				#partial switch p.kind {
				case .Select:
					eff = "settings_select"
				case .Button, .Primary, .Link:
					eff = "settings_button"
				case .Field:
					eff = "settings_field"
				case .Box:
					eff = "eaten"
				}
				c := add(&out, base_name, p.r.x, p.r.y, p.r.w, p.r.h, eff, label = lbl)
				#partial switch p.kind {
				case .Switch:
					tell(c, .Check_Box, rin.label, "settings.sheet", cid, {.Press, .Toggle} | if_flag(pin.on, .On), rin.desc)
				case .Segments:
					tell(c, .Group, rin.label, "settings.sheet", cid, {}, rin.desc)
				case .Stepper:
					tell(c, .Spinner, rin.label, "settings.sheet", cid, {}, rin.desc, own)
				case .Select:
					tell(c, .Combo_Box, rin.label, "settings.sheet", cid, {.Press, .Opens} | if_flag(sheet_menu_open(app) && app.sheet.menu_ctl == ctl, .Opened), rin.desc, own)
				case .Button, .Primary, .Link:
					// Many rows have an "Open": the row's words say of what.
					tell(c, .Button, own if rin.label == "" || own == rin.label else fmt.tprintf("%s, %s", own, rin.label), "settings.sheet", acts_on(app, .Setting, u64(ctl), fmt.tprintf("%s\n%s", own, rin.label)), {.Press}, rin.desc)
				case .Field:
					tell(c, .Edit, SHEET_SEARCH_FONTS, "settings.sheet", cid, {.Field}, rin.desc, string(app.sheet.search[:]))
				case .List:
					tell(c, .List, rin.label, "settings.sheet", cid)
				}
			}
			if row.label_in {add(&out, fmt.tprintf("settings.row[%d]", ri), row.r.x, max(row.r.y, SL.body.y), row.r.w, min(row.r.y + row.r.h, SL.body.y + SL.body.h) - max(row.r.y, SL.body.y), "eaten", slot = ri, label = sm.rows[ri].label)}
			if row.n == 0 && row.label_in {tell(&out[len(out) - 1], .Text, fmt.tprintf("%s. %s", rin.label, rin.desc) if rin.desc != "" else rin.label, "settings.sheet", acts_on(app, .Setting, text = rin.label))}
		}
		add(&out, "settings.close", SL.close.x, SL.close.y, SL.close.w, SL.close.h, "close_settings")
		tell(&out[len(out) - 1], .Button, "Close", "settings.sheet", acts_on(app, .Window), {.Press})
		for i in 0 ..< SL.n_nav {
			r := SL.nav_items[i]
			add(&out, fmt.tprintf("settings.nav[%d]", i), r.x, r.y, r.w, r.h, "settings_section", slot = i, label = SHEET_SECTION_NAMES[i])
			tell(&out[len(out) - 1], .List_Item, SHEET_SECTION_NAMES[i], "settings.sections", acts_on(app, .Window, text = SHEET_SECTION_NAMES[i]), {.Press, .Choice} | if_flag(i == int(app.sheet.section), .Chosen))
		}
		if SL.n_nav > 0 {
			a, b := SL.nav_items[0], SL.nav_items[SL.n_nav - 1]
			part(&out, "settings.sections", {a.x, a.y, b.x + b.w - a.x, b.y + b.h - a.y}, .List, "Pages", acts_on(app, .Window), "settings.sheet")
		}
		if app.sheet.font && SL.heading_in {add(&out, "settings.crumb", SL.crumb.x, SL.crumb.y, SL.crumb.w, SL.crumb.h, "settings_section", label = "Appearance")
			tell(&out[len(out) - 1], .Button, "Back to Appearance", "settings.sheet", acts_on(app, .Window), {.Press})}
		if SL.bar_on {add(&out, "settings.thumb", SL.thumb.x, SL.thumb.y, SL.thumb.w, SL.thumb.h, "scroll")}
		add(&out, "settings.sheet", SL.sheet.x, SL.sheet.y, SL.sheet.w, SL.sheet.h, "eaten")
		tell(&out[len(out) - 1], .Dialog, "Settings", "", acts_on(app, .Window))
		add(&out, "settings.scrim", 0, 0, W, H, "close_settings")
		return out
	}
	// The history panel, rows probed through history_row_at.
	if app.history.open {
		History_Probe :: struct {
			app: ^App,
			W:   f32,
		}
		hp := History_Probe{app, W}
		hprobe :: proc(data: rawptr, x, y: f32) -> int {
			h := (^History_Probe)(data)
			return history_row_at(h.app, x, y, h.W)
		}
		hx0 := W - HISTORY_W - SCROLLBAR_W
		for run in probe_rows(&out, &hp, hprobe, hx0, W - SCROLLBAR_W, CONTENT_TOP + wait_row_h(doc), H) {
			add(&out, fmt.tprintf("history.row[%d]", int(run[2])), hx0, run[0], HISTORY_W, run[1] - run[0], "command", .History_Jump, int(run[2]))
			i := int(run[2])
			c := &out[len(out) - 1]
			tell(c, .List_Item, doc_history_label(doc, i), "history", acts_on(app, .History_Row, u64(i), doc_history_label(doc, i)), {.Press, .Choice} | if_flag(i == app.history.sel, .Chosen), "The text now" if i == doc_history_current(doc) else "")
			c.pos, c.of = i + 1, doc_history_len(doc)
		}
		part(&out, "history", {hx0, CONTENT_TOP + wait_row_h(doc), HISTORY_W, H - CONTENT_TOP - wait_row_h(doc)}, .List, "Undo history", acts_on(app, .Front))
	}

	// The title row: title_bar, the one layout tabs_draw,
	// tabs_hit_test, menu_hit_test and the platform's WM_NCHITTEST all read.
	// A tab is reported as two rects -- its card left of the close hit area,
	// and the close hit area -- at the CARD's height: the 5 px above and below
	// a card are drag area (HTCAPTION), not the tab.
	{
		B := title_bar(app, w, text, W)
		for v, i in B.views {
			label := tab_label(app, app.docs[v.slot])
			c, ch := v.card, v.parts.close_hit
			add(&out, fmt.tprintf("tab[%d].close", i), ch.x, ch.y, ch.w, ch.h, "close_tab", .None, v.slot, label)
			d := app.docs[v.slot]
			tell(&out[len(out) - 1], .Button, TIP_CLOSE_TAB, fmt.tprintf("tab[%d]", i), acts_on(app, .Tab, d.gen), {.Press}, chord = command_chord(.Tab_Close) if v.slot == app.active else "")
			add(&out, fmt.tprintf("tab[%d]", i), c.x, c.y, ch.x - c.x, c.h, "activate_tab", .None, v.slot, label)
			tell(&out[len(out) - 1], .Tab_Item, fmt.tprintf("%s, not saved", label) if doc_unsaved(d) else label, "tabs", acts_on(app, .Tab, d.gen), {.Press, .Choice} | if_flag(v.slot == app.active, .Chosen))
			out[len(out) - 1].pos, out[len(out) - 1].of = tab_place(app, v.slot)
		}
		part(&out, "tabs", {0, B.row.y, W, B.row.h}, .Tab, "Tabs", acts_on(app, .Window))
		if B.plus_on {tell(add(&out, "tabs.plus", B.plus.x, B.plus.y, B.plus.w, B.plus.h, "new_tab"), .Button, TIP_NEW_TAB, "", acts_on(app, .Window), {.Press}, chord = command_chord(.Tab_New))}
		if B.over_on {add(&out, "tabs.overflow", B.over.x, B.over.y, B.over.w, B.over.h, "palette_open", .None, B.hidden, fmt.tprintf("+%d", B.hidden))
			tell(&out[len(out) - 1], .Button, tip_more_tabs(B.hidden), "", acts_on(app, .Window), {.Press})}
		if B.search_on {add(&out, "titlebar.search", B.search.x, B.search.y, B.search.w, B.search.h, "palette_open")
			tell(&out[len(out) - 1], .Button, TIP_SEARCH, "", acts_on(app, .Window), {.Press}, chord = command_chord(.Palette_Open))}
		if B.menu_btn_on {add(&out, "titlebar.menu", B.menu_btn.x, B.menu_btn.y, B.menu_btn.w, B.menu_btn.h, "menu_toggle")
			tell(&out[len(out) - 1], .Button, "Menu", "", acts_on(app, .Window), {.Press, .Opens} | if_flag(app.menu.root, .Opened), chord = "Alt")}
		if B.titles_on {
			for i in 0 ..< B.n_titles {
				r := B.titles[i]
				add(&out, fmt.tprintf("menubar.%s", strings.to_lower(menus[i].title, context.temp_allocator)), r.x, r.y, r.w, r.h, "menu_open", .None, i, menus[i].title)
				tell(&out[len(out) - 1], .Menu_Item, menus[i].title, "menubar", acts_on(app, .Window, text = menus[i].title), {.Press, .Opens} | if_flag(app.menu.open == i && !app.menu.ctx, .Opened), chord = fmt.tprintf("Alt+%s", strings.to_upper(fmt.tprintf("%v", menus[i].mnemonic), context.temp_allocator)))
			}
			if B.n_titles > 0 {
				a, b := B.titles[0], B.titles[B.n_titles - 1]
				part(&out, "menubar", {a.x, a.y, b.x + b.w - a.x, a.h}, .Menu_Bar, "Menu", acts_on(app, .Window))
			}
		}
		// The drag area: the window's, so a driven press there is refused (the
		// driver never moves the window). Named so an agent finds it.
		if B.drag.w > 0 {add(&out, "titlebar.drag", B.drag.x, B.drag.y, B.drag.w, B.drag.h, "refused")}
	}

	if doc.kind != .Text {return out}

	// The find card: find_card, the producer the draw, the
	// press, the pointer and the obstruction read. The card's own box first (a
	// press anywhere in it is the card's), then each control.
	if doc.find.active {
		V := find_card(doc, text, W, find_env(app, doc))
		if V.shown {
			// "band": the filter bar, Find's shape while lines are filtered. Its
			// controls have the card's names, but for the switch.
			if V.bar {
				tell(add(&out, "band", V.card.x, V.card.y, V.card.w, V.card.h, "eaten", .None, -1, V.lines_text), .Group, "Lines in all tabs" if doc.find.all.on else "Only matching lines", "", acts_on(app, .Front))
			} else {
				tell(add(&out, "find.card", V.card.x, V.card.y, V.card.w, V.card.h, "eaten"), .Group, "Find", "", acts_on(app, .Front))
			}
			box := "band" if V.bar else "find.card"
			can := find_can_step(doc, V.env)
			menu_up := find_options_menu_open(app)
			add(&out, "find.field", V.field.x, V.field.y, V.field.w, V.field.h, "field", .None, 0, string(doc.find.query[:]))
			tell(&out[len(out) - 1], .Edit, find_field_name(doc, V, 0), box, acts_on(app, .Front), {.Field}, help = V.env.count, value = string(doc.find.query[:]))
			step := command_chord(.Find_Step_Next)
			c := add(&out, "find.prev", V.prev.x, V.prev.y, V.prev.w, V.prev.h, "command", .Find_Step_Prev)
			tell(c, .Button, TIP_PREVIOUS, box, acts_on(app, .Front), {.Press}, help = "" if can else find_step_tip(doc, V, false), chord = fmt.tprintf("Shift+%s", step) if step != "" else "")
			c.dim = !can
			c = add(&out, "find.next", V.next.x, V.next.y, V.next.w, V.next.h, "command", .Find_Step_Next)
			tell(c, .Button, TIP_NEXT, box, acts_on(app, .Front), {.Press}, help = "" if can else find_step_tip(doc, V, true), chord = step)
			c.dim = !can
			tell(add(&out, "find.options", V.options.x, V.options.y, V.options.w, V.options.h, "menu_ctx", .None, -1, "Options"), .Button, TIP_OPTIONS, box, acts_on(app, .Front), {.Press, .Opens} | if_flag(menu_up, .Opened))
			add(&out, "find.close", V.close.x, V.close.y, V.close.w, V.close.h, "command", .Find_Close, -1, V.end_label if V.bar else "Close")
			tell(&out[len(out) - 1], .Button, V.end_label if V.bar else "Close", box, acts_on(app, .Front), {.Press}, chord = command_chord(.Find_Close))
			for k in 0 ..< V.n_chips {
				ch := V.chips[k]
				add(&out, fmt.tprintf("find.chip[%d]", k), ch.box.x, ch.box.y, ch.box.w, ch.box.h, "menu_ctx", .None, k, V.chip_label[k])
				tell(&out[len(out) - 1], .Button, V.chip_label[k], box, acts_on(app, .Front, u64(V.chip_cmd[k]), V.chip_label[k]), {.Press, .Opens} | if_flag(menu_up, .Opened), TIP_OPTIONS)
				if ch.x.w > 0 {tell(add(&out, fmt.tprintf("find.chip[%d].x", k), ch.x.x, ch.x.y, ch.x.w, ch.x.h, "command", V.chip_cmd[k], k, V.chip_label[k]), .Button, fmt.tprintf("Turn off %s", V.chip_label[k]), fmt.tprintf("find.chip[%d]", k), acts_on(app, .Front, u64(V.chip_cmd[k]), V.chip_label[k]), {.Press}, chord = command_chord(V.chip_cmd[k]))}
			}
			for k in 0 ..< V.n_hides {
				ch := V.hides[k]
				add(&out, fmt.tprintf("hide[%d]", k), ch.box.x, ch.box.y, ch.box.w - ch.x.w, ch.box.h, "command", .Hide_Edit, k, doc.find.hide.texts[k])
				tell(&out[len(out) - 1], .Button, hide_label(doc.find.hide.texts[k]), box, acts_on(app, .Hidden_Text, text = doc.find.hide.texts[k]), {.Press}, help = TIP_HIDE)
				add(&out, fmt.tprintf("hide[%d].x", k), ch.x.x, ch.x.y, ch.x.w, ch.x.h, "command", .Hide_Remove, k, doc.find.hide.texts[k])
				tell(&out[len(out) - 1], .Button, fmt.tprintf("%s: %s", TIP_HIDE_X, hide_shown(doc.find.hide.texts[k])), box, acts_on(app, .Hidden_Text, text = doc.find.hide.texts[k]), {.Press})
			}
			if V.more.box.w > 0 {add(&out, "hide.more", V.more.box.x, V.more.box.y, V.more.box.w, V.more.box.h, "command", .Hide_List, -1, hide_more_label(len(doc.find.hide.texts) - V.n_hides))
				tell(&out[len(out) - 1], .Button, TIP_HIDE_MORE, box, acts_on(app, .Front), {.Press, .Opens} | if_flag(hide_list_open_now(app), .Opened))}
			if V.r_field.w > 0 {
				buf, _ := find_row_field(doc, 1)
				add(&out, "find.replace_field", V.r_field.x, V.r_field.y, V.r_field.w, V.r_field.h, "field", .None, 1, string(buf[:]))
				tell(&out[len(out) - 1], .Edit, find_field_name(doc, V, 1), box, acts_on(app, .Front, u64(V.hide_typed)), {.Field}, value = string(buf[:]))
			}
			acts := [2]Command_Id{.Hide_Confirm if V.hide_typed else .Find_Replace_One, .Find_Replace_All}
			names := [2]string{HIDE_BUTTON if V.hide_typed else "Replace", "Replace all"}
			if V.env.act != "" {acts[0], names[0] = .Find_Replace_All, V.env.act}
			for k in 0 ..< 2 {
				a := V.acts[k]
				if a.w > 0 {add(&out, fmt.tprintf("find.action[%d]", k), a.x, a.y, a.w, a.h, "command", acts[k], k, names[k])
					tell(&out[len(out) - 1], .Button, names[k], box, acts_on(app, .Replace, u64(acts[k]), string(doc.find.hide.buf[:]) if V.hide_typed else ""), {.Press}, chord = command_chord(acts[k]))
					if k == 0 && V.env.act != "" {out[len(out) - 1].dim = !V.env.ready}}
			}
			if V.link.w > 0 {add(&out, "find.link", V.link.x, V.link.y, V.link.w, V.link.h, "command", .Find_Toggle_Filter, -1, V.link_label)
				tell(&out[len(out) - 1], .Button, V.link_label, box, acts_on(app, .Front), {.Press}, chord = command_chord(.Find_Toggle_Filter))}
			if V.sw.w > 0 {add(&out, "band.switch", V.sw.x, V.sw.y, V.sw.w, V.sw.h, "command", .Filter_Context_Toggle, -1, FIND_BAR_SWITCH[1 if V.sw_short else 0])
				tell(&out[len(out) - 1], .Check_Box, FIND_BAR_SWITCH[0], box, acts_on(app, .Front), {.Press, .Toggle} | if_flag(doc.find.show_context, .On), chord = command_chord(.Filter_Context_Toggle))}
			if V.show.w > 0 {add(&out, "band.show_text", V.show.x, V.show.y, V.show.w, V.show.h, "command", .Show_As_Text, -1, FIND_BAR_AS_TEXT)
				tell(&out[len(out) - 1], .Button, FIND_BAR_AS_TEXT, box, acts_on(app, .Front), {.Press})}
			part(&out, "find.count", V.count, .Text, V.env.count, acts_on(app, .Front), box)
			if V.bar {part(&out, "find.lines", V.lines, .Text, V.lines_full, acts_on(app, .Front), box)}
		}
	}

	// The list of all tabs, from all_layout. A row's number is its place in the whole list.
	if doc.find.all.on {
		L := all_layout(app, doc, W, H, px, char_w)
		tell(add(&out, "alltabs", L.area.x, L.area.y, L.area.w, L.area.h, "eaten"), .List, "Lines in all tabs", "", acts_on(app, .Front), help = filter_empty_text(doc))
		if L.bar.shown && !reader {add(&out, "alltabs.vbar", L.bar.lane.x, L.bar.thumb_lo, L.bar.lane.w, L.bar.thumb_len, "scroll")}
		for s in L.rows {
			d := L.segs[s.seg].d
			which := d.gen << 1 | u64(s.head)
			id := acts_on(app, .Found, which, "" if s.head else fmt.tprintf("%d %d %d", d.offset_epoch, s.r.line_start, int(s.r.kind)))
			words := all_row_words(app, doc, text, &L, s)
			bot := L.area.y + L.area.h // the last row can be cut
			c := add(&out, fmt.tprintf("alltabs.row[%d]", s.i), s.box.x, s.box.y, s.box.w, min(s.box.h, bot - s.box.y), "list_row", slot = s.i, label = words)
			tell(c, .List_Item, words, "alltabs", id, {.Press, .Choice} | if_flag(s.at, .Chosen) | if_flag(s.head, .Opens) | if_flag(s.head && !L.segs[s.seg].folded, .Opened), help = "" if s.head else "Enter goes to the line")
			c.pos, c.of = s.i + 1, L.total
			if s.check.w > 0 {
				tell(add(&out, fmt.tprintf("alltabs.row[%d].check", s.i), s.check.x, s.check.y, s.check.w, min(s.check.h, bot - s.check.y), "list_check", slot = s.i), .Check_Box, fmt.tprintf("Replace here. %s", words), fmt.tprintf("alltabs.row[%d]", s.i), id, {.Press, .Toggle} | if_flag(s.mark != .Off, .On), chord = "Space")
			}
		}
	}

	// The footer: doc_footer_layout, the producer the draw and the click read.
	// Cells in screen order, left to right; a cell's rect is its HIT rect (the
	// footer's full height). A switch reports each segment as its own entry.
	{
		F := doc_footer_layout(app, doc, text, W, H)
		for c, k in footer_cells_by_x(&F) {
			r := c.o.hit
			tip := no_chord(footer_cell_tip(c), footer_tip_cmd(c.kind))
			if c.nseg > 0 {
				for s in 0 ..< c.o.nseg {
					sr := c.o.segs[s]
					add(&out, fmt.tprintf("status.cell[%d].seg[%d]", k, s), sr.x, r.y, sr.w, r.h, "switch", .None, s, c.segs[s])
					tell(&out[len(out) - 1], .Radio, c.segs[s], fmt.tprintf("status.cell[%d]", k), acts_on(app, .Front, u64(c.kind), c.segs[s]), {.Press, .Choice} | if_flag(s == c.seg_on, .Chosen))
				}
				part(&out, fmt.tprintf("status.cell[%d]", k), r, .Group, tip, acts_on(app, .Front, u64(c.kind)), "status")
				continue
			}
			kind := "flyout" if c.flyout else ("command" if c.cmd != .None else "none")
			add(&out, fmt.tprintf("status.cell[%d]", k), r.x, r.y, r.w, r.h, kind, c.cmd, k, strings.trim(c.label, "  "))
			tell(&out[len(out) - 1], .Text if kind == "none" else .Button, out[len(out) - 1].label, "status", acts_on(app, .Front, u64(c.kind)), {} if kind == "none" else {.Press} | if_flag(c.flyout, .Opens) | if_flag(c.flyout && footer_flyout_open(app) && app.footer.fly == c.kind, .Opened), tip, chord = command_chord(footer_tip_cmd(c.kind)))
		}
		part(&out, "status", F.bar, .Status_Bar, "Status", acts_on(app, .Window))
	}

	if reader || doc.find.all.on {return out}
	ed_right := doc_editor_right(doc, W, app.settings.split_frac)
	scrollbar_shown := doc.pt.length > 0
	ctop, cbot := doc_content_box(doc, H)

	// Markdown: the column control, the divider, the preview's scrollbar.
	if doc.md_mode != .Off {
		if cx0, cx1, cytop, _, cok := md_pane_box(doc, W, H, app.settings.split_frac); cok {
			cm := md_metrics(text, px)
			ccells: [4]ui.Button
			seg := md_column_control(&cm, text, cx0, cx1, cytop, ccells[:])
			for i in 0 ..< seg.n {
				cb := ccells[i]
				add(&out, fmt.tprintf("md.column[%d]", i), cb.x, cb.y, cb.w, cb.h, "md_column", .None, i, fmt.tprintf("%v", Md_Column(i)))
			}
		}
		if scrollbar_shown && g_vbar_preview.shown {
			vb := g_vbar_preview
			add(&out, "vscroll.preview", vb.lane.x, vb.thumb_y, vb.lane.w, vb.thumb_h, "drag:preview")
		}
		dvr := md_divider_rect(doc, W, H, app.settings.split_frac)
		if dvr.size.x > 0 {add(&out, "md.divider", dvr.pos.x, dvr.pos.y, dvr.size.x, dvr.size.y, "drag:divider")}
	}

	// The editor's scrollbars: the thumb from the bar the draw latched, the
	// hit band from editor_scrollbar_hit_x; the h-bar from hscrollbar_geo.
	if scrollbar_shown && doc.md_mode != .Preview && g_vbar_editor.shown {
		add(&out, "vscroll.editor", g_vbar_editor.lane.x, g_vbar_editor.thumb_y, g_vbar_editor.lane.w, g_vbar_editor.thumb_h, "drag:vscroll")
	}
	{
		hb := hscrollbar_geo(doc, ed_right, H, hscroll_model(doc, text, ed_right, char_w))
		if hb.shown {add(&out, "hscroll", hb.thumb_x, hb.lane.y, hb.thumb_w, hb.lane.h, "drag:hscroll")}
	}

	// The grid: the summary's clear run, the header cells (and each one's
	// chevron as table_header_at sees it, with that column hovered), and the
	// cells table_cell_under resolves, which is what a press asks.
	if doc.table {
		sm := table_summary_layout(doc, text, H, px, char_w)
		if sm.clearable {add(&out, "table.summary.clear", sm.clear_x, sm.y, sm.clear_w, sm.h, "sort_clear", .None, -1, sm.clear_text)}
		heads := table_header_layout(doc, char_w, W, px, -1)
		for hc in heads {
			for hh in table_header_layout(doc, char_w, W, px, hc.c) {
				if hh.c == hc.c && hh.has_chev {
					add(&out, fmt.tprintf("table.header[%d].chevron", hc.c), hh.button.x, hh.button.y, hh.button.w, hh.button.h, "menu_ctx", .None, hc.c)
				}
			}
			add(&out, fmt.tprintf("table.header[%d]", hc.c), hc.body.x, hc.body.y, hc.body.w, hc.body.h, "sort", .None, hc.c)
		}
		if c, ok := table_cur(doc); ok && c.below {
			if k, shown := table_cur_rect(doc, px, char_w, W, table_rows); shown {add(&out, "table.new", k.x, k.y, k.w, k.h, "none")}
		}
		rh := table_row_h(px)
		for r in 0 ..< table_rows {
			y := table_row_rect_y(px, r)
			if _, more := table_row_start(doc, r); !more {break}
			for hc in heads {
				rr, cc, ok := table_cell_under(doc, hc.body.x + hc.body.w * 0.5, y + rh * 0.5, px, char_w, table_rows, W)
				if !ok || rr != r || cc != hc.c {continue}
				add(&out, fmt.tprintf("table.cell[%d][%d]", r, hc.c), hc.body.x, y, hc.body.w, rh, "pick_cell", .None, r * 1000 + hc.c)
			}
		}
		return out
	}

	// Links the editor draws (Ctrl+click follows one): links_layout's hits,
	// placed the way links_hit reads them back.
	if doc.md_mode != .Preview && !doc.filter {
		lh := line_height(px)
		hits := links_layout(doc, text, drawn)
		for h, k in hits {
			x := col_x(char_w, h.col, 0 if h.wrapped else H_SCROLL) + f32(h.indent) * char_w
			if doc.md_mode == .Split && x >= ed_right {continue}
			y := row_rect_y(px, h.row)
			ww := f32(h.cells) * char_w
			// The x above is the cell->pixel inverse of links_hit's cell_at_x, so it
			// is checked against links_hit itself -- the predicate the Ctrl+click
			// asks -- and a rect whose center that predicate does not resolve to
			// this very link is not listed.
			got, gok := links_hit(hits[:], px, char_w, x + ww * 0.5, y + lh * 0.5)
			if !gok || got.row != h.row || got.col != h.col {continue}
			add(&out, fmt.tprintf("link[%d]", k), x, y, ww, lh, "link_ctrl_click", .None, k)
		}
	}

	// The caret, as render_frame drew it.
	when NEWTPAD_TESTS {
		if g_drive_caret.on {add(&out, "caret", g_drive_caret.x, g_drive_caret.y, max(g_drive_caret.w, 1), g_drive_caret.h, "caret")}
	}

	if doc.md_mode != .Off && !doc.filter && !doc.table {
		// The HTML reader's placeholder actions: md_preview_links' own
		// rectangles, each listed only if md_preview_allow_at -- the producer the
		// hand cursor, the press and the release ask -- resolves its center to it.
		pd := md_pdoc(doc)
		k := 0
		for h in md_preview_links(rc.gfx, text, pd, px, W, H, app.settings.split_frac) {
			if h.action == .None {continue}
			r := h.rect
			got, gok := md_preview_allow_at(rc.gfx, text, pd, px, W, H, app.settings.split_frac, r.pos.x + r.size.x * 0.5, r.pos.y + r.size.y * 0.5)
			if !gok || got.url != h.url {continue}
			add(&out, fmt.tprintf("preview.allow[%d]", k), r.pos.x, r.pos.y, r.size.x, r.size.y, "html_allow" if h.action == .Allow else "html_retry", slot = k)
			k += 1
		}
	}
	if doc.md_mode != .Off {
		if x0, x1, ytop, ybot, ok := md_pane_box(doc, W, H, app.settings.split_frac); ok {
			add(&out, "md.pane", x0, ytop, x1 - x0, ybot - ytop, "preview")
		}
	}
	if doc.md_mode != .Preview {
		g := GUTTER
		lo, _ := editor_scrollbar_hit_x(doc, ed_right)
		if g.on {add(&out, "gutter", g.x, ctop, g.box_w, cbot - ctop, "filter_caret" if doc.filter else "caret")}
		add(&out, "editor", g.clip_x, ctop, (lo if scrollbar_shown else ed_right) - g.clip_x, cbot - ctop, "filter_caret" if doc.filter else "caret")
	}
	return out
}

// What a click can reach: every producer's rect clipped to the part of the
// window the window's own hit-test calls client. The producers lay out what
// they would draw, and at small sizes that runs past the window (palette rows
// below the bottom edge, the sort summary's clear past the right one); a rect
// clipped to nothing is not clickable and is not listed. The caption buttons
// are probed from that hit-test already and are left alone.
controls_shown :: proc(rc: ^Render_Ctx, table_rows, drawn: int, reader := false) -> [dynamic]Control {
	raw := controls_all(rc, table_rows, drawn, reader)
	w := rc.window
	W, H := f32(w.width), f32(w.height)
	rb := f32(0)
	if plat.window_nc_hit(w, 0, w.height / 2, w.maximized) != plat.HT_CLIENT {rb = f32(plat.window_resize_border(w))}
	n := 0
	for r in raw {
		c := r
		if !strings.has_prefix(r.name, "caption.") {
			x0, y0 := max(r.x, rb), max(r.y, rb)
			x1, y1 := min(r.x + r.w, W - rb), min(r.y + r.h, H - rb)
			if x1 - x0 < 1 || y1 - y0 < 1 {continue}
			c.x, c.y, c.w, c.h = x0, y0, x1 - x0, y1 - y0
		}
		raw[n] = c
		n += 1
	}
	resize(&raw, n)
	return raw
}

// How many rows above it in the whole list, scrolled away or not, stand for the very same thing:
// two of them are two controls, and each acts on its own.
@(private = "file")
@(optimization_mode = "favor_size")
menu_row_twin :: proc(app: ^App, items: []Menu_Item, at: int) -> (n: int) {
	raw := menu_row_raw(app, items[at])
	for it in items[:at] {
		if it.cmd == items[at].cmd && it.sub == items[at].sub && (it.cmd != .None || it.text != "") && menu_row_raw(app, it) == raw {n += 1}
	}
	return
}

// A tab's place among all tabs, those that do not fit included.
@(private = "file")
tab_place :: proc(app: ^App, slot: int) -> (pos, of: int) {
	for d, s in app.docs {
		if d == nil {continue}
		of += 1
		if s <= slot {pos = of}
	}
	return
}

// The name in the list of what a point of Find is.
@(optimization_mode = "favor_size")
find_hit_name :: proc(h: ui.Find_Hit) -> string {
	switch h.kind {
	case .Field:
		return "find.field"
	case .Replace_Field:
		return "find.replace_field"
	case .Prev:
		return "find.prev"
	case .Next:
		return "find.next"
	case .Options:
		return "find.options"
	case .Close:
		return "find.close"
	case .Chip:
		return fmt.tprintf("find.chip[%d]", h.index)
	case .Chip_X:
		return fmt.tprintf("find.chip[%d].x", h.index)
	case .Replace:
		return "find.action[0]"
	case .Replace_All:
		return "find.action[1]"
	case .Link:
		return "find.link"
	case .Switch:
		return "band.switch"
	case .Show_Text:
		return "band.show_text"
	case .Hide:
		return fmt.tprintf("hide[%d]", h.index)
	case .Hide_X:
		return fmt.tprintf("hide[%d].x", h.index)
	case .Hide_More:
		return "hide.more"
	case .None, .Card:
	}
	return ""
}

// ...and of the control of the Settings sheet that has the keyboard: in a control of several
// parts the part that is chosen.
sheet_focus_name :: proc(app: ^App) -> string {
	#partial switch app.sheet.focus {
	case .None:
		return "settings.sheet"
	case .Nav:
		return fmt.tprintf("settings.nav[%d]", int(app.sheet.section))
	case .Close:
		return "settings.close"
	case .Crumb:
		return "settings.crumb"
	}
	m := new(Sheet_Model, context.temp_allocator)
	if m == nil {return "settings.sheet"}
	sheet_model(app, m)
	r, k := sheet_find(m, app.sheet.focus)
	if r < 0 {return "settings.sheet"}
	name := fmt.tprintf("settings.ctl[%d]", r) if k == 0 else fmt.tprintf("settings.ctl[%d].part[%d]", r, k)
	#partial switch m.rows[r].parts[k].kind {
	case .Segments:
		return fmt.tprintf("%s.seg[%d]", name, max(m.sel[r][k], 0))
	case .List:
		if m.sel[r][k] >= 0 {return fmt.tprintf("%s.item[%d]", name, m.sel[r][k])}
	}
	return name
}
