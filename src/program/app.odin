// Layer: program — the open-document set and tab state. Documents are heap-boxed
// (new(Document)) so their addresses are STABLE: the index worker holds a pointer
// into its Document, and tab/active state references slot indices, so nothing may
// move a Document. `docs` is a slot array — a closed tab's slot goes nil and STAYS
// nil; it is never shifted, and app_add reclaims only a TRAILING nil (see its
// comment), so a hole with a live tab to its right persists until that tab
// closes too. Indices stay valid either way. (Per the tabs decision: stable
// addresses, plain slot indices, no generational handles until a job re-resolves
// a handle across a frame.)
package main

import filepath "src:pathname"
import "core:strings"
import "core:time"
import base "src:base"
import plat "src:platform"

App :: struct {
	docs:       [dynamic]^Document, // slot array; nil = empty slot (never shifts)
	active:     int, // slot index of the active document
	later:      Later_Tabs, // tabs of the last session whose files are still to be read (tab_later.odin)
	owed:       [dynamic]Owed_Store, // what may go once this window's session is saved (store_order.odin)
	mru:        [dynamic]int, // live slots, most-recently-active first
	// (tab_scroll, the rail's horizontal scroll, went with Hearth batch 3: the row
	// overflows into "+N" with the active tab in the last shown slot, the UI design.)
	menu:       Menu_State,
	// The column filter's generated dropdown rows (menu_filter_items). App-owned
	// because menu_open_target keeps the slice and a menu survives into the NEXT
	// frame's draw and hit-test -- a slice built on the frame's temp allocator
	// would dangle at that frame's free_all, which menu_open_target's own comment
	// spells out as the trap for exactly this shape of caller.
	filter_items: [dynamic]Menu_Item,
	filter_found: [dynamic]u64, // the values that have what was typed there, one bit each
	hide_items:   [dynamic]Menu_Item, // the list of the hidden texts (hide_list_items)
	settings:      Settings,
	// The Settings sheet (Hearth batch 8, settings_sheet.odin): a modal overlay
	// over the editor, not a tab. Settings and Font were tabs until then.
	sheet:         Sheet_State,
	history:       History_State,
	palette:    Palette, // command palette overlay (Ctrl+P)
	footer:     Footer_State, // the footer's hover, keyboard focus and flyout (footer.odin)
	// Find in All Tabs (find_all.odin): the find bar's scope chip. Per window,
	// off at launch, never saved -- find_scope is the only reader.
	find_all:   bool,
	find_more:  bool, // tabs are still to be counted by this thread (find_all_tick)
	all:        All_List, // the lines of all tabs in one list (all_list.odin)
	again:      Find_Again, // an F3 that waits for its search (find_again.odin)
	// Monotonic id stamped on each Document. The file watcher is the job the
	// header note anticipated — it re-resolves a slot across frames, so a slot
	// index alone is no longer enough to prove a result belongs to the document
	// that asked for it.
	next_gen:   u64,
	// Tab reorder: a tab is being dragged along the strip. tab_drag_slot follows
	// the dragged document as it swaps places (the slot changes each swap).
	// The tab rail was reached BY KEYBOARD and should draw its focus ring.
	//
	// Not the platform's kbd_nav, which latches on any key: typing a character
	// in the document is a keypress, so gating on it put a focus ring on the
	// active tab on every keystroke. Focus is about WHERE input is going, and a
	// character goes to the document. Set only by Ctrl+Tab / Ctrl+PgUp/PgDn,
	// cleared by anything that moves attention elsewhere.
	//
	// A stand-in for a real chrome focus model, which batch 14 needs anyway for
	// menus and the palette. When that exists this becomes one case of it.
	// How recently each command was run, as a monotonic counter rather than a
	// clock: the UI design 7 breaks ranking ties by "recency of use -- a palette that
	// learns beats a clever scorer", and the only question it has to answer is
	// which of two commands was used later. Not persisted; a session is the
	// right horizon for "what am I doing today".
	cmd_used:      [Command_Id]u32,
	cmd_clock:     u32,
	key_held:      Key_Held,
	kbd_tab_focus: bool,
	// Keyboard focus in the title row or the band (focus.odin, the UI design).
	// Zero: the keys are with the text, the find card or the footer.
	focus:         Focus_Id,
	// A message went away with the keyboard on it (focus_message_settle), and when.
	focus_lost:    bool,
	focus_lost_at: time.Tick,
	// The messages that have no room in a low window are shown over the text (tab_note_room).
	log_hint_gen:  u64, // the tab that has the hint about the filter; 0 = none (log_hint.odin)
	note_more:     bool,
	// The tooltip's timer: what the pointer rests on, and since when (tooltip.odin).
	tip:           Tip_State,
	// The preview's link under the pointer, and where it goes (link_click.odin).
	link_tip:      Link_Tip,
	tab_hold:      Tab_Hold,
	tab_drag:      bool,
	tab_drag_slot: int,
	// Where the press that began the drag landed, and whether the pointer has since
	// gone 4 px from it (the UI design: reorder with a 4 px threshold). Until it has,
	// a held tab neither moves nor draws as dragged -- a click that wobbles a pixel
	// is a click.
	tab_drag_x0:    i32,
	tab_drag_y0:    i32,
	tab_drag_moved: bool,
	// The notice card (notice.odin, Hearth batch 7): the one showing. Live from
	// notice_started until NOTICE_SECONDS later (timer pauses excluded) unless it
	// is an Error, which stays until closed or acted on; see app_notice_active.
	notice:         string,
	notice_started: time.Tick,
	notice_tick:    time.Tick, // the last frame notice_tick saw (the pause clock)
	notice_kind:    Notice_Kind, // zero is .Info, which is what every caller meant before this existed
	notice_id:      Notice_Id,
	notice_gen:     u64, // the tab the notice's actions run on (0: the active one)
	notice_tab:     Notice_Tab, // the tab it shows with
	notice_serial:  u64, // another number for each card that comes up
	notice_acts:    [2]Notice_Action,
	notice_n_acts:  int,
	// The one card of a backup-failure episode is up (backup_notice_settle,
	// decision D1: one card for the whole app, not one per tab), and its gen.
	backup_card:     bool,
	backup_card_gen: u64,
	backup_card_n:   int, // how many tabs the card describes
	// A text was read again under an edit in this frame: nothing else in the frame
	// edits either (commands.odin edit_may_begin). Off at the frame's end.
	edits_dropped:   bool,
	typed:           Typed_Held, // ...and what is typed until the typing pauses (typed_held.odin)
	notice_wait:    [dynamic]Notice_Waiting, // queued behind an Error
	// Files that did not open since the last frame said so (open_fails_say).
	open_failed:    [dynamic]Open_Failed,
	replaced:       [dynamic]Replaced_Tab, // what the Undo of the last "Replaced" notice takes back (find_undo.odin)
	replace_again:  [dynamic]Replaced_Tab, // ...and what it took back last
	// The footer's "Saved" (spec: a plain save shows no card).
	saved_started:  time.Tick,
	saved_on:       bool,
	// The question dialog's queue (question.odin, Hearth batch 7).
	question:       Question_State,
	// The window closes once the questions of its close are answered
	// (window_close_request), and the tab (by gen) the user was on before them.
	closing:        bool,
	close_from:     u64,
	// The last close or sign-out could not read whether the next start restores the
	// session (session_keep): taken as "no" until one can. Not in `settings`, which a
	// change of any other setting writes to the file.
	restore_unsure: bool,
	// The tabs answered "Close without saving" in this close (window_close_mark).
	close_marks:    [dynamic]Close_Mark,
	// Programs that wait for files of this window (waited.odin), and when the last one was
	// answered.
	waits:          [dynamic]Wait_Caller,
	wait_ended:     time.Tick,
	// The link an Open_Network question is about (trust.odin): its text lives here,
	// never in the question's POD payload.
	net_link:       Net_Link,
	// The manual update check (update.odin). At most one in flight; joined by
	// app_destroy below, because a network worker that outlives the window
	// writes into freed memory.
	update:         Update_Check,
	// The license key and the reminder's state (license.odin).
	license:        License_State,
	// File-backed tabs the user closed, oldest first (recent.odin): Ctrl+Shift+T
	// pops the newest. Persisted beside session.txt as closed.txt.
	closed:         [dynamic]Closed_Tab,
	// About's Graphics line (gfx_about_set, startup_gfx.odin): the adapter, and
	// whether it is software. Copied, not a pointer to the Gfx: the sheet reads
	// the App only. Empty until main sets it (the headless modes leave it so).
	gfx_about:      [192]u8,
	gfx_about_len:  int,
}

