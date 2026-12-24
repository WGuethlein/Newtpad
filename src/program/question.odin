// Layer: program -- THE QUESTION QUEUE: the in-app question dialog that replaced
// every Win32 message box a caller asked through.
//
// A message box BLOCKED inside its caller: ask, wait, act, all on one stack. An
// immediate-mode dialog cannot, so every caller is now split at the question:
//
//   1. the caller decides a question is needed and QUEUES it (question_ask) with
//      a typed continuation -- a Question_Kind tag and a small POD payload that
//      names its document BY GEN (never a pointer: the document may be closed and
//      its box freed before the answer comes), plus what the user was shown (the
//      document's revision, offset epoch and length at the ask);
//   2. the frame loop shows the head of the queue (one at a time, FIFO) and makes
//      the window modal to it (question_key / question_char / question_mouse);
//   3. the answer is RECORDED (st.answer) and acted on at ONE point per frame,
//      question_pump, which RE-VALIDATES the target before running the rest of
//      the caller (question_run): a document that has gone drops the question; a
//      document that changed since the ask (an append merged by a worker, an
//      external reload) re-asks rather than discarding text the user never saw.
//
// The invariants, each tested by questiontest (test_question.odin):
//   - Esc, the caption's close and a question dropped for any reason all take the
//     kind's SAFE answer, and no safe answer loses data.
//   - The default (focused) button is the primary unless the primary loses data,
//     in which case it is Cancel.
//   - A request for a question already queued (same kind, same document) queues
//     nothing: a second Ctrl+W, a held Ctrl+W, a double-click on the close glyph.
//   - While a question shows, the window takes no other input: no command runs,
//     no text is typed, no click lands behind the scrim. Workers, the watcher, the
//     autosave and the session snapshot all keep running (main.odin).
//   - WM_CLOSE while a question shows closes the window exactly as when none
//     shows: every queued question takes its safe answer (none runs), and the gate
//     (window_close_request) keeps every unsaved text for the next start, or asks
//     about the ones it cannot keep.
package main

import fmt "src:say"
import "core:slice"
import "core:strings"
import "core:time"
import base "src:base"
import rd "src:renderer"
import plat "src:platform"
import ui "src:ui"

Question_Kind :: enum u8 {
	None,
	Close_Tab, // request_close_tab on a tab with unsaved text (doc_unsaved)
	Reload, // .Reload on a tab with unsaved text
	Reopen_Encoding, // reopen_with_encoding on a tab with unsaved text
	Lossy_Encoding, // save_request: the encoding cannot hold some characters
	Save_Damaged, // save_request: the original changed before it was secured
	Save_Changed, // save_request: another program changed the file since Newtpad read it
	Replace_Tabs, // Replace all with Find in All Tabs on
	Open_Network, // link_follow: a link to a server that is not allowed (trust.odin, an earlier change)
	Delete_Copy, // half_saved_press: the whole text of a file that a stopped save damaged
}

// What was answered, by ROLE rather than by button index, so a kind's button
// order can change without changing what any answer does.
Question_Answer :: enum u8 {
	None,
	Primary,
	Other,
	Cancel,
}

// What a save started by a question does once it has written the file.
Save_After :: enum u8 {
	None,
	Close_Tab, // the close prompt's Save: close the tab the save was for
	Close_Window, // the same prompt while the window closes: the tab stays, for the next start
	Close_Both, // Ctrl+W during a save, and then the window's X
}

save_closes_tab :: proc(a: Save_After) -> bool {return a == .Close_Tab || a == .Close_Both}
save_closes_window :: proc(a: Save_After) -> bool {return a == .Close_Window || a == .Close_Both}

QUESTION_QUEUE_MAX :: 64

Question :: struct {
	kind:     Question_Kind,
	number:   int, // its own, also when it is asked again
	// The target document, BY GEN. 0 for the two questions that have none (Update;
	// Replace_Tabs names the active tab it was asked from).
	gen:      u64,
	// What the user was shown, captured at the ask. A destructive answer re-checks
	// these and re-asks when any moved (question_target_changed).
	revision: u64,
	epoch:    u64,
	length:   int,
	// Payload, per kind.
	enc:      base.Encoding, // Reopen_Encoding: the encoding asked for; Lossy: the document's
	lost:     int, // Lossy_Encoding: characters with no form in `enc`
	odd:      bool, // ...and the odd last byte of a UTF-16 file, which no other encoding has a place for
	// Lossy_Encoding, Save_Damaged, Save_Changed: where the save writes when that
	// is NOT the document's own path string (a Save As target the document cannot
	// give back; for the two Save_ kinds, another spelling of the document's own
	// file, data safety spec). Heap-owned, the exact bytes, never truncated;
	// "" means the document's path, read from the document by gen when the answer
	// runs (question_save_path). Freed with the question (question_free).
	target:   string,
	after:    Save_After,
	// Save_Changed: .That_One when the person was asked before in this save, about an older
	// version. Lossy_Encoding hands it on.
	over:     Save_Over,
	total:    int, // Replace_Tabs
	tabs:     int,
	partial:  bool,
	unread:   int, // Replace_Tabs: tabs whose files are not read yet (later_paused)
	// Replace_Tabs: what the number asked about was, frozen at the ask
	// (replace_tabs_ask): the query, and each tab counted, by gen, with its change
	// witness. Heap-owned like `target`; the answer replaces in exactly these tabs.
	// Open_Network: app.net_link's seq (the link's text is there, never here).
	key:      u64,
	set:      []Replace_Tab,
	// Save_Changed: the disk version the user is asked about. "Save over it"
	// agrees to overwrite THIS one (Document.save_over); a file changed again
	// while the question showed is asked about again. Plain data.
	stamp:    plat.File_Stamp,
	// Save_Changed: the file exists but could not be stat'd when asked (`stamp`
	// is then not ok). "Save over it" agrees to overwrite it while that holds.
	unreadable: bool,
	// Close_Tab: asked because the WINDOW closes (window_close_request), and why the
	// text cannot be kept.
	closing:    bool,
	// Close_Tab, Reload, Reopen_Encoding: a save of the file stopped in the middle, and the
	// Recovered folder has the text of it (half_saved.odin): what the file is now, or
	// .Fine. Asked for once, by question_ask.
	half:       Half_State,
	why:        Close_Risk,
}

// Is `q` part of a window close: one of its questions, or one that its Save raised?
question_closing :: proc(q: ^Question) -> bool {return q.closing || save_closes_window(q.after)}

