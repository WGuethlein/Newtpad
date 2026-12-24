// Layer: program -- THE FILES THAT ANOTHER PROGRAM WAITS FOR (`newtpad --wait`, wait_main.odin).
//
// Git opened the message of a commit and goes on when its tab is closed. So this file answers
// one question, and it must be right each time: may the caller go on, or not?
//
//   .Done        the tab closed, and the file on the disk is the text that was in it
//   .Not_Saved   anything else: text was thrown away, or saved under another name, or the
//                tab went in a way that nobody asked about
//
// THE ANSWER IS GIVEN WHEN THE TAB IS GONE (close_now), and never before. A save that goes on
// beside the window (save_run.odin) closes the tab when it has landed, so the answer comes
// after the last byte. When the window ends in a way that asks nobody (a crash, a sign-out,
// no graphics), no answer is given: the caller sees the process end, and stops.
//
// A waited tab is a tab like any other for its text: autosave, crash journal, sign-out. But it
// is a visitor: not in Recent Files, not in Reopen Closed Tab, and in the saved session only
// while it has text that no file has. One that was open before is not a visitor.
//
// The one row above the text (wait_row_view) says that somebody waits. App.waits is the
// truth; Document.waited is the count of it that the layout reads.
package main

import fmt "src:say"
import filepath "src:pathname"
import "core:strings"
import "core:time"
import base "src:base"
import plat "src:platform"
import rd "src:renderer"
import ui "src:ui"

Wait_File :: struct {
	path:     string, // heap: the tab's path when it was opened for this caller
	gen:      u64, // the tab; 0 when it is closed
	was_open: bool, // it was a tab of this window before anybody waited for it
}

Wait_Caller :: struct {
	who:        plat.Waiter,
	git:        bool,
	files:      [dynamic]Wait_File,
	not_saved:  bool,
	not_opened: bool,
}

// --- a file comes ---------------------------------------------------------------------

// A request from the queue of files to open (app_consume_open_requests). True: a tab of it is
// open, and in front.
@(optimization_mode = "favor_size")
wait_take :: proc(app: ^App, entry: string) -> bool {
	r, ok := wait_request_read(entry)
	if !ok {return false}
	c: Wait_Caller
	// Ended while the request waited for a question to be answered: nobody wants the file.
	if c.who, ok = plat.waiter_open(r.token, r.pid); !ok {return false}
	c.git = r.git
	blank := app_active(app) if g_wait_started && len(app.waits) == 0 && app_live_count(app) == 1 && tab_is_blank(app_active(app)) else nil
	first := u64(0)
	for p in r.files {
		if gen, was, opened := wait_open(app, p); opened {
			append(&c.files, Wait_File{strings.clone(wait_doc(app, gen).path), gen, was})
			if first == 0 {first = gen}
		} else {
			c.not_opened = true
		}
	}
	append(&app.waits, c)
	waits_count(app)
	if first == 0 {
		waits_settle(app) // none of them: the caller hears it now, and the card says why
		return false
	}
	// The empty tab that a new window starts with.
	if blank != nil {for d, i in app.docs {if d == blank && i != app.active {app_close(app, i);break}}}
	for d, i in app.docs {if d != nil && d.gen == first {app_activate(app, i)}}
	return true
}

@(private = "file")
tab_is_blank :: proc(d: ^Document) -> bool {
	return d != nil && d.kind == .Text && d.path == "" && !doc_unsaved(d) && d.pt.length == 0 && d.recovered_file == "" && !about_tab(d)
}

@(private = "file")
wait_doc :: proc(app: ^App, gen: u64) -> ^Document {
	for d in app.docs {if d != nil && d.gen == gen {return d}}
	return nil
}