// A short-lived status-bar message's display window. Wall-clock, not a frame
// count: the frame loop blocks in window_wait_message for up to a second at a
// time while idle (main.odin), so "240 frames" stretched a few seconds into
// minutes whenever the app wasn't actively redrawing -- see the report on
// this finding. The zero Tick is always in the past (it predates process
// start), so a never-set notice_started reads as already-expired for free.
// The UI design: "Info and Success hide after 7 s" (it was 4 in the status line).
NOTICE_SECONDS :: 7.0

// The clock every frame-loop timer reads: the caret blink, the autosave debounce,
// the notices. Real time in a real launch. In a driven one (drive.odin) it is a
// virtual clock that moves only when the driver advances it, so two screenshots
// with no input between them are byte-identical and a notice stays up until a
// script lets it expire.
app_now :: proc() -> time.Tick {
	when NEWTPAD_TESTS {
		if g_driver.on {return drive_now(&g_driver)}
	}
	return base.tick()
}

app_since :: proc(t: time.Tick) -> time.Duration {return time.tick_diff(t, app_now())}

// What a notice IS, which decides where it is drawn and how long it lives. One
// severity on the existing transient rather than three parallel mechanisms --
// there is one message slot and this says what is in it.
//
// the UI design 13 asks for two things the old single kind could not express: "Saved
// for 1.5s in success, then gone" (a CELL, in the right group), and "errors take
// the whole bar in danger UNTIL DISMISSED. Nothing in this app should ever need
// a modal dialog." An error therefore has no timeout at all, which is the one
// thing a purely time-based notice cannot represent.
Notice_Kind :: enum u8 {
	Info, // the card, NOTICE_SECONDS, no icon
	Success, // the card with a check; "Saved" alone is the footer's cell instead
	Error, // the card with `alert`, until closed or acted on
}