Question_State :: struct {
	queue:   [dynamic]Question, // [0] is the one shown
	focus:   int, // the focused button (Enter answers it)
	hover:   int, // the button under the pointer, -1 for none
	answer:  Question_Answer, // recorded for queue[0]; acted on by question_pump
	// Driven (tools/drive): the dialog oracle has been asked about queue[0].
	consulted: bool,
	// The guard (question_ready): when queue[0] was shown, the keys down then, and
	// whether both conditions have been met since.
	opened_at: time.Tick,
	held:      plat.Held_Keys,
	armed:     bool,
	// ...and in real time, which input events carry (question_event).
	opened_real: time.Tick,
	// Answers question_pump acted on, for the tests: the kind and the answer.
	last_kind:   Question_Kind,
	last_answer: Question_Answer,
	asked:       int, // questions ever queued (tests)
	answered:    int, // questions ever answered or dropped
}

// --- asking -------------------------------------------------------------------

question_active :: proc(app: ^App) -> bool {return app != nil && len(app.question.queue) > 0}

// The question shown, or nil.
question_head :: proc(app: ^App) -> ^Question {
	if !question_active(app) {return nil}
	return &app.question.queue[0]
}

// Where a save answered through this question writes: the document's own path as
// it is NOW, unless the question carries a Save As target. Never a display string:
// the title's name comes from doc_display_name and is elided only when drawn
// (question_title_fit), and nothing drawn is ever handed to a save.
@(optimization_mode = "favor_size")
question_save_path :: #force_no_inline proc(q: ^Question, d: ^Document) -> string {
	p := q.target if q.target != "" else d.path
	assert(len(p) > 0 || d.path == "", "question_save_path: an empty save path")
	return strings.clone(p, context.temp_allocator) // doc_save_err frees doc.path
}

@(optimization_mode = "favor_size")
question_free :: proc(q: ^Question) {
	delete(q.target)
	q.target = ""
	delete(q.set)
	q.set = nil
}

// One tab a Replace_Tabs question counted.
Replace_Tab :: struct {
	gen:      u64,
	revision: u64,
	epoch:    u64,
	length:   int,
}

// Capture what the user is being asked about (the document's state now).
@(private = "file")
question_capture :: proc(q: ^Question, d: ^Document) {
	if d == nil {return}
	q.gen = d.gen
	q.revision = d.revision
	q.epoch = d.offset_epoch
	q.length = d.pt.length
}

// Queue a question. A question of the same kind for the same document already
// queued is not queued again (a second Ctrl+W queues nothing). Returns whether it
// was queued.
@(optimization_mode = "favor_size")
question_ask :: proc(app: ^App, q: Question, d: ^Document = nil) -> bool {
	if app == nil || q.kind == .None {return false}
	nq := q
	pieces_keep(d) // the words say what is kept
	if d != nil {question_capture(&nq, d)}
	for &o in app.question.queue {
		if o.kind == nq.kind && o.gen == nq.gen {return false}
	}
	if len(app.question.queue) >= QUESTION_QUEUE_MAX {return false}
	was_empty := len(app.question.queue) == 0
	if q.kind == .Close_Tab || q.kind == .Reload || q.kind == .Reopen_Encoding {
		if _, look, ok := half_saved_for(d); ok {nq.half = look.state}
	}
	// The caller's target is borrowed; the queue owns a copy of the exact bytes. A
	// target that IS the document's path is not stored: the answer reads it back.
	nq.target = ""
	if q.target != "" && (d == nil || q.target != d.path) {nq.target = strings.clone(q.target)}
	nq.set = slice.clone(q.set) if len(q.set) > 0 else nil
	// What a Save raises while the window closes is asked now, about the tab the user
	// has just answered for, not after the questions of the other tabs.
	app.question.asked += 1
	nq.number = app.question.asked
	if save_closes_window(nq.after) {
		inject_at(&app.question.queue, 0, nq)
		was_empty = true
	} else {
		append(&app.question.queue, nq)
	}
	if was_empty {question_opened(app)}
	return true
}

// The head changed: focus its default button, close what it would sit under.
@(private = "file")
@(optimization_mode = "favor_size")
question_opened :: proc(app: ^App) {
	st := &app.question
	st.answer = .None
	st.consulted = false
	st.hover = -1
	// The guard starts again for every question shown, the next in the queue too:
	// the Enter that answered the first is still down when the second appears.
	st.opened_at = app_now()
	st.opened_real = base.tick()
	st.held = plat.held_keys_now()
	st.armed = false
	if q := question_head(app); q != nil {
		v := question_view(app, q)
		st.focus = v.focus
		// "This tab" is the tab on screen: the question's target comes to the front
		// (the strip always shows the active tab, the UI design). Close Other Tabs
		// queues one question per edited tab, and each must sit over its own text,
		// not over the tab being kept.
		if _, slot := question_doc(app, q); slot >= 0 && slot != app.active {app_activate(app, slot)}
	}
	// A menu cannot stay open under a modal: its rows would still look live.
	menu_close(app)
	// Nor a tab drag: the dialog takes the mouse, so the strip
	// sees the button "up" in the next frame, and a drag already past the window
	// edge would tear the tab off with nobody having let go. It ends here, where
	// it is: no reorder past this point, never a tear-off.
	app.tab_drag = false
	app.tab_drag_moved = false
}

// --- what each question says (the UI design wording; the project notes' table) ----

Question_View :: struct {
	title:   string,
	// The title's file name, where it has one: a title that does not fit elides
	// THE NAME in its middle (question_title_fit), so "Save changes to" and the
	// name's two ends both stay.
	name:    string,
	body:    string,
	labels:  [ui.QUESTION_BUTTONS_MAX]string,
	answers: [ui.QUESTION_BUTTONS_MAX]Question_Answer,
	keys:    [ui.QUESTION_BUTTONS_MAX]rune, // each button's letter (question_char)
	// The choice loses data: its letter needs Alt, and Enter/Space reach it only
	// once the user has moved focus to it.
	destructive: [ui.QUESTION_BUTTONS_MAX]bool,
	n:       int,
	focus:   int, // the default button
	// Draw every button plain: no Accent fill on the first. For a question whose
	// every non-Cancel answer is a risk (Open_Network), a filled "Open" beside a
	// focused Cancel points the eye at the risky choice.
	plain:   bool,
	esc:     Question_Answer, // what Esc (and the caption's close) answers
	// The dialog oracle this kind answers to (tools/drive), and each oracle answer's
	// role -- so `dialog confirm_discard=discard` still means what it meant when the
	// question was a message box.
	oracle:  string,
}

