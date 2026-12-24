// Layer: program -- Ctrl+Z while Find has the keyboard (filter bar design, 2026-12-23,
// the design), and the Undo button of "Replaced 176 matches.".
//
// FIND TAKES BACK ONLY WHAT WAS DONE IN FIND: the letters in its fields, and the
// replaces it made. What was typed in the text is the text's own history, and Find
// never goes into it, however often the key is pressed.
//
// A REPLACE IS NAMED BY THE STATE IT MADE (Document.state_id). No state's number is
// used twice, and an undo or new typing makes another state the current one, so "the
// text is still in the state that this replace made" is the whole condition for taking
// it back. The number of the state BEFORE it says nothing of the kind: an undo gives the
// text that number again, and the letters typed then start from it too.
//
// THE LAST ACTION GOES FIRST. A field step remembers the text's state when it was made,
// and a replace has the number of its own: the step is the newer one exactly when its
// number is not lower.
package main

import fmt "src:say"
import "core:strings"

FIND_HISTORY_MAX :: 100
FIND_REPLACED_MAX :: 200 // replaces remembered per tab (Find_History.replaced)

// A replace that Find made, one match or all of them.
Find_Replaced :: struct {
	id:   u64, // the state it made: its name, and its place among the field's steps
	at:   u64, // the same state's number now (find_state_moved)
	m:    int, // the match that was the current one: an undo shows it again. -1: none
	top:  [2]int, // the text's first row before and after it, for the end of the filter
	list: Filter_Return, // the list's place before it, when it was made in the filter
}

Find_Step_Kind :: enum u8 {
	None,
	Type,
	Delete,
	Paste,
	Seed, // a selection of the text took the place of what was typed
}

// One field as it was before an edit of it (in the redo list: after).
Find_Text_Step :: struct {
	field:         int, // 0 the search text, 1 the replacement, FIELD_HIDES or FIELD_HIDE
	text:          string, // heap
	caret, anchor: int,
	at:            u64, // Document.state_id when the edit was made
}

Find_History :: struct {
	undo, redo: [dynamic]Find_Text_Step,
	// The run that the next letter (or Backspace) goes on with: its kind, its field and
	// where it left the caret. A run is one step, as it is in the text.
	run:        Find_Step_Kind,
	run_field:  int,
	run_caret:  int,
	replaced:   [dynamic]Find_Replaced, // oldest first
}

@(private = "file")
@(optimization_mode = "favor_size")
fh_free :: #force_no_inline proc(l: ^[dynamic]Find_Text_Step) {
	for s in l {delete(s.text)}
	clear(l)
}

find_history_free :: proc(h: ^Find_History) {
	fh_free(&h.undo)
	fh_free(&h.redo)
	delete(h.undo)
	delete(h.redo)
	delete(h.replaced)
	h^ = {}
}

// All hidden texts, a line each (hide_joined), and the one that is being typed.
FIELD_HIDES :: 2
FIELD_HIDE :: 3

@(private = "file")
fh_field :: proc(doc: ^Document, field: int) -> (buf: ^[dynamic]u8, st: ^Field_State) {
	switch field {
	case 0:
		return &doc.find.query, &doc.find.fstate[0]
	case FIELD_HIDE:
		return &doc.find.hide.buf, &doc.find.fstate[2]
	}
	return &doc.find.replace, &doc.find.fstate[1]
}

@(private = "file")
@(optimization_mode = "favor_size")
fh_now :: proc(doc: ^Document, field: int, at: u64) -> Find_Text_Step {
	if field == FIELD_HIDES {return {field, hide_joined(doc), 0, 0, at}}
	buf, st := fh_field(doc, field)
	field_sync(st, buf[:])
	return {field, strings.clone(string(buf[:])), st.caret, st.anchor, at}
}

@(private = "file")
@(optimization_mode = "favor_size")
fh_push :: proc(l: ^[dynamic]Find_Text_Step, s: Find_Text_Step) {
	append(l, s)
	if len(l) > FIND_HISTORY_MAX {
		delete(l[0].text)
		ordered_remove(l, 0)
	}
}