// Post a notice (notice.odin decides whether it shows now or waits behind an
// Error). "Saved" with .Success is the footer's cell, not a card (spec: a
// plain save shows no card).
@(optimization_mode = "favor_size")
app_note :: #force_no_inline proc(a: ^App, msg: string, kind := Notice_Kind.Info) {
	if kind == .Success && msg == "Saved" {
		a.saved_started = app_now()
		a.saved_on = true
		return
	}
	notice_post(a, msg, kind)
}

// ...about the program and not about the tab in front, so it stays when the person goes to
// another tab.
app_note_program :: proc(a: ^App, msg: string) {notice_post(a, msg, .Info, .Program)}

// A failure that must not be missed, and must not be a modal dialog (spec:
// errors are not questions). Stays until closed or acted on.
@(optimization_mode = "favor_size")
app_error :: #force_no_inline proc(a: ^App, msg: string) {notice_post(a, msg, .Error)}

// Whether the transient notice is still within its display window. One proc
// so the draw call (main.odin) and anything asserting on it (test_modes.odin)
// share the same definition of "still showing" instead of the draw call
// re-deriving it inline, the way the frame-count version used to.
//
// .Info only. The other two kinds are drawn as cells or as the whole bar, and
// each has its own liveness question below -- asking this about a .Success would
// give it NOTICE_SECONDS instead3's 1.5, and asking it about an .Error
// would expire something the spec says stays until dismissed.
@(optimization_mode = "favor_size")
app_notice_active :: #force_no_inline proc(a: ^App) -> bool {
	return a.notice != "" && a.notice_kind != .Error && time.duration_seconds(app_since(a.notice_started)) < NOTICE_SECONDS
}

// Whether the footer's `Saved` cell is still showing. The design's 1.5s, not NOTICE_SECONDS.
@(optimization_mode = "favor_size")
app_saved_active :: proc(a: ^App) -> bool {
	return a.saved_on && time.duration_seconds(app_since(a.saved_started)) < SAVED_SECONDS
}