// The document a question names, or nil when it has gone.
question_doc :: proc(app: ^App, q: ^Question) -> (^Document, int) {
	if q.gen == 0 {return nil, -1}
	for d, i in app.docs {
		if d != nil && d.gen == q.gen {return d, i}
	}
	return nil, -1
}

// The name a save question's title gives the file: the picked path's file name
// when the question carries one (another spelling of the tab's file, or a file
// whose identity could not be read: data safety spec), so the user reads the
// name they chose; else the tab's display name.
@(optimization_mode = "favor_size")
question_file_name :: proc(q: ^Question, tab_name: string) -> string {
	if q.target != "" {
		// The last component by hand: filepath.base reads `\\.\C:\dir\f` as a
		// volume name and gives the whole path back.
		if i := strings.last_index_any(q.target, `\/`); i >= 0 && i + 1 < len(q.target) {return q.target[i + 1:]}
		return q.target
	}
	return tab_name
}

@(private = "file")
question_half_body :: proc(s: Half_State) -> string {
	if s == .Damaged {return "The file on disk is damaged: its last save stopped in the middle. Its whole text stays in the Recovered folder. What you changed after that save is lost."}
	return "A save of this file stopped in the middle. The text of that save stays in the Recovered folder. What you changed after it is lost."
}

@(optimization_mode = "favor_size")
question_view :: proc(app: ^App, q: ^Question) -> (v: Question_View) {
	d, _ := question_doc(app, q)
	name := doc_name_said(d) if d != nil else "this tab"
	set :: proc(v: ^Question_View, labels: []string, answers: []Question_Answer, keys: []rune, destructive: []bool) {
		v.n = len(labels)
		for k in 0 ..< v.n {
			v.labels[k], v.answers[k], v.keys[k], v.destructive[k] = labels[k], answers[k], keys[k], destructive[k]
		}
	}
	// THE LETTERS. A destructive choice's letter is never one of the chords that can
	// summon its question: W (Ctrl+W) and S (Ctrl+S, Ctrl+Shift+S) summon Close_Tab,
	// Lossy_Encoding, Save_Damaged and Save_Changed.
	v.esc = .Cancel
	if d != nil {v.name = name}
	switch q.kind {
	case .None:
	case .Close_Tab:
		v.oracle = "confirm_discard"
		if d != nil && d.path == "" {
			v.title = fmt.tprintf("Save changes to %s?", name) if doc_text_name(d) != "" else "Save this text?"
			v.body = "This tab has text that is not saved in a file. If you close it without saving, the text is gone."
			set(&v, {"Save…", "Close without saving", "Cancel"}, {.Primary, .Other, .Cancel}, {'s', 'o', 'c'}, {false, true, false})
		} else if d != nil && (d.disk_gone || (d.disk_changed && !doc_edited(d))) {
			// Whether the text was edited or not (doc_unsaved): "your changes" is not
			// what is at stake. The same when another file came to that path since.
			v.title = fmt.tprintf("Keep the text of %s?", name)
			v.body = "The file was deleted or moved by another program. This tab may be the only copy." if d.disk_gone else "Another program replaced the file. This tab may be the only copy of the old text."
			set(&v, {"Save", "Don't save", "Cancel"}, {.Primary, .Other, .Cancel}, {'s', 'd', 'c'}, {false, true, false})
		} else {
			v.title = fmt.tprintf("Save changes to %s?", name)
			v.body = "If you close it without saving, your changes are lost."
			set(&v, {"Save", "Close without saving", "Cancel"}, {.Primary, .Other, .Cancel}, {'s', 'o', 'c'}, {false, true, false})
		}
		// A window close that asks about this tab and not about the others says why.
		// Not over the text for a file that is gone: that is the news there.
		if q.half != .Fine {
			v.body = question_half_body(q.half)
			if d != nil && d.path == "" {v.body = "This is the text of a save that stopped in the middle. A copy stays in the Recovered folder. What you changed in this tab is lost."}
		} else if d == nil || !(d.disk_gone || (d.disk_changed && !doc_edited(d))) {
			#partial switch q.why {
			case .Too_Large:
				v.body = "Newtpad cannot keep unsaved changes in a file this large. If you close without saving, they are lost."
			case .Backup_Failed:
				v.body = "Newtpad could not back up these changes. If you close without saving, they are lost."
			}
		}
		if d != nil && d.waited > 0 && q.half == .Fine && !d.disk_gone {v.body = wait_question_body(app, d)}
		if d != nil && pieces_held(d) {v.body = "Parts of this text are gone, because the file changed on disk. " + PIECES_STAY}
		v.focus = 0 // Save loses nothing
	case .Reload:
		v.oracle = "confirm_discard"
		v.title = fmt.tprintf("Reload %s from disk?", name)
		v.body = "Newtpad reads the file again. The changes you have not saved in this tab are lost." if q.half == .Fine else question_half_body(q.half)
		if d != nil && pieces_held(d) {v.body = "Newtpad reads the file again. " + PIECES_STAY}
		set(&v, {"Reload", "Cancel"}, {.Primary, .Cancel}, {'r', 'c'}, {true, false})
		v.focus = 1 // the primary loses data: Cancel has focus
	case .Reopen_Encoding:
		v.oracle = "confirm_reopen"
		v.title = fmt.tprintf("Reopen %s as %s?", name, enc_name(q.enc))
		v.body = "Newtpad reads the file again from disk. The changes you have not saved in this tab are lost." if q.half == .Fine else question_half_body(q.half)
		if d != nil && pieces_held(d) {v.body = "Newtpad reads the file again. " + PIECES_STAY}
		set(&v, {"Reopen", "Cancel"}, {.Primary, .Cancel}, {'r', 'c'}, {true, false})
		v.focus = 1
	case .Lossy_Encoding:
		v.oracle = "confirm_lossy_encoding"
		e := enc_name(q.enc)
		if q.lost == 0 {
			// Only the last byte. No "Save as UTF-8" beside another encoding: that leaves it
			// out as well.
			v.title = fmt.tprintf("The last byte cannot be saved as %s", e)
			v.body = fmt.tprintf("%s ends with half a character. It has no %s form and will be left out.", name, e)
			if q.enc == .UTF8 {set(&v, {"Save as UTF-8", "Cancel"}, {.Primary, .Cancel}, {'u', 'c'}, {true, false})} else {set(&v, {fmt.tprintf("Save as %s", e), "Cancel"}, {.Other, .Cancel}, {'d', 'c'}, {true, false})}
			v.focus = 1
			return
		}
		v.title = fmt.tprintf("Some text cannot be saved as %s", e)
		v.body = fmt.tprintf("%d character%s in %s %s no %s form and will be saved as \"%s\".", q.lost, "" if q.lost == 1 else "s", name, "has" if q.lost == 1 else "have", e, "?" if q.enc == .CP1252 else "\uFFFD")
		if q.odd {v.body = fmt.tprintf("%s The file also ends with half a character, which is left out in UTF-8 too.", v.body)}
		if q.enc == .UTF8 { // half pairs: there is no second encoding to offer
			set(&v, {"Save as UTF-8", "Cancel"}, {.Primary, .Cancel}, {'u', 'c'}, {true, false})
			v.focus = 1
			return
		}
		set(&v, {"Save as UTF-8", fmt.tprintf("Save as %s", e), "Cancel"}, {.Primary, .Other, .Cancel}, {'u', 'd', 'c'}, {false, true, false})
		v.focus = 0 // UTF-8 keeps every character
	case .Save_Damaged:
		v.oracle = "confirm_question"
		name = question_file_name(q, name)
		if d != nil {v.name = name}
		v.title = fmt.tprintf("%s changed on disk", name)
		v.body = "Newtpad could not keep a copy of the file before it changed, so parts of this tab may be missing. Save to a new file, or save over the changed one?"
		set(&v, {"Save as…", "Save over it", "Cancel"}, {.Primary, .Other, .Cancel}, {'a', 'o', 'c'}, {false, true, false})
		v.focus = 0 // a new file overwrites nothing
	case .Save_Changed:
		v.oracle = "confirm_question"
		name = question_file_name(q, name)
		if d != nil {v.name = name}
		v.title = fmt.tprintf("%s changed on disk", name)
		v.body = "Another program changed this file on disk. Save to a new file, or save over the changed one?"
		if q.over != .No {
			v.title = fmt.tprintf("%s changed on disk again", name)
			v.body = "Another program changed this file once more. Save to a new file, or save over whatever is in the file when the save is done?"
		}
		if q.unreadable {
			// The stat failed for a file that exists: nothing is known to have
			// changed, and saying so would be a guess.
			v.title = fmt.tprintf("%s could not be checked", name)
			v.body = "Newtpad could not read this file on disk, so another program may have changed it. Save to a new file, or save over it?"
		}
		set(&v, {"Save as…", "Save over it", "Cancel"}, {.Primary, .Other, .Cancel}, {'a', 'o', 'c'}, {false, true, false})
		v.focus = 0 // a new file overwrites nothing
	case .Replace_Tabs:
		v.oracle = "confirm_question"
		v.title = fmt.tprintf("Replace %s%s %s in %s?", count_text(q.total), "+" if q.partial else "", "match" if q.total == 1 && !q.partial else "matches", count_noun(q.tabs, "tab", "tabs"))
		v.body = "Each tab gets one undo step for its changes."
		if a := app_active(app); hide_on(a) {
			v.body = HIDE_ASK + " Each tab gets one undo step for its changes."
		} else {
			for x in app.docs {if x != a && hide_on(x) {v.body = HIDE_ASK_OTHER + " Each tab gets one undo step for its changes."}}
		}
		if q.unread > 0 {
			// In place of the undo sentence: the card has three lines.
			rest := strings.trim_suffix(v.body, "Each tab gets one undo step for its changes.")
			v.body = strings.trim_space(fmt.tprintf("%s not read yet%s. Newtpad replaces the matches there too. %s", "1 tab is" if q.unread == 1 else fmt.tprintf("%d tabs are", q.unread), "" if start_careful() else ", because memory is short", rest))
		}
		set(&v, {"Replace all", "Cancel"}, {.Primary, .Cancel}, {'r', 'c'}, {false, false})
		v.focus = 0 // undoable
	case .Delete_Copy:
		v.oracle = "confirm_question"
		// `target` is the copy's own name, "<date> <time> <number> <name>.txt".
		if n, ok := recovered_shape(q.target); ok {name = n}
		v.name = name
		v.title = fmt.tprintf("Delete the copy of %s?", name)
		v.body = "No other file has the whole text of that save, and the file on disk stays as it is. Open tabs keep their text."
		set(&v, {"Delete", "Keep"}, {.Primary, .Cancel}, {'d', 'k'}, {true, false})
		v.focus = 1
	case .Open_Network:
		// Open and Always send the user's sign-in to that computer: they are
		// marked destructive (Alt+letter only; Enter reaches them only once focused),
		// and Cancel has focus.
		v.oracle = "confirm_network"
		host := net_link_host(app)
		v.name = host
		v.title = fmt.tprintf("Open a link to %s?", host)
		v.body = fmt.tprintf("To open the link, Windows sends your sign-in to %s. If you select Always open, pictures from it also show with no question. Open it only if you trust this computer.", host)
		set(&v, {"Open", fmt.tprintf("Always open from %s", host), "Cancel"}, {.Primary, .Other, .Cancel}, {'o', 'a', 'c'}, {true, true, false})
		v.focus = 2
		v.plain = true
	}
	return
}

