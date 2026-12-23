// Layer: program -- NOTICES: the card above the footer that replaced the status
// bar's message line.
//
// The rules, from the spec:
//   - Info and Success hide after NOTICE_SECONDS; the timer PAUSES while the
//     pointer is over the card. An Error stays until it is closed or acted on.
//   - ONE AT A TIME. A new notice replaces an Info or Success one; it WAITS behind
//     an Error (notice_wait), and shows when the Error goes.
//   - A plain save shows no card: the footer says "Saved" for SAVED_SECONDS
//     (app.saved_started, footer.odin).
//   - Non-modal and never takes focus: the card eats a press on itself and nothing
//     else, and no key goes to it.
//
// Geometry is ui.notice_layout's (src/ui/notice.odin); the draw, the press, the
// hover that pauses the timer and the driver read notice_layout_for.
package main

import "core:fmt"
import "core:strings"
import "core:time"
import rd "src:renderer"
import plat "src:platform"
import ui "src:ui"

// A notice's stable identity, for the tests and the driver (spec: "tests
// that match notice strings move to Notice_Kind + a stable notice.id"). .None is
// every note that has not been given one yet.
Notice_Id :: enum u8 {
	None,
	Save_Failed,
	Replace_Incomplete,
	Replaced, // "Replaced 176 matches.", with Undo (find_undo.odin)
	Link_Failed,
	Reload_Failed,
	Asked_Again,
	Type_Detected,
	Update_Available,
	Update_Ready,
	Update_Failed,
	Install_Offer,
	Install_Done,
	License_Reminder, // license.odin: once a day, at a save, after 14 days
	License_Result, // a key entered, refused or removed
	More_Errors, // the waiting queue was full of Errors: the rest folded into one
	Source_Reread, // commands.odin edit_may_begin: read again from disk, the key was not used
	Source_Gone, // ...and there is nothing to read
	File_Remade, // tail.odin disk_remade_notice: a deleted file is there again, another one
	Backup_Failed, // session.odin backup_notice_settle: a tab's backup could not be written
	Recovered_Opened, // session_start_restore: texts reopened from the Recovered folder
	Recovered_Stuck, // ...and the ones there that could not be opened
	Crash_Recovered, // session_start_restore: the last run crashed; its journal was adopted (D4)
	Other_Session, // main.odin: Newtpad is open in another Windows session of this account (D8)
	No_Store, // main.odin: no store could be locked for this window; its tabs are not backed up
	Gfx_Software, // startup_gfx.odin: drawing in software, said once ever
	Save_Read_Only, // report_save: its Save takes the read-only mark off the file first
	Open_Failed, // open.odin: files that did not open, or that stopped being readable
	File_Damaged, // half_saved.odin: a save left a file as a mix; where its whole text is
}

// A link button on a notice: its label and the command it runs, on the tab the
// notice is about (app.notice_gen) when that tab is still open. An action with a
// `url` opens it in the browser instead (a compile-time constant, never anything a
// response supplied); one with neither only closes the card ("Not now").
Notice_Action :: struct {
	label: string, // a static string
	cmd:   Command_Id,
	url:   string, // a static string
}

// One notice waiting behind an Error.
Notice_Waiting :: struct {
	text: string, // heap-owned
	kind: Notice_Kind,
	id:   Notice_Id,
	acts: [ui.NOTICE_ACTIONS_MAX]Notice_Action,
	n:    int,
	gen:  u64,
	more: int, // .More_Errors: how many Errors this one slot stands for
}

NOTICE_WAIT_MAX :: 8

// The start-up notes that are said once and never again: the crash, the other
// session, software drawing. An ordinary notice must not replace one (review: a note about a file that was not opened used to take the crash
// note's place); it waits behind it, and an Error goes first while the note
// waits. Nor does one replace a notice that is showing: it waits for it. Its own
// time starts again when it shows.
notice_is_once :: proc(id: Notice_Id) -> bool {
	#partial switch id {
	case .Crash_Recovered, .Other_Session, .Gfx_Software:
		return true
	}
	return false
}