// Whether an error is holding the bar. No timeout by design.
app_error_active :: proc(a: ^App) -> bool {
	return a != nil && a.notice != "" && a.notice_kind == .Error
}

// Dismiss one. Returns whether there was anything to dismiss, so a caller that
// wants to CONSUME the click that cleared it can tell.
app_error_dismiss :: proc(a: ^App) -> bool {
	if !app_error_active(a) {return false}
	notice_next(a)
	return true
}

// Whether the palette, the history panel or an open menu is painted OVER the
// content this frame -- the same three flags main.odin's own click handling
// already gates on, each in its own place: menu_hit_test claims the bar and
// any dropdown, the palette block (:509) claims a click while app.palette.active,
// the history block (:540) claims one while app.history.open. Anything else
// that hit-tests content pixels -- the header's right-click gate is the first
// -- needs the same refusal for the same reason: an overlay drawn over the
// content means a coordinate in the content's space is being read from
// underneath something else, not the content itself. One proc so a second
// gate reads the definition rather than re-deriving it, and so a test can
// assert against the exact predicate production uses instead of a copy that
// can drift from it.
app_content_overlay_active :: proc(a: ^App) -> bool {
	return menu_is_active(a) || a.palette.active || a.history.open
}

// Swap the documents in two slots (tab reorder). Slot indices are referenced by
// `active`, `mru` and the watcher (via each doc's gen), so those move with the
// docs: active/mru are remapped here, and the watcher's gen check discards any
// in-flight result for a slot whose document changed.
app_swap_tabs :: proc(a: ^App, sa, sb: int) {
	if sa == sb || sa < 0 || sb < 0 || sa >= len(a.docs) || sb >= len(a.docs) {return}
	a.docs[sa], a.docs[sb] = a.docs[sb], a.docs[sa]
	switch a.active {
	case sa:
		a.active = sb
	case sb:
		a.active = sa
	}
	for &m in a.mru {
		switch m {
		case sa:
			m = sb
		case sb:
			m = sa
		}
	}
}

app_active :: #force_no_inline proc(a: ^App) -> ^Document {
	if a.active >= 0 && a.active < len(a.docs) {
		return a.docs[a.active]
	}
	return nil
}

@(optimization_mode = "favor_size")
app_live_count :: #force_no_inline proc(a: ^App) -> (n: int) {
	for d in a.docs {
		if d != nil {n += 1}
	}
	return
}

// Place a document after every live tab and return its slot.
//
// Tab order is an invariant, not a placement heuristic: the rail's display order
// is the order tabs were added, and the only thing that ever reorders it is an
// explicit user drag (app_swap_tabs). This used to reuse the first nil slot, so
// closing a middle tab and then opening a file put the new tab in the hole --
// the owner: "sometimes tabs get added in the middle of the tab list... it should
// always appear at the end if it was newly created, dragged in, or opened", and
// on seeing the diagnosis, "I don't want random order tabs, unacceptable."
//
// The `at_end` parameter that opted into the right behavior is GONE rather than
// defaulted: three of its four callers omitted it and got the wrong placement,
// and a parameter with one legal value is the next caller's chance to get it
// wrong again. Same for app_new_scratch's.
//
// Slots still never shift (see the header comment): a closed middle tab leaves a
// nil hole that stays a hole, so every live slot index -- a.active, a.mru,
// Watch_Entry.slot, Palette_Result.slot -- keeps meaning what it meant.
@(optimization_mode = "favor_size")
app_add :: proc(a: ^App, d: ^Document) -> int {
	a.next_gen += 1
	d.gen = a.next_gen // identifies this document across slot reuse
	// Trailing empty slots would still put it before live tabs; drop them first
	// so "end" really is the end. This is also what keeps `docs` from growing
	// without bound over a long session: closing and reopening the last tab
	// reclaims its slot, and only a hole with live tabs to its right persists.
	for len(a.docs) > 0 && a.docs[len(a.docs) - 1] == nil {
		pop(&a.docs)
	}
	append(&a.docs, d)
	diag_tab("add", len(a.docs) - 1, false, app_live_count(a))
	return len(a.docs) - 1
}