// The oracle's answer string, as a role for this kind. Each kind keeps the
// meaning its message box gave the answer (the project notes' table).
question_oracle_role :: proc(q: ^Question, ans: string) -> Question_Answer {
	switch q.kind {
	case .None:
	case .Close_Tab:
		switch ans {
		case "save":
			return .Primary
		case "discard":
			return .Other
		}
	case .Reload:
		// The message box asked "Save changes?" and only No reloaded; Yes did
		// nothing at all. So save and cancel are both Cancel.
		if ans == "discard" {return .Primary}
	case .Reopen_Encoding:
		if ans == "yes" {return .Primary}
	case .Lossy_Encoding:
		switch ans {
		case "utf8":
			return .Primary
		case "anyway":
			return .Other
		}
	case .Save_Damaged, .Save_Changed:
		// Yes saved over the changed file; No went to Save As. Save_Changed had no
		// message box; it answers to the same oracle words as its twin.
		switch ans {
		case "yes":
			return .Other
		case "no":
			return .Primary
		}
	case .Replace_Tabs, .Delete_Copy:
		if ans == "yes" {return .Primary}
	case .Open_Network:
		switch ans {
		case "open":
			return .Primary
		case "always":
			return .Other
		}
	}
	return .Cancel
}

// --- input: the window is modal to the question -------------------------------