// BEFORE an edit of the field that has the keyboard.
@(optimization_mode = "favor_size")
find_edit_begin :: proc(doc: ^Document, kind: Find_Step_Kind) {
	h := &doc.find.history
	field := 0 if doc.find.field == 0 else FIELD_HIDE if doc.find.hide.row else 1
	buf, st := fh_field(doc, field)
	field_sync(st, buf[:])
	n := len(h.undo)
	goes_on := (kind == .Type || kind == .Delete) && kind == h.run && field == h.run_field && st.caret == h.run_caret && st.anchor == st.caret && n > 0 && h.undo[n - 1].at == doc.state_id
	fh_free(&h.redo)
	if !goes_on {fh_push(&h.undo, fh_now(doc, field, doc.state_id))}
	h.run, h.run_field = kind, field
}

// BEFORE a change of the hidden texts: a step of its own.
@(optimization_mode = "favor_size")
hide_step :: #force_no_inline proc(doc: ^Document) {
	h := &doc.find.history
	fh_free(&h.redo)
	fh_push(&h.undo, fh_now(doc, FIELD_HIDES, doc.state_id))
	h.run = .None
}

// The row of a hidden text is gone, and its letters with it.
@(optimization_mode = "favor_size")
find_steps_forget :: proc(doc: ^Document, field: int) {
	for l in ([]^[dynamic]Find_Text_Step{&doc.find.history.undo, &doc.find.history.redo}) {
		for i := len(l) - 1; i >= 0; i -= 1 {
			if l[i].field != field {continue}
			delete(l[i].text)
			ordered_remove(l, i)
		}
	}
	doc.find.history.run = .None
}

// AFTER it. An edit that changed nothing (Backspace at the start) leaves no step.
@(optimization_mode = "favor_size")
find_edit_end :: proc(doc: ^Document) {
	h := &doc.find.history
	n := len(h.undo)
	if n == 0 {return}
	buf, st := fh_field(doc, h.run_field)
	h.run_caret = st.caret
	if h.undo[n - 1].field == h.run_field && h.undo[n - 1].text == string(buf[:]) {
		delete(h.undo[n - 1].text)
		pop(&h.undo)
		h.run = .None
	}
}

// The replace that an undo (a redo) of the text would take back (make again) now, or nil:
// the text's next step is something else, or the view shows no text to change.
@(private = "file")
fh_replace :: proc(doc: ^Document, redo: bool) -> ^Find_Replaced {
	if doc_read_only_view(doc) {return nil}
	return fh_next(doc, redo)
}

@(private = "file")
@(optimization_mode = "favor_size")
fh_next :: #force_no_inline proc(doc: ^Document, redo: bool) -> ^Find_Replaced {
	steps := doc.redo if redo else doc.undo
	if len(steps) == 0 {return nil}
	id := steps[len(steps) - 1].state_id if redo else doc.state_id
	#reverse for &r in doc.find.history.replaced {if r.at == id {return &r}}
	return nil
}

// A field's step goes before that replace.
@(private = "file")
fh_first :: proc(doc: ^Document, rep: ^Find_Replaced, redo: bool) -> bool {
	l := doc.find.history.redo if redo else doc.find.history.undo
	n := len(l)
	return n > 0 && (rep == nil || (l[n - 1].at >= rep.id) != redo)
}

@(private = "file")
fh_step :: proc(doc: ^Document, redo: bool) {
	h := &doc.find.history
	from, to := &h.undo, &h.redo
	if redo {from, to = to, from}
	s := pop(from)
	fh_push(to, fh_now(doc, s.field, s.at))
	if s.field == FIELD_HIDES {
		hide_from_joined(doc, s.text)
		delete(s.text)
		h.run = .None
		return
	}
	buf, st := fh_field(doc, s.field)
	clear(buf)
	append(buf, s.text)
	st^ = {caret = s.caret, anchor = s.anchor, known = len(buf)}
	delete(s.text)
	h.run = .None
	if s.field == 1 {doc.find.replace_mode = true} // the field that changed is on the screen
	find_give_field_keys(doc, min(s.field, 1))
	if s.field == 0 {find_query_changed(doc)}
}

// AROUND a replace (find_replace_current, find_replace_all_ex): what an undo of it has to
// know. `m` is the current match, or -1.
//
// In the filter the text is not on the screen and its caret stays where the person left
// it: that is the place they come back to (filter_end). The edits go through the
// text's own caret, so it is put back after them, moved with the text it was on.
Find_Replacing :: struct {
	r:                   Find_Replaced,
	before:              u64,
	filter:              bool,
	cursor, anchor, top: int,
}