// Make `slot` active: reorder MRU and lazily start its line index on first view
// (so restoring N tabs doesn't spawn N index threads at once).
//
// A tab whose file is not read yet is read here. When that fails the tab is gone and the one
// in front stays there; open_fails_say says it.
@(optimization_mode = "favor_size")
app_activate :: proc(a: ^App, slot: int) {
	if slot < 0 || slot >= len(a.docs) || a.docs[slot] == nil || !tab_load_now(a, slot, asked = true) {
		return
	}
	if a.active != slot {diag_tab("activate", slot, true, app_live_count(a))}
	if d := a.docs[slot]; a.active == slot && d.find.all.on {find_close(d)} // the tab is asked for, and not the list over it
	// A preview selection being dragged belongs to the tab in front. Leaving it
	// mid-drag (Ctrl+Tab with the button held) would otherwise strand the latch
	// on a tab the frame no longer settles, and it would greet the next press
	// there as a drag already under way. app_active is nil for a slot app_close
	// has just freed, which is the one case with nothing to clear.
	if prev := app_active(a); prev != nil && a.active != slot {md_pdoc(prev).md_sel_drag, prev.fsel.drag, prev.fsel.dragging = false, false, false}
	// ...and an open grid cell on the tab being left is committed, the pending-edit
	// rule (table_edit_settle): every route to another tab -- Ctrl+Tab, a click on
	// the strip, opening a file, a new tab, the palette -- comes through here, so
	// the rule is enforced once rather than at each of them. Left open, the text sat
	// in a buffer nothing draws, and a later close or quit of that tab lost it.
	if prev := app_active(a); prev != nil && a.active != slot {table_edit_settle(prev)}
	// ...and an open CONTEXT menu closes:
	// its rows describe the tab being left, and a menu left up over a different
	// document is an invisible-target bug waiting for a pick. Every tab switch
	// comes through here -- Ctrl+Tab, the strip, a file handed over by Explorer --
	// so this is the one place that has to say it.
	if a.active != slot && a.menu.ctx {menu_close(a)}
	// ...and a file source's block cache (up to 8 MB) goes with the tab being left.
	if prev := app_active(a); prev != nil && a.active != slot {doc_deactivate(prev)}
	a.active = slot
	// move slot to MRU front
	for s, i in a.mru {
		if s == slot {
			ordered_remove(&a.mru, i)
			break
		}
	}
	inject_at(&a.mru, 0, slot)
	// lazy index start (idx.th stays nil until first activation)
	d := a.docs[slot]
	if d.idx.th == nil {
		doc_index_start(d)
	}
	if d.lex_idx.th == nil {
		lex_index_start(d) // no-op when the doc's lexer isn't stateful or the file is file-backed
	}
	// The history panel is one global surface showing whichever document is
	// active, but its selected row indexes THAT document's undo stack. Switching
	// tabs with the panel open left the old document's row number pointing into
	// the new document's history, so pressing Enter jumped it to an unrelated
	// state -- silently redoing edits that had been deliberately undone. Re-seat
	// the selection on the document now being shown.
	if a.history.open {
		a.history.sel = doc_history_current(d)
		a.history.top = 0 // the draw clamps this to bring the selection into view
	}
}

@(optimization_mode = "favor_size")
app_new_scratch :: proc(a: ^App) {
	d := new(Document)
	doc_new_into(d)
	d.wrap = a.settings.wrap_default
	app_activate(a, app_add(a, d))
}