// THE GUARD. A question can appear under keys that were meant for something else:
// Ctrl+W summons the close question while W is still down (and auto-repeating), a
// second Ctrl+W lands a few ms after Ctrl came up, an Enter typed into the text
// arrives as the question opens. None of those is an answer. So the question takes
// no key and no character (Esc excepted: it only ever cancels) until
//   - QUESTION_GUARD of real time has passed since it opened (app_now: the driver's
//     virtual clock in a driven run, so tests decide it), AND
//   - every key that was down when it opened has come up,
// and it never takes an auto-repeat. A click is taken after QUESTION_GUARD alone.
QUESTION_GUARD :: 250 * time.Millisecond

@(optimization_mode = "favor_size")
question_ready :: proc(app: ^App) -> bool {
	st := &app.question
	if st.armed {return true}
	if app_since(st.opened_at) < QUESTION_GUARD {return false}
	if plat.held_keys_release(&st.held) {return false}
	st.armed = true
	return true
}

// A key while the question shows. Every key is the question's: nothing reaches
// the keymap behind it.
question_key :: proc(app: ^App, ev: plat.Key_Event, repeat := false) {
	q := question_head(app)
	if q == nil {return}
	st := &app.question
	v := question_view(app, q)
	if v.n == 0 || repeat {return}
	if ev.key == .Escape {
		st.answer = v.esc
		return
	}
	if !question_ready(app) {return}
	#partial switch ev.key {
	case .Enter:
		st.answer = v.answers[clamp(st.focus, 0, v.n - 1)]
	case .Tab:
		st.focus = (st.focus + (v.n - 1 if ev.shift else 1)) % v.n
	case .Left:
		st.focus = max(st.focus - 1, 0)
	case .Right:
		st.focus = min(st.focus + 1, v.n - 1)
	}
}

// A typed character: Space activates the focused button; a button's letter
// answers it -- bare for a choice that loses nothing (spec's "without Alt"),
// Alt+letter only for a destructive one (discard, reload, reopen, a lossy save,
// save over), whose letter is never the letter of a chord that summons its
// question. Everything else is swallowed. `alt`: it came as WM_SYSCHAR.
@(optimization_mode = "favor_size")
question_char :: proc(app: ^App, r: rune, alt := false, repeat := false) {
	q := question_head(app)
	if q == nil {return}
	st := &app.question
	v := question_view(app, q)
	if v.n == 0 || repeat || !question_ready(app) {return}
	if r == ' ' && !alt {
		st.answer = v.answers[clamp(st.focus, 0, v.n - 1)]
		return
	}
	lr := lower_rune(r)
	for k in 0 ..< v.n {
		if v.keys[k] == lr {
			if v.destructive[k] && !alt {return}
			st.answer = v.answers[k]
			return
		}
	}
}

// The dialog, laid out: the one producer every consumer reads.
@(optimization_mode = "favor_size")
question_layout_for :: proc(app: ^App, text: ^plat.Text, W, H: f32) -> (L: ui.Question_Layout, v: Question_View) {
	q := question_head(app)
	if q == nil {return}
	v = question_view(app, q)
	in_ := ui.Question_In {
		win    = {0, 0, W, H},
		body   = v.body,
		n      = v.n,
		strong = 0,
	}
	for k in 0 ..< v.n {in_.labels[k] = v.labels[k]}
	L = ui.question_layout(in_, question_metrics(), chrome_metrics(text, 0, 0, 0, 0))
	return
}

question_metrics :: proc() -> ui.Question_Metrics {
	return {
		w_max = sx(440), side = sx(16), margin = sx(8), pad_t = sx(22), pad_x = sx(22), pad_b = sx(18),
		title_h = sx(22), body_gap = sx(8), line_h = sx(20), btn_gap_y = sx(20), btn_h = sx(30),
		btn_pad = sx(14), btn_gap = sx(8), top_frac = 0.4,
	}
}

// The pointer while the question shows: hover a button, a press on a button
// answers it, any other press (the scrim, the card's padding, a tab, the text)
// is eaten. Middle and right presses and the wheel are eaten too. The title
// bar's drag area and caption buttons are Windows' (non-client) and still work.
question_mouse :: proc(app: ^App, window: ^plat.Window, text: ^plat.Text) {
	if !question_active(app) {return}
	st := &app.question
	L, v := question_layout_for(app, text, f32(window.width), f32(window.height))
	// `b` is the press point (Window.mouse_x moves only on a press or a drag); the
	// hover is where the pointer is now.
	b, _ := ui.question_hit(L, f32(window.mouse_x), f32(window.mouse_y))
	cx, cy := plat.window_cursor_client(window)
	st.hover, _ = ui.question_hit(L, f32(cx), f32(cy))
	// A press in the guard's first QUESTION_GUARD is not an answer either: the
	// second click of a double-click on the close glyph, already on its way.
	if window.mouse_pressed && b >= 0 && b < v.n && app_since(st.opened_at) >= QUESTION_GUARD && !question_too_early(app, window.press_at) {
		st.focus = b
		st.answer = v.answers[b]
	}
	window.mouse_pressed = false
	window.mouse_middle_pressed = false
	window.mouse_right_pressed = false
	// A drag held when the question opened (a selection, a scrollbar) ends: it
	// would otherwise go on moving the text under the scrim.
	window.mouse_down = false
	window.scroll_delta = 0
}

// Was the key or the button pressed before the question was there, or in the guard's time?
// Then it was meant for something else, however late it is handled: a window that hangs,
// or a backlog of input, can keep it for longer than the guard.
question_too_early :: proc(app: ^App, at: time.Tick) -> bool {
	return at != {} && time.tick_diff(app.question.opened_real, at) < QUESTION_GUARD
}

// One input event while a question shows: all of them are its own, and nothing goes on
// to what is behind it (frame_input asks this first).
//
// Esc is taken at any time: it only cancels.
question_event :: proc(app: ^App, ev: plat.Input_Event) {
	if !question_active(app) {return}
	if question_too_early(app, ev.at) && !(ev.kind == .Key && ev.key == .Escape) {return}
	switch ev.kind {
	case .Key:
		question_key(app, ev.ev, ev.repeat)
	case .Char:
		question_char(app, ev.r, false, ev.repeat)
	case .Sys_Char:
		// Alt+letter: every button's letter, and the only way a letter reaches a
		// destructive one.
		question_char(app, ev.r, true, ev.repeat)
	case .Alt_Tap, .Focus_Lost:
	}
}

