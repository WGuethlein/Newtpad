// Layer: program -- THE MESSAGES OF A TAB: what is wrong with its file or its backup, for
// as long as it is wrong.
//
// Until v0.143 these were `[SHOUTED TEXT]` in the footer, easy to miss and with no way on.
// Now each is one row above the footer: a sentence, what the person can do, and a button
// for it. The rows belong to the tab. They show with it, take room of their own and cover
// no text, and go when their reason goes. The keyboard reaches them with F6 (focus.odin).
//
// A MESSAGE ABOUT TEXT THAT CAN BE LOST HAS NO CLOSE BUTTON. Only the choice "Keep mine" for
// a file that another program changed puts its row away, and then the footer goes on saying
// it (Footer_Kind.Message), with a click that brings the row back.
//
// THE TEXT KEEPS TWO LINES, and a table two rows. In a window too low for that, rows and cards wait, and the same
// place in the footer says what waits; a click there or F6 shows it over the text.
//
// A card (notice.odin) is news about something that happened. The two never say the same at
// the same time: while a card tells this tab's story, its row waits (tab_note_on_card).
//
// tab_notes decides WHICH messages there are; ui.tab_note_layout places them.
package main

import fmt "src:say"
import rd "src:renderer"
import plat "src:platform"
import ui "src:ui"

Tab_Note_Kind :: enum u8 {
	None,
	// The file. At most one of these shows, the first that is true.
	Part_Unread, // a part of the file could not be read, so the tab does not have it
	Salvaged, // the file changed or went while it was read; the tab has what was in memory
	Damaged, // the original of an edited text went before it was copied
	Gone,
	Changed, // ...and the tab has unsaved edits
	Changed_Old, // ...and the tab only shows the older text
	// The backup of unsaved text. At most one.
	No_Room, // no free space for a safe copy of the original
	No_Copy, // the copy could not be made for another reason
	Large,
	Backup_Failed,
	Saving, // in place of those: what they ask for is being done
	Line_Ends, // the text is being given other line endings (lineend.odin)
	Table_Order, // the table is being sorted or filtered (table_run.odin)
	// The drawing.
	Glyphs,
	// No message, a hint: the last of all, and only when there is nothing else (log_hint.odin).
	Log_Hint,
}

Tab_Note :: struct {
	kind: Tab_Note_Kind,
	text: string,
	acts: [ui.NOTICE_ACTIONS_MAX]Notice_Action, // cmd .None: "Keep mine", "No thanks", or the Cancel of a save (tab_note_run)
	n:    int,
}

// What each message says and offers. The words are for a person who has never heard of a
// cache, a spool or an index.
@(optimization_mode = "favor_size")
tab_note_of :: #force_no_inline proc(d: ^Document, k: Tab_Note_Kind, a: ^App = nil) -> (N: Tab_Note) {
	N.kind = k
	set :: proc(N: ^Tab_Note, text: string, acts: ..Notice_Action) {
		N.text = text
		for a in acts {
			N.acts[N.n] = a
			N.n += 1
		}
	}
	reload := Notice_Action{"Reload", .Reload, ""}
	save := Notice_Action{"Save" if d.path != "" else "Save…", .Save, ""}
	save_as := Notice_Action{"Save as…", .Save_As, ""}
	switch k {
	case .None:
	case .Part_Unread:
		set(&N, "A part of this file could not be read. It is missing in this tab, so the tab cannot be saved.", reload)
	case .Salvaged:
		set(&N, "This file changed on disk while Newtpad read it. Parts of the text may be missing in this tab.", reload, save_as)
	case .Damaged:
		if d.pieces_file != "" && d.pieces_seen {
			set(&N, "This file changed on disk, and parts of this text are missing. What you typed is in the Recovered folder.", {"Open folder", .Open_Recovered_Folder, ""}, reload)
		} else {
			set(&N, "This file changed on disk before Newtpad could copy it. Parts of your text may be missing.", save_as, reload)
		}
	case .Gone:
		set(&N, "This file is not on disk any more. Its text is still in this tab.", save, save_as)
	case .Changed:
		set(&N, "This file changed on disk. Your edits are not saved.", reload, {"Keep mine", .None, ""})
	case .Changed_Old:
		set(&N, "This file changed on disk. This tab shows the old text.", {"Show the new text", .Reload, ""}, {"Keep the old text", .None, ""})
	case .No_Room:
		set(&N, "The disk has no room for a safe copy of this file. Save to keep your changes.", save)
	case .No_Copy:
		set(&N, "Newtpad could not make a safe copy of this file. Save to keep your changes.", save)
	case .Large:
		set(&N, "This file is too large for a backup. Save to keep your changes.", save)
	case .Backup_Failed:
		set(&N, "Newtpad cannot back up this text at the moment. Save to keep your changes.", save)
	case .Saving:
		set(&N, save_run_text(a, d), {SAVE_CANCEL_LABEL, .None, ""})
	case .Line_Ends:
		set(&N, eol_run_text(d), {SAVE_CANCEL_LABEL, .None, ""})
	case .Table_Order:
		set(&N, table_run_text(d), {SAVE_CANCEL_LABEL, .None, ""})
	case .Glyphs:
		set(&N, "Some text cannot be shown at this size. Use a smaller zoom.", {"Zoom out", .Zoom_Out, ""})
	case .Log_Hint:
		set(&N, log_hint_text(), {"Show only matching lines", .Filter_Open, ""}, {LOG_HINT_NO, .None, ""})
	}
	return
}