// Apply the remembered per-family view to a newly opened document. Fresh opens
// only: session restore carries its own per-tab view state (session_restore
// builds its Documents directly via doc_open/doc_from_content and never calls
// this), and overriding that would silently change a view the user had
// deliberately left set on that specific file. The existing doc_can_* gating
// still applies, so a stored default can never force a view onto a file that
// cannot hold it -- a stray md_default cannot wedge a .txt into Split.
//
// Through doc_view_apply, not by writing doc.md_mode/doc.table here: this is the
// third caller that puts a view onto a Document, and open-coding the doc_can_*
// gates a second time is precisely the shape batch 6 exists to remove. It also
// silently omitted two of doc_view_apply's rules -- the markdown/grid mutual
// exclusion, and the top re-anchor -- which were inert only because the family
// defaults key on disjoint extensions and a fresh open has top == 0.
//
// `wrap` is NOT a family default; it comes from settings.wrap_default at open
// time (app_open_path/app_new_scratch) or from a restored session, so the
// document's current value is passed straight back through. table_delim is left
// 0 on purpose: doc_view_apply then chooses one, which the open-coded version
// never did -- a defaulted grid used to fall back to ',' with nothing recorded.
@(optimization_mode = "favor_size")
app_apply_view_defaults :: proc(a: ^App, doc: ^Document) {
	if doc == nil || doc.kind != .Text {return}
	// A guess never changes the view by itself: a type the CONTENT suggested
	// colors the file and opens the Ctrl+T gate, but a learned "open CSVs as a
	// grid" applies only to a type someone named -- the extension, the user, or
	// the user's remembered choice. A .txt that sniffs as CSV opens as text.
	if !doc_type_is_named(doc) {return}
	// table_header_mode is the FAMILY default here, on the same terms as
	// table_default beside it: a fresh open adopts what was learned, and
	// table_headerless_resolve turns Auto into the file's own answer when nothing
	// has been learned yet.
	// The reader's own family default.
	md := Md_Mode.Off
	switch doc_reader(doc) {
	case .Markdown:
		md = a.settings.md_default
	case .Html:
		md = a.settings.html_default
	case .None:
	}
	doc_view_apply(
		doc,
		Doc_View {
			wrap = doc.wrap,
			md_mode = md,
			table = a.settings.table_default,
			table_header_mode = a.settings.table_header_mode,
			// Per TYPE, learned by the toggle (fields.odin); doc_view_apply drops it
			// if the grid or a markdown view won.
			field_wrap = field_wrap_default(a, doc),
		},
	)
}

// Open `path` into a new tab and activate it. Returns false if the file couldn't
// be opened (no tab is added in that case).
//
// THE ONE WAY a file is opened for a person: Ctrl+O, the command line, a drop, a
// second launch, a link, Recent Files, Reopen Closed Tab. A failure is said from here
// (open_fails_say), with its reason, so no caller says it again.
//
// `visitor`: a file that another program waits for (waited.odin). Not for Recent Files, and it
// opens as text to write in, whatever the person's view of such files is.
@(optimization_mode = "favor_size")
app_open_path :: proc(a: ^App, path: string, visitor := false) -> bool {
	// already open? just activate it.
	for d, i in a.docs {
		if d != nil && d.path == path {
			app_activate(a, i)
			recent_add(path) // opened again: the front of Recent Files
			return true
		}
	}
	d := new(Document)
	why: plat.Open_Why
	if !doc_open_into(d, path, nil, &why) {
		free(d)
		append(&a.open_failed, Open_Failed{strings.clone(path), why})
		return false
	}
	if store_backup_is(path) {
		// Newtpad's own file (store_backup.odin): a copy, and never a tab of that file.
		doc_close(d)
		free(d)
		return store_backup_open(a, path)
	}
	if !visitor {app_apply_view_defaults(a, d)} // fresh open -- see the proc's own comment
	app_activate(a, app_add(a, d))
	// Recent Files (recent.odin). A failed write costs only the list entry.
	if !visitor {recent_add(d.path)}
	half_saved_open_say(a, d)
	if note := damaged_open_text(d); note != "" {notice_post(a, note, .Info, .Open_Damaged, gen = d.gen)}
	return true
}