// Has the question shown its answer already? The answer runs at the frame's one point
// for it (question_pump); until then no further input may change it, or reach what
// the answer is about to change.
question_answered :: proc(app: ^App) -> bool {return question_active(app) && app.question.answer != .None}

// Answer the question shown, as a test or the driver would. The answer is acted
// on by the next question_pump.
question_answer :: proc(app: ^App, a: Question_Answer) {
	if question_active(app) {app.question.answer = a}
}

// --- acting on the answer: ONE point per frame ----------------------------------

// Run the answer recorded for the question shown (if any), then show the next.
// The driver's oracle answers here too, so a driven key press that asks and the
// answer it queued resolve in the same frame -- what the message box did. A run
// may queue the next question of a chain (close -> save -> encoding); the loop
// takes those as well, bounded so a misbehaving chain cannot spin the frame.
question_pump :: proc(app: ^App, w: ^plat.Window) {
	// The window is closing (WM_CLOSE in this frame's message batch). Every question
	// takes its safe answer and NONE runs -- not even an answer the same batch
	// recorded (a key or a click that arrived with the close). The gate then keeps
	// every buffer as it is, or asks (window_close_request).
	if w != nil && w.should_close {
		question_drop_all(app)
		return
	}
	for _ in 0 ..< 16 {
		q := question_head(app)
		if q == nil {return}
		st := &app.question
		// A target that has gone while its question showed: dropped, as Cancel.
		if q.gen != 0 && q.kind != .Replace_Tabs {
			if d, _ := question_doc(app, q); d == nil {
				question_pop(app, .Cancel)
				continue
			}
		}
		// A close's question whose tab has nothing unsaved any more: its file came back
		// while the question waited. There is nothing to decide, because a tab is clean
		// only when its text is the text of its file: another file at that path leaves
		// the tab as it is, and the question with it (doc_merge_disk_change).
		if q.closing {
			if d, _ := question_doc(app, q); !doc_unsaved(d) {
				question_pop(app, .None)
				continue
			}
		}
		when NEWTPAD_TESTS {
			if st.answer == .None && !st.consulted {
				st.consulted = true
				v := question_view(app, q)
				if ans, driven := plat.drive_dialog_consult(v.oracle, strings.concatenate({v.title, "\n\n", v.body}, context.temp_allocator)); driven {
					if ans != "hold" {st.answer = question_oracle_role(q, ans)}
				}
			}
		}
		if st.answer == .None {return}
		a := st.answer
		qc := q^ // the run may queue more, which can move the array
		qc.target = strings.clone(q.target, context.temp_allocator) // question_pop frees the queue's
		qc.set = slice.clone(q.set, context.temp_allocator) if len(q.set) > 0 else nil
		question_pop(app, a)
		question_run(app, &qc, a, w)
	}
}

@(private = "file")
@(optimization_mode = "favor_size")
question_pop :: #force_no_inline proc(app: ^App, a: Question_Answer) {
	st := &app.question
	if len(st.queue) == 0 {return}
	st.last_kind, st.last_answer = st.queue[0].kind, a
	st.answered += 1
	question_free(&st.queue[0])
	ordered_remove(&st.queue, 0)
	question_opened(app)
}

// Drop every queued question with its safe answer, running none: the window is
// closing, a close ended with Cancel, or a test. All at once: one by one would bring
// each one's tab to the front on the way.
@(optimization_mode = "favor_size")
question_drop_all :: #force_no_inline proc(app: ^App) {
	st := &app.question
	if len(st.queue) == 0 {return}
	st.last_kind, st.last_answer = st.queue[len(st.queue) - 1].kind, .Cancel
	st.answered += len(st.queue)
	for &q in st.queue {question_free(&q)}
	clear(&st.queue)
	question_opened(app)
}

// Has the document changed since the question was asked? Then a destructive
// answer is not the answer to what the user saw.
question_target_changed :: proc(q: ^Question, d: ^Document) -> bool {
	return d.revision != q.revision || d.offset_epoch != q.epoch || d.pt.length != q.length
}

// Queue the same question again, at the FRONT, with the document as it is now.
@(private = "file")
@(optimization_mode = "favor_size")
question_reask :: proc(app: ^App, q: ^Question, d: ^Document) {
	nq := q^
	nq.target = strings.clone(q.target) if q.target != "" else ""
	nq.set = slice.clone(q.set) if len(q.set) > 0 else nil
	question_capture(&nq, d)
	app.question.asked += 1
	nq.number = app.question.asked
	inject_at(&app.question.queue, 0, nq)
	question_opened(app)
	app_note(app, "The tab changed while the question was open, so it is asked again.")
}