// The file changed and the person said "Keep mine": no row, but the footer says it.
tab_note_disk_kept :: proc(d: ^Document) -> bool {
	k := tab_note_file(d)
	return d.disk_kept && (k == .Changed || k == .Changed_Old)
}

@(private = "file")
tab_note_file :: proc(d: ^Document) -> Tab_Note_Kind {
	switch {
	case d.recovered && d.fsrc != nil && plat.file_source_failure(d.fsrc) != 0:
		return .Part_Unread
	case d.recovered:
		return .Salvaged
	case d.src_damaged:
		return .Damaged
	case d.disk_gone:
		return .Gone
	case d.disk_changed:
		return .Changed if doc_edited(d) else .Changed_Old
	}
	return .None
}

@(private = "file")
tab_note_backup :: proc(d: ^Document) -> Tab_Note_Kind {
	if save_run_shows(d) {return .Saving}
	if eol_run_shows(d) {return .Line_Ends}
	if refused, why := doc_pin_refused(d); refused {return .No_Room if why == .No_Space else .No_Copy}
	if doc_backup_skipped(d) {return .Large}
	if doc_unsaved(d) && d.backup_failed {return .Backup_Failed}
	if table_run_shows(d) {return .Table_Order} // last: the others are about text that can be lost
	return .None
}

// THE ONE LIST: the messages that are true of this tab now, the gravest first.
@(optimization_mode = "favor_size")
tab_notes :: proc(d: ^Document, text: ^plat.Text) -> (list: [ui.TAB_NOTE_ROWS_MAX]Tab_Note_Kind, n: int) {
	if d == nil || d.kind != .Text {return}
	add :: proc(list: ^[ui.TAB_NOTE_ROWS_MAX]Tab_Note_Kind, n: ^int, k: Tab_Note_Kind) {
		if k == .None {return}
		list[n^] = k
		n^ += 1
	}
	if !tab_note_disk_kept(d) {add(&list, &n, tab_note_file(d))}
	add(&list, &n, tab_note_backup(d))
	if text != nil && plat.text_atlas_full(text) {add(&list, &n, .Glyphs)}
	return
}

// Is the card that shows now the news of the same thing, about this tab?
@(optimization_mode = "favor_size")
tab_note_on_card :: proc(a: ^App, d: ^Document, k: Tab_Note_Kind) -> bool {
	if a == nil || a.notice == "" || !notice_shows(a) {return false}
	mine := a.notice_gen == d.gen
	#partial switch k {
	case .Part_Unread:
		return a.notice_id == .Open_Failed && mine
	case .Changed_Old:
		return a.notice_id == .File_Remade && mine
	case .Backup_Failed:
		return a.notice_id == .Backup_Failed && (mine || a.notice_gen == 0)
	}
	return false
}

// --- the rows ------------------------------------------------------------------------

Tab_Note_View :: struct {
	using L: ui.Tab_Note_Layout,
	notes:   [ui.TAB_NOTE_ROWS_MAX]Tab_Note,
	waits:   [ui.TAB_NOTE_ROWS_MAX]Tab_Note_Kind, // no room for them (tab_note_waiting)
	n_waits: int,
}

// What the messages leave of the text, from its top: two lines. Of a table: its header and
// two rows, and below them, for the rows of messages, its own band.
@(optimization_mode = "favor_size")
tab_note_keep :: #force_no_inline proc(d: ^Document, band: bool) -> f32 {
	px := sx(BASE_PX)
	if d == nil || !d.table || d.kind != .Text {return 2 * line_height(px)}
	return table_header_h(px) + 2 * table_row_h(px) + (table_bottom_band_h(px) if band else 0)
}