// Close the tab in `slot`. Frees its Document. If it was active, activates the
// next MRU tab; if it was the last tab, opens a fresh scratch (the window never
// falls to an empty state — only the OS window-close exits).
//
// "The last tab" is a question about the STRIP, never about the MRU. They used to
// be treated as the same thing, and they are not: a tab that was app_add-ed but
// never activated is live and absent from the MRU. Session restore did exactly
// that for every tab but the active one, so closing the active tab after a
// relaunch emptied the MRU with N-1 restored tabs still open, opened an untitled
// tab, and -- that tab being the only MRU entry -- reopened it on every close
// after that. The MRU is a preference order; the live
// slots are the truth. Through app_activate, not `a.active = `, in both branches:
// a raw assignment skips the lazy index start, so a tab that had never been shown
// would come up with no line index and no lexer index.
@(optimization_mode = "favor_size")
app_close :: proc(a: ^App, slot: int) {
	if slot < 0 || slot >= len(a.docs) || a.docs[slot] == nil {
		return
	}
	diag_tab("close", slot, a.active == slot, app_live_count(a))
	app_drop(a, slot)
	if a.active != slot {return}
	for {
		next := app_next_tab(a, slot)
		if next < 0 {
			app_new_scratch(a) // the strip really is empty -> fresh scratch
			return
		}
		if tab_load_now(a, next) { // or it is gone too, and the next one is asked
			app_activate(a, next)
			return
		}
	}
}

// The half of a close that takes the tab out of the strip. The one in front is app_close's
// to choose.
@(optimization_mode = "favor_size")
app_drop :: proc(a: ^App, slot: int) {
	// A context menu on the document going away goes with it. Its target would be
	// refused anyway (found by gen, and this gen is about to have no document), but
	// a menu that can only refuse should not stay on screen.
	if a.menu.ctx && a.docs[slot].gen == a.menu.target.doc_gen {menu_close(a)}
	// So do its notices: "Try again" on a closed tab has nothing to save.
	notice_clear_gen(a, a.docs[slot].gen)
	doc_close(a.docs[slot])
	free(a.docs[slot])
	a.docs[slot] = nil
	for s, i in a.mru {
		if s == slot {
			ordered_remove(&a.mru, i)
			break
		}
	}
}

// Which tab comes to the front when the one in `slot` is gone; -1: there is none.
@(private = "file")
app_next_tab :: proc(a: ^App, slot: int) -> int {
	for s in a.mru {
		if s >= 0 && s < len(a.docs) && a.docs[s] != nil {return s}
	}
	// Nothing in the MRU is live, but the strip may still hold tabs: the
	// display neighbor, rightward first (what closing a browser tab
	// shows), then leftward.
	for s in slot + 1 ..< len(a.docs) {if a.docs[s] != nil {return s}}
	for s := slot - 1; s >= 0; s -= 1 {if a.docs[s] != nil {return s}}
	return -1
}

// Switch to the next (dir=+1) or previous (dir=-1) tab in slot order, wrapping.
@(optimization_mode = "favor_size")
app_switch_relative :: proc(a: ^App, dir: int) {
	live := make([dynamic]int, 0, len(a.docs), context.temp_allocator)
	for d, i in a.docs {
		if d != nil {append(&live, i)}
	}
	if len(live) <= 1 {
		return
	}
	cur := 0
	for s, i in live {
		if s == a.active {
			cur = i
			break
		}
	}
	app_activate(a, live[(cur + dir + len(live)) % len(live)])
}

// Switch to the `n`th tab of the strip, from 1; 0 is the last one. No such tab: nothing.
@(optimization_mode = "favor_size")
app_switch_to :: proc(a: ^App, n: int) {
	k, last := 0, -1
	for d, i in a.docs {
		if d == nil {continue}
		k += 1
		last = i
		if k == n {break}
	}
	if last >= 0 && (n == 0 || k == n) {app_activate(a, last)}
}

// Write every tab's open grid cell and leave it open, for the paths that end the window: the
// hot-exit session write is the only copy of an unsaved buffer, and a cell's typed
// text is not in the buffer until it commits (table_edit_settle).
app_settle_cell_edits :: proc(a: ^App) {
	for d in a.docs {table_edit_flush(d)}
}