// Show a notice now, or queue it behind an Error or a one-time note that is
// showing.
notice_post :: proc(a: ^App, msg: string, kind: Notice_Kind, id := Notice_Id.None, acts: []Notice_Action = nil, gen: u64 = 0) {
	if a == nil {return}
	// The same Error again while it still shows or waits (a link clicked five times)
	// says nothing new, and each copy would have to be closed by itself.
	if kind == .Error {
		if app_error_active(a) && a.notice == msg && a.notice_id == id && a.notice_gen == gen {return}
		for w in a.notice_wait {if w.kind == .Error && w.text == msg && w.id == id && w.gen == gen {return}}
	}
	once_showing := app_notice_active(a) && notice_is_once(a.notice_id)
	if once_showing && kind == .Error {
		// The Error shows now; the note goes back to the front of the queue.
		wt := Notice_Waiting{text = a.notice, kind = a.notice_kind, id = a.notice_id, gen = a.notice_gen, n = a.notice_n_acts}
		for k in 0 ..< a.notice_n_acts {wt.acts[k] = a.notice_acts[k]}
		a.notice = "" // the queue owns the text now
		inject_at(&a.notice_wait, 0, wt)
		notice_show(a, msg, kind, id, acts, gen)
		return
	}
	if app_error_active(a) || once_showing || (notice_is_once(id) && app_notice_active(a)) {
		if len(a.notice_wait) >= NOTICE_WAIT_MAX {
			// Full. An Error is never the one dropped, nor a one-time note: the
			// oldest other Info or Success goes first. Full of those, an Info is
			// dropped instead, and a further Error folds into the last slot, which
			// becomes "And N more errors."
			evict := -1
			for w, i in a.notice_wait {
				if w.kind != .Error && !notice_is_once(w.id) {evict = i;break}
			}
			if evict >= 0 {
				delete(a.notice_wait[evict].text)
				ordered_remove(&a.notice_wait, evict)
			} else if kind != .Error {
				return
			} else {
				// The last Error slot; a one-time note is never the one folded.
				li := len(a.notice_wait) - 1
				for li >= 0 && a.notice_wait[li].kind != .Error {li -= 1}
				if li < 0 {return}
				last := &a.notice_wait[li]
				last.more = max(last.more, 1) + 1
				delete(last.text)
				last^ = Notice_Waiting{text = fmt.aprintf("And %d more errors.", last.more), kind = .Error, id = .More_Errors, more = last.more}
				return
			}
		}
		wt := Notice_Waiting{text = strings.clone(msg), kind = kind, id = id, gen = gen}
		for act, k in acts {
			if k >= ui.NOTICE_ACTIONS_MAX {break}
			wt.acts[k] = act
			wt.n = k + 1
		}
		append(&a.notice_wait, wt)
		return
	}
	notice_show(a, msg, kind, id, acts, gen)
}

@(private = "file")
notice_show :: proc(a: ^App, msg: string, kind: Notice_Kind, id: Notice_Id, acts: []Notice_Action, gen: u64) {
	delete(a.notice)
	a.notice = strings.clone(msg) // caller's msg is often temp-allocated
	a.notice_started = app_now()
	a.notice_tick = a.notice_started
	a.notice_kind = kind
	a.notice_id = id
	a.notice_gen = gen
	a.notice_n_acts = 0
	for act, k in acts {
		if k >= ui.NOTICE_ACTIONS_MAX {break}
		a.notice_acts[k] = act
		a.notice_n_acts = k + 1
	}
	// Recorded when it is really on screen, not when it is posted: a note still
	// waiting when the window closes is offered again at the next start.
	if id == .Gfx_Software {gfx_note_recorded(a)}
}

// Whether a notice with this id is showing or waiting.
notice_pending :: proc(a: ^App, id: Notice_Id) -> bool {
	if a.notice != "" && a.notice_id == id {return true}
	for w in a.notice_wait {if w.id == id {return true}}
	return false
}

// An Error notice with actions.
notice_error :: proc(a: ^App, msg: string, id: Notice_Id, acts: []Notice_Action = nil, gen: u64 = 0) {
	notice_post(a, msg, .Error, id, acts, gen)
}