@(optimization_mode = "favor_size")
find_replace_begin :: proc(doc: ^Document, m: int) -> (p: Find_Replacing) {
	p = {before = doc.state_id, filter = doc.filter, cursor = doc.cursor, anchor = doc.anchor, top = doc.top}
	p.r.m, p.r.top = m, {doc.top, doc.top}
	if doc.filter && filter_list_takes_keys(doc) {
		filter_return_save(doc)
		p.r.list = doc.filter_return
	}
	return
}

// One edit of it: [at, at+n) became `len` bytes.
find_replace_moved :: proc(p: ^Find_Replacing, at, n, len: int) {
	for o in ([]^int{&p.cursor, &p.anchor, &p.top}) {offset_shift(o, at, n, len - n)}
}

@(optimization_mode = "favor_size")
find_replace_end :: proc(doc: ^Document, p: ^Find_Replacing) {
	if p.filter {doc.cursor, doc.anchor, doc.top = p.cursor, p.anchor, p.top}
	if doc.state_id == p.before {return} // it changed nothing
	p.r.id, p.r.at = doc.state_id, doc.state_id
	p.r.top[1] = doc.top
	h := &doc.find.history
	append(&h.replaced, p.r)
	if len(h.replaced) > FIND_REPLACED_MAX {ordered_remove(&h.replaced, 0)}
}

// The text got the lines that another program added to its file, and with them a new
// state number. That is no change of the person's: a replace is still the newest one.
find_state_moved :: proc(doc: ^Document, was: u64) {
	for &r in doc.find.history.replaced {if r.at == was {r.at = doc.state_id}}
}

// Take a replace back, or make it again. In the filter the list keeps its place and the
// match that comes back is the current one.
@(private = "file")
@(optimization_mode = "favor_size")
fh_replace_run :: proc(app: ^App, doc: ^Document, r: Find_Replaced, redo: bool) {
	if !edit_may_begin(app, doc) {return}
	if n := fh_next(doc, redo); n == nil || n.id != r.id {return} // the text was read again from its file
	list := doc.filter && filter_list_owns(doc)
	if list && redo {filter_return_save(doc)}
	length := doc.pt.length
	if doc.table {_ = table_undo(doc, redo)} else if redo {doc_redo(doc)} else {doc_undo(doc)}
	if !list {return} // the card's next search goes to the match under the text's caret
	doc.top = clamp(r.top[1 if redo else 0], 0, doc.pt.length)
	if !redo {
		if r.list.valid {doc.filter_return = r.list}
	} else if doc.filter_return.valid && doc.filter_return.top_line > r.m {
		doc.filter_return.top_line += doc.pt.length - length
	}
	find_search_again(doc, r.m)
}

@(private = "file")
fh_top_is_hides :: proc(doc: ^Document, redo: bool) -> bool {
	l := doc.find.history.redo if redo else doc.find.history.undo
	return len(l) > 0 && l[len(l) - 1].field == FIELD_HIDES
}

// Is there anything for Ctrl+Z (or Ctrl+Y) with the keyboard in Find?
find_can_undo :: proc(doc: ^Document, redo: bool) -> bool {
	if doc == nil || !find_field_has_keys(doc) {return false}
	return len(doc.find.history.redo if redo else doc.find.history.undo) > 0 || fh_replace(doc, redo) != nil
}

FIND_UNDO_HIDDEN_NOTE :: "The last change was made in the text. Show all lines to undo it."
FIND_UNDO_TEXT_NOTE :: "The last change was made in the text. Click the text to undo it."

// Ctrl+Z and Ctrl+Y, from the key, the menu or the palette, while Find is open and the
// text does not have the keyboard. False: not Find's, the ordinary arm runs.
//
// From the list only a replace goes back: the fields have steps of their own, and the
// person is not looking at them.
find_undo_run :: proc(app: ^App, doc: ^Document, redo: bool) -> bool {
	if doc == nil || !doc.find.active || find_text_has_keys(doc) {return false}
	in_list := find_list_has_keys(doc)
	rep := fh_replace(doc, redo)
	if doc.find.all.on {rep = nil} // a replace in all tabs goes back in all of them (all_undo_is_next)
	switch {
	case fh_first(doc, rep, redo) && (!in_list || fh_top_is_hides(doc, redo)): // the labels are in sight from the list too
		fh_step(doc, redo)
	case rep != nil:
		fh_replace_run(app, doc, rep^, redo)
	case in_list:
		app_note(app, ALL_READ_ONLY_NOTE if doc.find.all.on else FILTER_READ_ONLY_NOTE)
	case !redo && len(doc.undo) > 0:
		app_note(app, FIND_UNDO_HIDDEN_NOTE if doc.filter else FIND_UNDO_TEXT_NOTE)
	}
	return true
}