app_destroy :: proc(a: ^App) {
	// First: the update worker writes into `a.update` and must not still be
	// running when this App's storage goes. Blocks for at most one WinHTTP
	// timeout — see update_stop.
	update_stop(&a.update)
	tabs_later_stop(a)
	store_owed_free(a)
	delete(a.sheet.search)
	a.sheet.search = nil
	for d in a.docs {
		if d != nil {
			doc_close(d)
			free(d)
		}
	}
	delete(a.docs)
	delete(a.mru)
	delete(a.palette.query)
	delete(a.palette.results)
	palette_recent_free(&a.palette)
	delete(a.notice)
	for w in a.notice_wait {delete(w.text)}
	delete(a.notice_wait)
	for f in a.open_failed {delete(f.path)}
	delete(a.open_failed)
	delete(a.replaced)
	delete(a.replace_again)
	all_list_free(&a.all)
	for &q in a.question.queue {question_free(&q)}
	delete(a.question.queue)
	delete(a.close_marks)
	waits_free(a)
	delete(a.typed.text)
	delete(a.typed.said)
	closed_destroy(a)
}

// The document's display name: the file's name, or for a text with no file its first
// words, or "Untitled" while it has none.
@(optimization_mode = "favor_size")
doc_display_name :: #force_no_inline proc(d: ^Document) -> string {
	if d.path != "" {
		return filepath.base(d.path)
	}
	// A text reopened from the Recovered folder (session.odin recovered_open).
	if d.recovered_title != "" {return d.recovered_title}
	if about_tab(d) {
		name, _ := about_doc_name(d.about)
		return name
	}
	if n := doc_text_name(d); n != "" {return n}
	return UNTITLED
}

// The tab label proper. The dirty marker used to be a "*" prepended HERE,
// which is exactly what the UI design 4.2 says not to do: it moves the point at which
// a long name truncates the moment a file becomes modified. It is now a mark the
// layout reserves room for on every tab (ui_tabs.odin).
tab_title :: proc(d: ^Document, allocator := context.temp_allocator) -> string {
	return strings.clone(doc_display_name(d), allocator)
}

// Two open tabs called `notes.md` are indistinguishable, and the filename is the
// only thing a tab shows. When a name repeats, both get their parent folder --
// BOTH, not just the later one, because disambiguating only the duplicate leaves
// the first tab looking like the canonical one.
//
// Compared on the display name rather than the path: two files with the same
// name in the same folder cannot happen, and two texts with no file and the same
// first words have no folder to tell them apart, so they are left alone rather
// than given a misleading suffix.
tab_name_ambiguous :: proc(a: ^App, d: ^Document) -> bool {
	if d == nil || d.kind != .Text || d.path == "" {return false}
	mine := doc_display_name(d)
	for o in a.docs {
		if o == nil || o == d || o.kind != .Text || o.path == "" {continue}
		if doc_display_name(o) == mine {return true}
	}
	return false
}

// The tab's label: the filename, plus its parent folder when that filename is
// open twice. The dirty marker is NOT here -- it lives in a reserved slot the
// layout keeps on every tab, so a file becoming modified never moves the point
// at which the label truncates.
@(optimization_mode = "favor_size")
tab_label :: proc(a: ^App, d: ^Document, allocator := context.temp_allocator) -> string {
	return tab_label_of(d, doc_display_name(d), tab_name_ambiguous(a, d), allocator)
}

// The labels of the tabs in `slots`, each as tab_label gives it. In one pass over the names:
// tab_label asks every other tab, and the title row, which is laid out some times in each
// frame, took 3 ms of it with 1,000 tabs.
tab_labels :: proc(a: ^App, slots: []int, labels: []string, allocator := context.temp_allocator) {
	names := make([]string, len(slots), allocator)
	count := make(map[string]int, len(slots), allocator)
	for s, i in slots {
		names[i] = doc_display_name(a.docs[s])
		if a.docs[s].path != "" {count[names[i]] += 1}
	}
	for s, i in slots {
		d := a.docs[s]
		labels[i] = tab_label_of(d, names[i], d.path != "" && count[names[i]] > 1, allocator)
	}
}

@(private = "file")
@(optimization_mode = "favor_size")
tab_label_of :: proc(d: ^Document, name: string, twice: bool, allocator := context.temp_allocator) -> string {
	name := strings.clone(name, allocator)
	if !twice {return name}
	parent := filepath.base(filepath.dir(d.path))
	if parent == "" || parent == "." {return name}
	return strings.concatenate({parent, "/", name}, allocator)
}