// The card is gone (closed, acted on, expired): the next waiting notice shows.
notice_next :: proc(a: ^App) {
	delete(a.notice)
	a.notice = ""
	a.notice_kind = .Info
	a.notice_id = .None
	a.notice_n_acts = 0
	a.notice_gen = 0
	if len(a.notice_wait) > 0 {
		w := a.notice_wait[0]
		ordered_remove(&a.notice_wait, 0)
		notice_show(a, w.text, w.kind, w.id, w.acts[:w.n], w.gen)
		delete(w.text)
	}
}

// Drop the Error this id names for this document, if it is the one showing or
// waiting: what it reported has been put right (a save that failed and then
// succeeded).
notice_clear_for :: proc(a: ^App, id: Notice_Id, gen: u64) {
	if a == nil {return}
	for i := len(a.notice_wait) - 1; i >= 0; i -= 1 {
		if a.notice_wait[i].id == id && a.notice_wait[i].gen == gen {
			delete(a.notice_wait[i].text)
			ordered_remove(&a.notice_wait, i)
		}
	}
	if a.notice != "" && a.notice_id == id && a.notice_gen == gen {notice_next(a)}
}

// A tab is closing: every notice about it goes, showing or waiting. Its actions
// have nothing left to act on.
notice_clear_gen :: proc(a: ^App, gen: u64) {
	if a == nil || gen == 0 {return}
	for i := len(a.notice_wait) - 1; i >= 0; i -= 1 {
		if a.notice_wait[i].gen == gen {
			delete(a.notice_wait[i].text)
			ordered_remove(&a.notice_wait, i)
		}
	}
	if a.notice != "" && a.notice_gen == gen {notice_next(a)}
}

// How long the notice showing has been up, timer pauses excluded.
notice_age :: proc(a: ^App) -> f64 {return time.duration_seconds(app_since(a.notice_started))}

// Once per frame, before the draw: pause the timer under the pointer, and let an
// Info or Success notice go when its time is up.
notice_tick :: proc(a: ^App, hovered: bool) {
	open_fails_say(a)
	now := app_now()
	if a.notice != "" && hovered && a.notice_kind != .Error {
		// Push the start forward by the time spent under the pointer.
		a.notice_started._nsec += i64(time.tick_diff(a.notice_tick, now))
		if a.notice_started._nsec > now._nsec {a.notice_started = now}
	}
	a.notice_tick = now
	// An edit was refused for want of memory (Document.no_memory). A key that is held gets
	// one note, not one for each press. The note needs a little memory too: without it, the
	// next frame tries again.
	said :: proc(a: ^App) -> bool {
		if a.notice == NO_MEMORY_NOTE {return true}
		for w in a.notice_wait {if w.text == NO_MEMORY_NOTE {return true}}
		return false
	}
	for d in a.docs {
		if d == nil || !d.no_memory {continue}
		if a.notice == NO_MEMORY_NOTE {a.notice_started = now} else if !said(a) {app_note(a, NO_MEMORY_NOTE)}
		d.no_memory = !said(a)
	}
	// Its Undo takes back one replace. When another change is the newest one, the button
	// would lie: the notice goes. The one of a replace that was not complete stays, because
	// what it says is still true, and only its button goes.
	if a.notice != "" && !replace_undo_live(a) {
		#partial switch a.notice_id {
		case .Replaced:
			notice_next(a)
		case .Replace_Incomplete:
			for k in 0 ..< a.notice_n_acts {
				if a.notice_acts[k].cmd == .Replace_Undo {a.notice_n_acts = k} // it is the last one
			}
		}
	}
	if a.notice != "" && a.notice_kind != .Error && notice_age(a) >= NOTICE_SECONDS {notice_next(a)}
}

// The card, laid out: the one producer the draw, the press, the hover and the
// driver read.
notice_layout_for :: proc(a: ^App, text: ^plat.Text, W, H: f32) -> ui.Notice_Layout {
	if a.notice == "" || !(app_notice_active(a) || app_error_active(a)) {return {}}
	in_ := ui.Notice_In {
		win        = {0, 0, W, H},
		footer_top = H - footer_metrics().h,
		icon       = a.notice_kind != .Info,
		text       = a.notice,
		n_acts     = a.notice_n_acts,
	}
	for k in 0 ..< a.notice_n_acts {in_.act_w[k] = chrome_text_w(text, a.notice_acts[k].label, UI_PX)}
	// The lines are wrapped with the advances they are DRAWN with: the first
	// sentence semibold, the rest regular (notice_measure).
	nm := Notice_Measure{text, a.notice, notice_split(a.notice)}
	mm := chrome_metrics(text, 0, 0, 0, 0)
	mm.measure, mm.measure_ctx = notice_measure, &nm
	return ui.notice_layout(in_, notice_metrics(), mm)
}