// THE CONTINUATIONS. Each re-resolves its document by gen; a document that has
// gone is dropped without a word (there is nothing left to act on).
question_run :: proc(app: ^App, q: ^Question, a: Question_Answer, w: ^plat.Window) {
	d, slot := question_doc(app, q)
	if a == .Cancel || a == .None {
		if question_closing(q) {window_close_stop(app, slot)}
		return
	}
	// A save this question starts, and the Save as dialog of one: while the window
	// closes, a save that did not happen ends the close (window_close_stop).
	save :: proc(app: ^App, q: ^Question, d: ^Document, slot: int, path: string, w: ^plat.Window, skip_damaged := false, skip_lossy := false, over := Save_Over.No) {
		after := Save_After.Close_Window if q.closing else q.after
		if save_request(app, d, path, w, after, skip_damaged, skip_lossy, over) == .Failed && question_closing(q) {window_close_stop(app, slot)}
	}
	save_as_path :: proc(app: ^App, q: ^Question, d: ^Document, slot: int, w: ^plat.Window) -> (path: string, ok: bool) {
		path, ok = plat.file_save_dialog(w.hwnd if w != nil else nil, save_as_name(d))
		if !ok && question_closing(q) {window_close_stop(app, slot)}
		return
	}
	switch q.kind {
	case .None:
	case .Close_Tab:
		if d == nil {return}
		switch a {
		case .Primary:
			p := d.path
			if p == "" {
				np, ok := save_as_path(app, q, d, slot, w)
				if !ok {return}
				p = np
			} else {
				p = strings.clone(p, context.temp_allocator) // doc_save_err frees doc.path
			}
			q.after = .Close_Tab
			save(app, q, d, slot, p, w)
		case .Other:
			if !close_needs_prompt(d) {
				if !q.closing {close_now(app, slot, w)}
				return
			}
			if question_target_changed(q, d) {
				question_reask(app, q, d)
				return
			}
			if q.closing {window_close_mark(app, d)} else {close_now(app, slot, w)}
		case .Cancel, .None:
		}
	case .Reload:
		if d == nil || a != .Primary {return}
		if d.modified && question_target_changed(q, d) {
			question_reask(app, q, d)
			return
		}
		if !reload_discarding(app, d) {
			app_error(app, fmt.tprintf("Could not reload %s. The file could not be read.", doc_display_name(d)))
		}
	case .Reopen_Encoding:
		if d == nil || a != .Primary {return}
		if d.modified && question_target_changed(q, d) {
			question_reask(app, q, d)
			return
		}
		reopen_with_encoding(app, d, w, q.enc, true)
	case .Lossy_Encoding:
		if d == nil {return}
		p := question_save_path(q, d)
		if q.over == .Dialog {d.save_over, d.save_over_unreadable = q.stamp, q.unreadable}
		switch a {
		case .Primary:
			// Keep the text, change the container. A BOM would surprise anything
			// parsing this file, so it is written BOM-less.
			//
			// Half a surrogate pair has no form in UTF-8 either. Asked about that one already
			// (q.enc): U+FFFD, as the question said. Else the save asks.
			asked := q.enc == .UTF8
			if asked && !doc_halves_replace(d) {
				d.no_memory = true
				if question_closing(q) {window_close_stop(app, slot)}
				return
			}
			d.enc = .UTF8
			d.had_bom = false
			doc_modified_settle(d) // the file holds it in the old encoding until the save below lands
			save(app, q, d, slot, p, w, skip_damaged = true, skip_lossy = asked || doc_save_lost(d) - int(doc_odd_lost(d)) <= 0, over = q.over)
		case .Other:
			// The loss was chosen with its count in front of the user: a count that
			// has moved since is not the one they chose.
			if question_target_changed(q, d) {
				save(app, q, d, slot, p, w, skip_damaged = true, over = q.over)
				return
			}
			save(app, q, d, slot, p, w, skip_damaged = true, skip_lossy = true, over = q.over)
		case .Cancel, .None:
		}
	case .Save_Damaged:
		if d == nil {return}
		switch a {
		case .Primary:
			np, ok := save_as_path(app, q, d, slot, w)
			if !ok {return}
			// Asks again only if the user picked the same file after all.
			save(app, q, d, slot, np, w)
		case .Other:
			// Asked only for a save onto the document's own file (save_same_file):
			// the path the user picked when it was another spelling of it (an
			// alias, or an identity that could not be read), else the document's,
			// read now. The stat is of the file the save writes, so the agreement
			// below is about that file. "Save over the changed one" also answers
			// the changed-on-disk stage: the user agreed to overwrite the file as
			// it is now, so that stage does not ask a second question about the
			// same fact.
			p := question_save_path(q, d)
			s, why := plat.file_stamp_why(p)
			d.save_over, d.save_over_unreadable = s, !s.ok && why == .Other
			save(app, q, d, slot, p, w, skip_damaged = true, over = .That_One)
		case .Cancel, .None:
		}
	case .Save_Changed:
		if d == nil {return}
		switch a {
		case .Primary:
			np, ok := save_as_path(app, q, d, slot, w)
			if !ok {return}
			// The same file picked again is asked about again (the stage runs).
			save(app, q, d, slot, np, w)
		case .Other:
			// The first time, the stage runs again and passes only while the disk is still
			// the version the user was shown. Changed again, under the question or while the
			// save ran, it asks once more, and that answer counts for whatever is there.
			d.save_over, d.save_over_unreadable = q.stamp, q.unreadable
			save(app, q, d, slot, question_save_path(q, d), w, skip_damaged = true, over = .Any if q.over != .No else .That_One)
		case .Cancel, .None:
		}
	case .Replace_Tabs:
		if a != .Primary {return}
		ad := app_active(app)
		if ad == nil || ad.gen != q.gen || !find_scope(app).on || find_query_key(ad) != q.key {
			app_note(app, "Nothing was replaced: the search changed while the question was open.")
			return
		}
		// A counted tab that changed (an append, a reload) or went: the number the
		// user confirmed is not this one. Asked again, with the tabs as they are.
		for t in q.set {
			changed := true
			for d in app.docs {
				if d != nil && d.gen == t.gen {
					// A large tab whose file was replaced is read again here, before the first
					// tab is touched, and is then one that changed.
					if doc_source_fresh(d) == .Gone {
						edit_refused_note(app, d, .Gone)
						return
					}
					changed = d.revision != t.revision || d.offset_epoch != t.epoch || d.pt.length != t.length
					break
				}
			}
			if changed {
				app_note(app, "A tab changed while the question was open, so it is asked again.")
				replace_tabs_start(app, ad)
				return
			}
		}
		replace_all_tabs_run(app, q.set)
	case .Open_Network:
		link_net_answer(app, q, d, a)
	case .Delete_Copy:
		if a == .Primary {half_saved_delete(app, q.target)}
	}
}

// Close a tab whose question is answered (or that needed none). Ctrl+Shift+T can
// bring a file-backed tab back (recent.odin), reopened from disk: discarded edits
// stay discarded.
//
// The window goes with its last tab when another Newtpad window is open; the only window keeps an empty tab. By the ordinary close: the gate
// (window_close_request) has the last word, and the store ends as after the X. `w` nil:
// the caller closes the window itself, or has none.
@(optimization_mode = "favor_size")
close_now :: proc(app: ^App, slot: int, w: ^plat.Window = nil) {
	if slot < 0 || slot >= len(app.docs) || app.docs[slot] == nil {return}
	// A Recovered tab the user closed (session.odin recovered_open): the answer
	// discarded the text or it is saved, so its copy in the Recovered folder goes
	// too, or it would come back at every start. Only here: a tear-off and the
	// exit close through app_close, and keep it.
	if app.docs[slot].recovered_file != "" {recovered_release(app, app.docs[slot])}
	slot_no := app.docs[slot].backup_slot
	half_saved_let_go(app.docs[slot])
	half_saved_open_say(app, app.docs[slot]) // before the tab goes: which file it was
	if !wait_visitor(app, app.docs[slot]) {closed_push(app, app.docs[slot])}
	wait_tab_closes(app, app.docs[slot])
	last := app_live_count(app) == 1
	app_close(app, slot)
	backup_drop(slot_no) // after the workers that could write it
	waits_settle(app) // the program that waited for the file goes on now
	// Not under an Error that is not read yet, or the message would go with the window.
	if last && !app_error_active(app) && plat.instance_other_window(w) {w.should_close = true}
}