// The tab for `path`: the one that has the file, however the path is spelled, or a new one.
@(private = "file")
@(optimization_mode = "favor_size")
wait_open :: proc(app: ^App, path: string) -> (gen: u64, was_open, ok: bool) {
	at := -1
	for d, i in app.docs {if d != nil && d.path != "" && same_file_name(d.path, path) {at = i;break}}
	if at < 0 {
		// (By what the tabs know of their files: 1,000 tabs are not 1,000 opens.)
		if id := plat.file_stamp_id(path); id.ok && plat.file_stamp_has_id(id) {
			for d, i in app.docs {
				if d != nil && d.path != "" && plat.file_stamp_has_id(d.disk_stamp) && d.disk_stamp.vol == id.vol && d.disk_stamp.id == id.id && plat.file_stamp_same_file(plat.file_stamp_id(d.path), id) {
					at = i
					break
				}
			}
		}
	}
	if at < 0 {
		if !app_open_path(app, path, visitor = true) {return}
		d := app_active(app)
		// (A file of Newtpad's own backups opens as a copy without a name.)
		if d == nil || !same_file_name(d.path, path) {return}
		return d.gen, false, true
	}
	gen = app.docs[at].gen
	was_open = !wait_visitor(app, app.docs[at])
	app_activate(app, at)
	d := app_active(app)
	if d == nil || d.gen != gen {return 0, false, false} // not read yet, and it is gone
	wait_fresh(app, d)
	return gen, was_open, true
}

// The caller wrote the file a moment ago, and the tab can still show the text of before: the
// watcher looks once a second. Read it again now, before anybody types; over text that is
// not saved, the question about it comes first.
@(private = "file")
@(optimization_mode = "favor_size")
wait_fresh :: proc(app: ^App, d: ^Document) {
	if save_run_of(d) != nil {return} // its landing looks at the file
	table_edit_settle(d)
	now := plat.file_stamp(d.path)
	if !now.ok || (plat.file_stamp_same(now, d.disk_stamp) && !d.disk_changed && !d.disk_gone) {return}
	if d.modified && (doc_edited(d) || d.recovered || d.src_damaged) {
		question_ask(app, Question{kind = .Reload}, d)
		return
	}
	reload_discarding(app, d)
}

// --- the tab goes ---------------------------------------------------------------------

// Right before the tab closes for good (close_now), or goes with its window: is the file on the disk what is in it?
@(optimization_mode = "favor_size")
wait_tab_closes :: proc(app: ^App, d: ^Document) {
	if d.waited == 0 {return}
	said := false
	for &c in app.waits {
		for &f in c.files {
			if f.gen != d.gen {continue}
			f.gen = 0
			there := save_same_file(d, f.path) == .Same
			// The disk is asked too: another program can have written the file in the last
			// second, and the caller would take that for the text of this tab.
			now := plat.file_stamp(f.path)
			same := plat.file_stamp_same(now, d.disk_stamp)
			if !there || doc_unsaved(d) || !same {c.not_saved = true}
			// What the person did not choose is said. (Text that is thrown away was asked about.)
			if said || (there && (same || doc_unsaved(d))) {continue}
			said = true
			name := filepath.base(f.path)
			if !there {
				app_note_program(app, fmt.tprintf("%s did not get this text, because it was saved in another file and not in %s.", wait_name(c.git), name))
			} else {
				what := "changed" if now.ok else "deleted"
				if c.git {
					app_note_program(app, fmt.tprintf("Git stopped, because another program %s %s right before you closed it.", what, name))
				} else {
					app_note_program(app, fmt.tprintf("The program that waited for %s got an error, because another program %s the file right before you closed it.", name, what))
				}
			}
		}
	}
}

// The callers with no file left get their answer. Called when the tab is gone.
@(optimization_mode = "favor_size")
waits_settle :: proc(app: ^App) {
	for i := len(app.waits) - 1; i >= 0; i -= 1 {
		c := &app.waits[i]
		left := false
		for f in c.files {left = left || f.gen != 0}
		if left {continue}
		plat.waiter_tell(&c.who, .Not_Saved if c.not_saved else .Not_Opened if c.not_opened else .Done)
		wait_drop(app, i)
		app.wait_ended = base.tick()
	}
	waits_count(app)
}

@(private = "file")
wait_drop :: proc(app: ^App, i: int) {
	c := app.waits[i]
	plat.waiter_free(&c.who)
	for f in c.files {delete(f.path)}
	delete(c.files)
	ordered_remove(&app.waits, i)
}

@(private = "file")
waits_count :: proc(app: ^App) {
	for d in app.docs {
		if d == nil {continue}
		d.waited = 0
		for c in app.waits {for f in c.files {if f.gen == d.gen {d.waited += 1}}}
	}
}

// How long a window that was started for a caller stays open with nothing in it. Git asks for
// one file after the other in a rebase.
WAIT_LINGER_MS :: 500