// --- the notice's button ---------------------------------------------------------

// What the last "Replaced ..." notice speaks of: each tab, and the replace made in it.
// The button takes back THOSE and nothing else, so it works only while the text is still
// in the state that the replace made; the notice, or its button, goes when none is
// (notice_tick).
Replaced_Tab :: struct {
	gen: u64,
	id:  u64, // Find_Replaced.id. A reload forgets the replaces, so an old number finds nothing
}

replace_undo_reset :: proc(app: ^App) {
	if app == nil {return}
	clear(&app.replaced)
	clear(&app.replace_again)
	app.all.undo = {}
}

// `before`: the text's state before the replace that was just run. False, the same now: it
// changed nothing, and there is nothing to take back. `first`: the first tab of this replace.
// Only then the replace before it is forgotten: a press that changed nothing leaves it its Undo.
@(optimization_mode = "favor_size")
replace_undo_add :: proc(app: ^App, doc: ^Document, before: u64, first: bool) -> bool {
	if app == nil || doc.state_id == before {return false}
	if first {replace_undo_reset(app)}
	append(&app.replaced, Replaced_Tab{doc.gen, doc.state_id})
	return true
}

@(private = "file")
replaced_find :: proc(app: ^App, t: Replaced_Tab) -> (^Document, ^Find_Replaced) {
	for d in app.docs {
		if d == nil || d.gen != t.gen || len(d.undo) == 0 {continue}
		for &r in d.find.history.replaced {if r.id == t.id && r.at == d.state_id {return d, &r}}
	}
	return nil, nil
}

@(optimization_mode = "favor_size")
replace_undo_live :: proc(app: ^App) -> bool {
	for t in app.replaced {if d, _ := replaced_find(app, t); d != nil {return true}}
	return false
}

// Ctrl+Y in the list of all tabs: what the button took back is made again, in each tab where
// nothing else happened since.
@(private = "file")
replace_again_find :: proc(app: ^App, t: Replaced_Tab) -> (^Document, ^Find_Replaced) {
	for d in app.docs {
		if d == nil || d.gen != t.gen {continue}
		if r := fh_next(d, true); r != nil && r.id == t.id {return d, r}
	}
	return nil, nil
}

replace_again_live :: proc(app: ^App) -> bool {
	for t in app.replace_again {if d, _ := replace_again_find(app, t); d != nil {return true}}
	return false
}

replace_again_run :: proc(app: ^App) {
	clear(&app.replaced)
	for t in app.replace_again {
		d, r := replace_again_find(app, t)
		if d == nil {continue}
		fh_replace_run(app, d, r^, true)
		if d.state_id == t.id {append(&app.replaced, t)}
	}
	clear(&app.replace_again)
	if n := len(app.replaced); n > 0 {replaced_notice(app, fmt.tprintf("Replaced again in %s.", count_noun(n, "tab", "tabs")), 0)}
}

// The button. In each tab where the replace is still the newest change. The others keep it,
// and a card says so: their names, or how many.
@(optimization_mode = "favor_size")
replace_undo_run :: proc(app: ^App) {
	n, left := 0, 0
	name := ""
	clear(&app.replace_again)
	for t in app.replaced {
		// A value that is still being typed in a cell is written first. It is then the newest
		// change, and this button undoes nothing in that tab.
		for d in app.docs {if d != nil && d.gen == t.gen {table_edit_settle(d)}}
		d, r := replaced_find(app, t)
		if d == nil {
			for o in app.docs {
				if o != nil && o.gen == t.gen {
					left += 1
					name = doc_name_said(o)
				}
			}
			continue
		}
		n += 1
		fh_replace_run(app, d, r^, false)
		append(&app.replace_again, t)
	}
	switch {
	case n == 0:
		app_note(app, "The text changed after the replace. Use Undo in the Edit menu.")
	case left == 1:
		app_note(app, fmt.tprintf("The replace was not undone in %s, because its text changed after it. To undo it there, use Undo in the Edit menu.", name))
	case left > 1:
		app_note(app, fmt.tprintf("The replace was not undone in %d other tabs, because their text changed after it. To undo it there, use Undo in the Edit menu.", left))
	}
	clear(&app.replaced)
}