// The room between the title row and the footer that the rows may take: all but that, or
// all of it when the person asked to see them (App.note_more).
tab_note_room :: proc(a: ^App, d: ^Document, H: f32) -> f32 {
	return H - CONTENT_TOP - TOP_INSET - STATUS_BAR_H - (0 if a.note_more else tab_note_keep(d, true))
}

tab_note_metrics :: proc() -> ui.Tab_Note_Metrics {
	return {pad_x = sx(18), pad_y = sx(7), icon = sx(16), icon_gap = sx(10), line_h = sx(18), act_gap = sx(16), act_pad = sx(4), act_h = sx(24), text_min = sx(220)}
}

// The rows, laid out: the one producer the content box, the draw, the press, the pointer,
// the focus and the driver read.
@(optimization_mode = "favor_size")
tab_note_view :: proc(a: ^App, d: ^Document, text: ^plat.Text, W, H: f32) -> (V: Tab_Note_View) {
	if a == nil || text == nil {return}
	list, n := tab_notes(d, text)
	hint := n == 0 && log_hint_up(a, d)
	if hint {list[0], n = .Log_Hint, 1}
	ins: [ui.TAB_NOTE_ROWS_MAX]ui.Tab_Note_In
	ms: [ui.TAB_NOTE_ROWS_MAX]Notice_Measure
	k := 0
	for kind in list[:n] {
		if tab_note_on_card(a, d, kind) {continue}
		V.notes[k] = tab_note_of(d, kind, a)
		N := &V.notes[k]
		in_ := &ins[k]
		in_.text, in_.n_acts = N.text, N.n
		for i in 0 ..< N.n {in_.act_w[i] = chrome_text_w(text, N.acts[i].label, UI_PX)}
		ms[k] = {text, N.text, notice_split(N.text)}
		in_.mm = chrome_metrics(text, 0, 0, 0, 0)
		in_.mm.measure, in_.mm.measure_ctx = notice_measure, &ms[k]
		k += 1
	}
	if k == 0 {return}
	room := tab_note_room(a, d, H)
	// Asked for in a low window: the card first, and the rows only with room beside it.
	if a.note_more {room -= notice_layout_whole(a, text, W, H).card.h}
	V.L = ui.tab_note_layout(ins[:k], W, H - STATUS_BAR_H, room, tab_note_metrics())
	for i in V.L.n ..< k {
		if hint {break} // no room: nobody misses it
		V.waits[V.n_waits] = V.notes[i].kind
		V.n_waits += 1
		V.notes[i] = {}
	}
	return
}

// A message in two or three words, for the footer.
tab_note_short :: proc(k: Tab_Note_Kind) -> string {
	switch k {
	case .None:
	case .Part_Unread, .Salvaged, .Damaged:
		return "Text is missing"
	case .Gone:
		return "Not on disk"
	case .Changed, .Changed_Old:
		return "Changed on disk"
	case .No_Room, .No_Copy, .Large, .Backup_Failed:
		return "No backup"
	case .Saving:
		return "Saving"
	case .Line_Ends:
		return "Changing line endings"
	case .Table_Order:
		return "Sorting the table"
	case .Glyphs:
		return "Text not shown"
	case .Log_Hint:
	}
	return ""
}

// Is there a message for the rows, with room or without?
@(optimization_mode = "favor_size")
tab_note_any :: proc(a: ^App, d: ^Document) -> bool {
	list, n := tab_notes(d, nil)
	for k in list[:n] {if !tab_note_on_card(a, d, k) {return true}}
	return false
}

// What the footer says for the messages that are true and not on the screen: a change that
// the person decided to keep, and the rows and the card that have no room. "" for none.
tab_note_waiting :: proc(a: ^App, d: ^Document, text: ^plat.Text, W, H: f32) -> (label: string) {
	n := 0
	say :: proc(n: ^int, label: ^string, s: string) {
		n^ += 1
		label^ = s if n^ == 1 else fmt.tprintf("%d messages", n^)
	}
	if a != nil && text != nil {
		if notice_waits_for_room(a, text, W, H) {say(&n, &label, "Not saved" if notice_about_save(a.notice_id) else "1 message")}
		V := tab_note_view(a, d, text, W, H)
		for k in V.waits[:V.n_waits] {say(&n, &label, tab_note_short(k))}
	}
	if tab_note_disk_kept(d) {say(&n, &label, tab_note_short(.Changed))}
	return
}

// The click on that place in the footer, and F6 to what waits.
tab_note_show_waiting :: proc(a: ^App, d: ^Document) {
	d.disk_kept = false
	if a != nil {a.note_more = true}
}