// Once per frame, after the questions (window_close_settle).
@(optimization_mode = "favor_size")
waits_frame :: proc(app: ^App, w: ^plat.Window) {
	if g_wait_started && wait_window_used(app) {g_wait_started = false}
	if len(app.waits) > 0 {
		for i := len(app.waits) - 1; i >= 0; i -= 1 {
			c := &app.waits[i]
			// The caller was ended: its files are ordinary tabs from now on.
			if plat.waiter_gone(&c.who) {
				wait_drop(app, i)
				g_wait_started = false
				continue
			}
			// A tab that went another way than close_now: nobody knows what is in the file.
			for &f in c.files {
				if f.gen != 0 && wait_doc(app, f.gen) == nil {f.gen, c.not_saved = 0, true}
			}
		}
		waits_settle(app)
		return
	}
	if !g_wait_started || app.wait_ended == {} {return}
	if notice_shows(app) {return} // a card can say why Git stopped
	if time.duration_milliseconds(time.tick_since(app.wait_ended)) >= WAIT_LINGER_MS && w.open_count == 0 && !question_active(app) {w.should_close = true}
}

// Does somebody use the window that was started for a caller for something else? Then it is
// theirs, and stays. While the caller waits: another tab, or Settings. (Find and a menu can be
// for the message itself.) After it: anything at all.
@(private = "file")
wait_window_used :: proc(app: ^App) -> bool {
	if app.sheet.open {return true}
	if len(app.waits) > 0 {
		for d in app.docs {if d != nil && d.waited == 0 {return true}}
		return false
	}
	if app.wait_ended == {} {return false} // the file is still on its way
	d := app_active(app)
	if app_live_count(app) != 1 || !tab_is_blank(d) || app_error_active(app) {return true}
	return len(d.undo) > 0 || len(d.redo) > 0 || d.find.active || app.palette.active || app.history.open || app.menu.root || menu_is_active(app)
}

// The window goes, and every question about a waited file is answered (window_close_request).
// Before the session is written, which then has none of the visitors. A tab that was open before
// anybody waited is the person's own: the callers hear of it, and it stays for the next start
// (window_close_discard reads it again when its text was given up).
@(optimization_mode = "favor_size")
waits_window_closes :: proc(app: ^App) {
	for {
		slot := -1
		for d, i in app.docs {if d != nil && wait_visitor(app, d) {slot = i}}
		if slot < 0 {break}
		close_now(app, slot)
	}
	for d in app.docs {if d != nil {wait_tab_closes(app, d)}}
	waits_settle(app)
}

// Nothing is left of it: the callers see the process end.
waits_free :: proc(app: ^App) {
	for len(app.waits) > 0 {wait_drop(app, len(app.waits) - 1)}
	delete(app.waits)
	app.waits = nil
}

// Is the tab here only because somebody waits for it?
wait_visitor :: proc(app: ^App, d: ^Document) -> bool {
	if d.waited == 0 {return false}
	for c in app.waits {for f in c.files {if f.gen == d.gen && f.was_open {return false}}}
	return true
}

wait_name :: proc(git: bool) -> string {return "Git" if git else "Another program"}

// Who waits for the tab, and for which file.
@(private = "file")
wait_of :: proc(app: ^App, d: ^Document) -> (git: bool, path: string) {
	for c in app.waits {for f in c.files {if f.gen == d.gen && (path == "" || c.git) {git, path = c.git, f.path}}}
	return
}

// What the close question says of it (question_view).
@(optimization_mode = "favor_size")
wait_question_body :: proc(app: ^App, d: ^Document) -> string {
	if git, _ := wait_of(app, d); git {return "Git is waiting for this file. If you close it without saving, your changes are lost and Git stops."}
	return "Another program is waiting for this file. If you close it without saving, your changes are lost, and that program gets an error."
}

// ...and the tear-off, which it refuses.
wait_stays_text :: proc(app: ^App, d: ^Document) -> string {
	git, _ := wait_of(app, d)
	return fmt.tprintf("This tab stays in this window, because %s is waiting for the file.", "Git" if git else "another program")
}

// THE BUTTON: the text goes into the file that the caller waits for, and the tab closes when
// it is there. After a Save as that is another file than the tab's own.
@(optimization_mode = "favor_size")
wait_save_close :: proc(app: ^App, d: ^Document, w: ^plat.Window) {
	if d == nil || d.waited == 0 {return}
	_, path := wait_of(app, d)
	needs := close_needs_prompt(d)
	if table_lost_due() {return}
	if !needs && same_file_name(d.path, path) && save_run_of(d) == nil {
		for x, i in app.docs {if x == d {close_now(app, i, w);return}}
	}
	save_request(app, d, strings.clone(path, context.temp_allocator), w, .Close_Tab)
}