// Where the notice's first sentence ends (the byte after its period), or -1
// when the notice is one sentence. Spec the design: "first sentence 600 Text_Primary
// when the notice has two parts". The layout's measure and the draw both ask it.
notice_split :: proc(s: string) -> int {
	if i := strings.index(s, ". "); i > 0 && i + 2 < len(s) {return i + 1}
	return -1
}

// ui.notice_layout's measure: a piece of the notice, the part of it inside the
// first sentence in the semibold face and the rest in the regular one. The piece
// is a slice of the notice's own bytes (ui.question_wrap measures s[lo:hi]), so
// where it starts says which face each of its bytes is drawn in. Until Hearth
// batch 9b the wrap used the regular face for all of it, and a semibold first
// sentence ran past the card at 125 %; the draw used one face to avoid that.
Notice_Measure :: struct {
	t:     ^plat.Text,
	full:  string,
	split: int,
}

notice_measure :: proc(ctx: rawptr, s: string, size: ui.Text_Size) -> f32 {
	m := (^Notice_Measure)(ctx)
	off := int(uintptr(raw_data(s))) - int(uintptr(raw_data(m.full)))
	if m.split <= 0 || len(s) == 0 || off < 0 || off + len(s) > len(m.full) {return chrome_w(m.t, s, size)}
	k := clamp(m.split - off, 0, len(s))
	return chrome_text_w(m.t, s[:k], UI_PX, .UI_Semibold) + chrome_text_w(m.t, s[k:], UI_PX)
}

notice_metrics :: proc() -> ui.Notice_Metrics {
	return {
		w_max = sx(420), side = sx(16), above = sx(16), pad_t = sx(12), pad_r = sx(8), pad_b = sx(12),
		pad_l = sx(14), icon = sx(16), icon_gap = sx(10), line_h = sx(18), act_gap = sx(12), act_pad = sx(4),
		act_h = sx(24), close = sx(28), text_min = sx(120),
	}
}

// A press on the card (main.odin, ahead of every content handler): the close
// button dismisses it, an action runs on the notice's tab, anywhere else on the
// card is eaten. Returns the command to run (and switches to its tab), or .None.
notice_press :: proc(a: ^App, window: ^plat.Window, text: ^plat.Text) -> (cmd: Command_Id, eaten: bool) {
	if !window.mouse_pressed && !window.mouse_middle_pressed && !window.mouse_right_pressed {return}
	L := notice_layout_for(a, text, f32(window.width), f32(window.height))
	h, k := ui.notice_hit(L, f32(window.mouse_x), f32(window.mouse_y))
	if h == .None {return}
	eaten = true
	if !window.mouse_pressed {return}
	#partial switch h {
	case .Close:
		notice_next(a)
	case .Action:
		act := a.notice_acts[k]
		gen, id := a.notice_gen, a.notice_id
		notice_next(a)
		if act.url != "" {
			if !plat.shell_open_url(act.url) {app_error(a, "Could not open the releases page.")}
			return .None, true
		}
		if id == .File_Damaged {
			half_saved_press(a, gen, act.label) // `gen` is the record's number here
			return .None, true
		}
		cmd = act.cmd
		// The action is about ONE tab. Gone (closed, discarded): the card goes and
		// nothing runs -- "Try again" on the active tab would write a file the user
		// never asked to save. app_close clears a closed tab's notices, so this is
		// the second guard, not the only one.
		if gen != 0 {
			slot := -1
			for d, i in a.docs {
				if d != nil && d.gen == gen {slot = i;break}
			}
			if slot < 0 {return .None, true}
			app_activate(a, slot)
			if id == .Save_Read_Only && cmd == .Save && !save_read_only_remove(a, a.docs[slot]) {return .None, true}
		}
	}
	return
}