// --- paint ------------------------------------------------------------------------

// The title as drawn in `w`: whole when it fits; otherwise the file name in it is
// elided in ITS middle, the words around it kept ("Save changes to a-very…final.txt?").
// A title with no name, or too narrow a card for the words alone, elides in the
// middle as a whole.
question_title_fit :: proc(text: ^plat.Text, v: Question_View, w: f32) -> string {
	if chrome_text_w(text, v.title, UI_TITLE_PX, .UI_Semibold) <= w {return v.title}
	if v.name != "" {
		if i := strings.index(v.title, v.name); i >= 0 {
			pre, post := v.title[:i], v.title[i + len(v.name):]
			room := w - chrome_text_w(text, pre, UI_TITLE_PX, .UI_Semibold) - chrome_text_w(text, post, UI_TITLE_PX, .UI_Semibold)
			if room > chrome_text_w(text, "a…z", UI_TITLE_PX, .UI_Semibold) {
				nm := chrome_text_fit(text, v.name, room, UI_TITLE_PX, .UI_Semibold, .Middle)
				return strings.concatenate({pre, nm, post}, context.temp_allocator)
			}
		}
	}
	return chrome_text_fit(text, v.title, w, UI_TITLE_PX, .UI_Semibold, .Middle)
}

question_draw :: proc(dl: ^rd.Draw_List, text: ^plat.Text, app: ^App, w, h: f32) {
	if !question_active(app) {return}
	L, v := question_layout_for(app, text, w, h)
	if !L.shown {return}
	st := &app.question
	rd.rect(dl, {pos = {0, 0}, size = {w, h}, color = g_theme[.Scrim]})
	c := L.card
	R12 := sx(12)
	rad := [4]f32{R12, R12, R12, R12}
	rd.rect(dl, {pos = {c.x, c.y + lift_px()}, size = {c.w, c.h}, color = g_theme[.Lift], radius = rad})
	rd.rect(dl, {pos = {c.x, c.y}, size = {c.w, c.h}, color = g_theme[.Bg_Raised], radius = rad})
	rd.rect(dl, {pos = {c.x, c.y}, size = {c.w, c.h}, color = g_theme[.Border_Strong], radius = rad, stroke = float_border()})

	// The title: one line, elided in the middle so a long name keeps both ends.
	title := question_title_fit(text, v, L.title.w)
	chrome_text(dl, title, L.title.x, chrome_baseline(text, L.title.y, L.title.h, UI_TITLE_PX, .UI_Semibold), UI_TITLE_PX, g_theme[.Text_Primary], .UI_Semibold)
	// The body: the producer's lines; the last is ellipsized when the body was cut.
	lh := L.body.h / f32(max(L.n_lines, 1))
	for k in 0 ..< L.n_lines {
		ln := L.lines[k]
		s := strings.trim_space(v.body[ln.lo:ln.hi])
		if L.cut && k == L.n_lines - 1 {s = chrome_text_fit(text, strings.trim_space(v.body[ln.lo:]), L.body.w, UI_PX)}
		ly := L.body.y + f32(k) * lh
		chrome_text(dl, s, L.body.x, chrome_baseline(text, ly, lh, UI_PX), UI_PX, g_theme[.Text_Secondary])
	}
	// The buttons: the primary in Accent, the rest secondary, unless
	// the view asks for every button plain.
	R6 := sx(6)
	r6 := [4]f32{R6, R6, R6, R6}
	for k in 0 ..< L.n {
		b := L.buttons[k]
		primary := k == 0 && !v.plain
		hov := st.hover == k
		fill := g_theme[.Accent_Hover] if primary && hov else (g_theme[.Accent] if primary else (g_theme[.Bg_Hover] if hov else g_theme[.Bg_Raised]))
		rd.rect(dl, {pos = {b.x, b.y}, size = {b.w, b.h}, color = fill, radius = r6})
		if !primary {rd.rect(dl, {pos = {b.x, b.y}, size = {b.w, b.h}, color = g_theme[.Border_Strong], radius = r6, stroke = hairline()})}
		set := plat.Font_Set.UI_Semibold if primary else plat.Font_Set.UI
		col := g_theme[.On_Accent] if primary else on_hover(hov, g_theme[.Text_Primary])
		lbl := chrome_text_fit(text, v.labels[k], b.w - sx(8), UI_PX, set)
		lw := chrome_text_w(text, lbl, UI_PX, set)
		lx := f32(int(b.x + (b.w - lw) * 0.5 + 0.5))
		by := chrome_baseline(text, b.y, b.h, UI_PX, set)
		chrome_text(dl, lbl, lx, by, UI_PX, col, set)
		// The button's letter, underlined (spec: it works without Alt).
		if i := strings.index_rune(strings.to_lower(lbl, context.temp_allocator), v.keys[k]); i >= 0 && i < len(lbl) {
			pre := chrome_text_w(text, lbl[:i], UI_PX, set)
			n := 1
			for n < len(lbl) - i && (lbl[i + n] & 0xC0) == 0x80 {n += 1}
			gw := chrome_text_w(text, lbl[i:i + n], UI_PX, set)
			rd.rect(dl, {pos = {lx + pre, by + sx(2)}, size = {gw, hairline()}, color = col})
		}
	}
}

// THE QUESTION'S FOCUSED BUTTON as a Focus_Stop: its rect from the dialog's one
// layout. focus_ring (focus.odin) asks it; the dialog draws no ring of its own.
question_focus_stop :: proc(app: ^App, L: ^ui.Question_Layout) -> (s: Focus_Stop, ok: bool) {
	k := app.question.focus
	if !L.shown || k < 0 || k >= L.n {return}
	return {.Question, k, L.buttons[k], sx(6), {}}, true
}

// The pointer over the dialog: a hand on a button, the arrow everywhere else
// (the whole window is the dialog's while it shows).
question_pointer :: proc(app: ^App, text: ^plat.Text, W, H, x, y: f32) -> (k: plat.Cursor_Kind, over: bool) {
	if !question_active(app) {return}
	L, _ := question_layout_for(app, text, W, H)
	if b, _ := ui.question_hit(L, x, y); b >= 0 {return .Hand, true}
	return .Arrow, true
}