// All of it for the input phase (frame_doc_resync). Returns the rows' height.
tab_note_frame :: proc(a: ^App, d: ^Document, text: ^plat.Text, W, H, line_h: f32) -> f32 {
	log_hint_settle(a, d)
	table_run_settle(d)
	h := tab_note_settle(a, d, text, W, H)
	log_hint_seen(a, d, h)
	tab_note_clear_caret(a, d, text, H, line_h)
	focus_message_settle(a, d, text, W, H)
	return h
}

// The height that doc_bottom_bar_h gives the rows, before anything asks for the content box
// (frame_doc_resync, render_frame).
tab_note_settle :: proc(a: ^App, d: ^Document, text: ^plat.Text, W, H: f32) -> f32 {
	if d == nil {return 0}
	d.note_h = tab_note_view(a, d, text, W, H).h
	return d.note_h
}

// In the input phase, after tab_note_settle: a row that came up, often because of the letter
// just typed, does not hide the line of the caret. A caret that was out of sight stays so.
tab_note_clear_caret :: proc(a: ^App, d: ^Document, text: ^plat.Text, H, line_h: f32) {
	if d == nil || d.note_h == d.note_seen {return}
	now := d.note_h
	d.note_h = d.note_seen
	was := doc_drawn_rows(d, H, line_h)
	d.note_h, d.note_seen = now, now
	whole := doc_visible_rows(d, H, line_h)
	// Not for what is shown for a moment on request (App.note_more): the view stays.
	if a.note_more || whole < 1 || d.kind != .Text || doc_filtering(d) || d.table || d.md_mode == .Preview {return}
	it := visible_begin(d, text, was)
	for {
		row, start, _, vis_end, _, _, ok := visible_next(&it)
		if !ok {return}
		if d.cursor < start || d.cursor > vis_end {continue}
		if row >= whole {doc_scroll(d, text, row - whole + 1, whole)}
		return
	}
}

when NEWTPAD_TESTS {
	// Every message that is true of the tab, whether a card says it now or not.
	tab_note_says :: proc(d: ^Document, text: ^plat.Text) -> string {
		s := ""
		list, n := tab_notes(d, text)
		for k in list[:n] {s = fmt.tprintf("%s%s%s", s, "" if s == "" else " | ", tab_note_of(d, k).text)}
		return s
	}
}

// The button under a point, and what it does. The press and the keyboard both end here.
@(optimization_mode = "favor_size")
tab_note_run :: proc(a: ^App, d: ^Document, act: Notice_Action) -> Command_Id {
	if act.label == SAVE_CANCEL_LABEL {
		if save_run_shows(d) {save_run_cancel(a, d)} else if eol_run_shows(d) {eol_run_cancel(a, d)} else {table_run_cancel(a, d)}
	} else if act.label == LOG_HINT_NO {
		log_hint_done(a)
	} else if act.cmd == .None {
		d.disk_kept = true
	}
	return act.cmd
}

// A press on a row (frame_footer_press, which eats it whether a button was hit or not).
tab_note_press :: proc(a: ^App, d: ^Document, text: ^plat.Text, W, H, x, y: f32) -> Command_Id {
	V := tab_note_view(a, d, text, W, H)
	r, k, ok := ui.tab_note_hit(V.L, x, y)
	if !ok {return .None}
	return tab_note_run(a, d, V.notes[r].acts[k])
}

tab_note_draw :: proc(dl: ^rd.Draw_List, text: ^plat.Text, a: ^App, d: ^Document, w, h: f32) {
	V := tab_note_view(a, d, text, w, h)
	if V.n == 0 {return}
	hr, hk, hit := ui.tab_note_hit(V.L, a.footer.px, a.footer.py)
	for r in 0 ..< V.n {
		R, N := &V.rows[r], &V.notes[r]
		rd.rect(dl, {pos = {R.row.x, R.row.y}, size = {R.row.w, R.row.h}, color = g_theme[.Bg_Panel]})
		rd.rect(dl, {pos = {R.row.x, R.row.y}, size = {R.row.w, hairline()}, color = g_theme[.Border_Subtle]})
		quiet := N.kind == .Saving || N.kind == .Line_Ends || N.kind == .Table_Order || N.kind == .Log_Hint
		icon_draw(dl, .Save if N.kind == .Saving else .Lines if quiet else .Alert, R.icon.x, R.icon.y, R.icon.w, g_theme[.Text_Secondary if quiet else .Danger if N.kind == .Part_Unread || N.kind == .Salvaged || N.kind == .Damaged else .Warning])
		notice_text_draw(dl, text, N.text, R.lines[:R.n_lines], R.cut, R.text)
		for k in 0 ..< R.n_acts {notice_act_draw(dl, text, N.acts[k].label, R.acts[k], hit && hr == r && hk == k)}
	}
}