notice_hovered :: proc(a: ^App, window: ^plat.Window, text: ^plat.Text) -> bool {
	if window == nil {return false}
	L := notice_layout_for(a, text, f32(window.width), f32(window.height))
	mx, my := plat.window_cursor_client(window)
	h, _ := ui.notice_hit(L, f32(mx), f32(my))
	return h != .None
}

notice_draw :: proc(dl: ^rd.Draw_List, text: ^plat.Text, a: ^App, window: ^plat.Window, w, h: f32) {
	L := notice_layout_for(a, text, w, h)
	if !L.shown {return}
	c := L.card
	R12 := sx(12)
	rad := [4]f32{R12, R12, R12, R12}
	rd.rect(dl, {pos = {c.x, c.y + lift_px()}, size = {c.w, c.h}, color = g_theme[.Lift], radius = rad})
	rd.rect(dl, {pos = {c.x, c.y}, size = {c.w, c.h}, color = g_theme[.Bg_Raised], radius = rad})
	rd.rect(dl, {pos = {c.x, c.y}, size = {c.w, c.h}, color = g_theme[.Border_Strong], radius = rad, stroke = float_border()})
	switch a.notice_kind {
	case .Success:
		icon_draw(dl, .Check, L.icon.x, L.icon.y, L.icon.w, g_theme[.Success])
	case .Error:
		icon_draw(dl, .Alert, L.icon.x, L.icon.y, L.icon.w, g_theme[.Danger])
	case .Info:
	}
	hov, hk := ui.Notice_Hit.None, 0
	if window != nil {
		mx, my := plat.window_cursor_client(window)
		hov, hk = ui.notice_hit(L, f32(mx), f32(my))
	}
	// The text: the first sentence semibold Text_Primary when the notice has two
	// parts, the rest Text_Secondary.
	s := a.notice
	split := notice_split(s)
	lh := L.text.h / f32(max(L.n_lines, 1))
	for k in 0 ..< L.n_lines {
		ln := L.lines[k]
		hi := ln.hi
		if L.cut && k == L.n_lines - 1 {hi = len(s)}
		ly := L.text.y + f32(k) * lh
		by := chrome_baseline(text, ly, lh, UI_PX)
		x := L.text.x
		lo := ln.lo
		for lo < hi && s[lo] == ' ' {lo += 1}
		// The line may straddle the split: draw its two halves in their own faces.
		parts: [2][2]int = {{lo, hi}, {hi, hi}}
		if split > lo && split < hi {parts = {{lo, split}, {split, hi}}}
		for p, pi in parts {
			if p[0] >= p[1] {continue}
			strong := split > 0 && p[1] <= split
			// The face the layout wrapped this half with (notice_measure).
			set := plat.Font_Set.UI_Semibold if strong else plat.Font_Set.UI
			col := g_theme[.Text_Primary] if strong || split < 0 else g_theme[.Text_Secondary]
			seg := s[p[0]:p[1]]
			if L.cut && k == L.n_lines - 1 {seg = chrome_text_fit(text, seg, L.text.x + L.text.w - x, UI_PX, set)}
			_ = pi
			chrome_text(dl, seg, x, by, UI_PX, col, set)
			x += chrome_text_w(text, seg, UI_PX, set)
		}
	}
	for k in 0 ..< L.n_acts {
		r := L.acts[k]
		lbl := a.notice_acts[k].label
		lw := chrome_text_w(text, lbl, UI_PX)
		lx := r.x + (r.w - lw) * 0.5
		by := chrome_baseline(text, r.y, r.h, UI_PX)
		chrome_text(dl, lbl, lx, by, UI_PX, g_theme[.Accent_Text])
		if hov == .Action && hk == k {rd.rect(dl, {pos = {lx, by + sx(2)}, size = {lw, hairline()}, color = g_theme[.Accent_Text]})}
	}
	cl := L.close
	if hov == .Close {rd.rect(dl, {pos = {cl.x, cl.y}, size = {cl.w, cl.h}, color = g_theme[.Bg_Hover], radius = {sx(6), sx(6), sx(6), sx(6)}})}
	ic := sx(16)
	icon_draw(dl, .Close, cl.x + (cl.w - ic) * 0.5, cl.y + (cl.h - ic) * 0.5, ic, on_hover(hov == .Close, g_theme[.Text_Secondary]))
}