// --- the row --------------------------------------------------------------------------

WAIT_LABEL :: "Save and close"

Wait_View :: struct {
	using R: ui.Wait_Row,
	words:   string, // whole, for a screen reader
	said:    string, // as drawn
}

wait_row_metrics :: proc() -> ui.Wait_Row_Metrics {
	return {h = sx(40), pad_x = sx(18), gap = sx(16), btn_h = sx(28), btn_pad = sx(14)}
}

// The room that the row takes under the title row: a part of doc_top_inset.
wait_row_h :: proc(d: ^Document) -> f32 {return sx(40) if d != nil && d.waited > 0 else 0}

// Where the tab's own part of the window begins: the filter bar, the panes, the bars.
view_top :: proc(d: ^Document) -> f32 {return CHROME_TOP + wait_row_h(d)}

// THE ONE PRODUCER: the draw, the press, the pointer, the focus ring and controls.odin.
@(optimization_mode = "favor_size")
wait_row_view :: proc(app: ^App, d: ^Document, text: ^plat.Text, W: f32) -> (V: Wait_View) {
	if app == nil || text == nil || d == nil || d.waited == 0 {return}
	V.R = ui.wait_row(CHROME_TOP, W, chrome_text_w(text, WAIT_LABEL, UI_PX, .UI_Semibold), wait_row_metrics())
	git, path := wait_of(app, d)
	name := wait_name(git)
	V.words = fmt.tprintf("%s is waiting for this file.", name)
	if !same_file_name(d.path, path) {V.words = fmt.tprintf("%s is still waiting for %s. This tab is another file now.", name, filepath.base(path))}
	V.said = V.words
	if chrome_text_w(text, V.said, UI_PX) > V.text.w {
		V.said = chrome_text_fit(text, fmt.tprintf("%s is waiting.", name), V.text.w, UI_PX)
	}
	return
}

// A press in the row (frame_footer_press). True: it was there, and is taken.
wait_row_press :: proc(app: ^App, window: ^plat.Window, text: ^plat.Text, d: ^Document) -> (cmd: Command_Id, taken: bool) {
	if !window.mouse_pressed {return}
	V := wait_row_view(app, d, text, f32(window.width))
	x, y := f32(window.mouse_x), f32(window.mouse_y)
	if !V.shown || !ui.rect_hit(V.row, x, y) {return}
	window.mouse_pressed, window.mouse_down = false, false
	return .Wait_Save_Close if ui.rect_hit(V.button, x, y) else .None, true
}

@(optimization_mode = "favor_size")
wait_row_draw :: proc(dl: ^rd.Draw_List, text: ^plat.Text, app: ^App, d: ^Document, w: f32) {
	V := wait_row_view(app, d, text, w)
	if !V.shown {return}
	rd.rect(dl, {pos = {V.row.x, V.row.y}, size = {V.row.w, V.row.h}, color = g_theme[.Accent_Wash]})
	rd.rect(dl, {pos = {V.row.x, V.row.y + V.row.h - hairline()}, size = {V.row.w, hairline()}, color = g_theme[.Border_Subtle]})
	if V.text.w > 0 {chrome_text(dl, V.said, V.text.x, chrome_baseline(text, V.text.y, V.text.h, UI_PX), UI_PX, g_theme[.Text_Primary])}
	b := V.button
	hot := ui.rect_hit(b, app.footer.px, app.footer.py)
	R6 := sx(6)
	rd.rect(dl, {pos = {b.x, b.y}, size = {b.w, b.h}, color = g_theme[.Accent_Hover if hot else .Accent], radius = {R6, R6, R6, R6}})
	label := chrome_text_fit(text, WAIT_LABEL, b.w - sx(8), UI_PX, .UI_Semibold)
	lw := chrome_text_w(text, label, UI_PX, .UI_Semibold)
	chrome_text(dl, label, f32(int(b.x + (b.w - lw) * 0.5 + 0.5)), chrome_baseline(text, b.y, b.h, UI_PX, .UI_Semibold), UI_PX, g_theme[.On_Accent], .UI_Semibold)
}
