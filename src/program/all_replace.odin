// Layer: program -- REPLACE IN THE LIST OF ALL TABS (all_list.odin; design 2026-12-23, the design, the design).
//
// THE LIST IS THE QUESTION. With the replace row open each line shows what goes and what
// comes, the button says how many ("Replace 4 in 2 tabs"), and it acts at once. The message
// after it has Undo. No file is saved.
//
// ONLY WHAT WAS SHOWN IS CHANGED. all_seen_frame notes, right before each picture, which text
// of each tab and which results the picture is made of (All_Seen). A tab that is anything else
// at the press is left alone and named: it was edited or read again, its file got new lines,
// it was opened a moment ago. So is one that takes no edit (a table, the Read view) or whose
// text is not all there (all_tab_stays).
//
// WHAT A PERSON LEFT OUT STAYS OUT UNTIL THEY PUT IT IN. A line that is left out is remembered
// by its place in this very text (All_Out). This replace and its Undo carry the choice along:
// they know where the lines went. When the text becomes another one in any other way (another
// program wrote the file, something was typed in the tab), nobody knows where the line is now. Then
// THE WHOLE TAB is left out, its heading says so, and its box puts it back in. A tab that was
// left out as a whole stays out through that, and through another search while the list is open;
// single lines are lines of one search, and go with it.
package main

import fmt "src:say"
import "core:slice"
import "core:strings"
import base "src:base"

// A line that a replace leaves alone, or, in a tab that is left out as a whole, one that it changes.
All_Line :: struct {
	ls, end: int, // from its start to its line break, or the text's end
	n:       int, // matches in it
}

All_Out :: struct {
	live:   bool,
	key:    u64, // the search that the lines are from
	epoch:  u64, // Document.offset_epoch: the places are good for this text, and it can only get longer
	state:  u64, // Document.state_id, to know this text again after an undo
	length: int,
	view:   Match_View, // the results that `n` was counted in
	all:    bool, // the whole tab is left out, and `lines` are the ones that are not
	lines:  [dynamic]All_Line, // ascending
	why:    All_Out_Why,
}

// Who left the whole tab out.
All_Out_Why :: enum u8 {
	Person,
	Disk, // lines of it were left out, and then its file was read again
	Text, // ...and then its text was changed
}

// What the last picture showed of a tab.
All_Seen :: struct {
	key, epoch: u64,
	revision:   u64,
	length:     int,
	view:       Match_View,
}

// For Ctrl+Z and Ctrl+Y: a replace, or its undo, is the last thing that was done here, as long as
// the fields' own steps are the ones that there were then.
All_Undo :: struct {
	gen:  u64,
	undo: [2]int, // how many, and which one is the last
	redo: [2]int,
}

// The replace row is open over the list: the lines show what a replace makes of them.
all_replacing :: proc(doc: ^Document) -> bool {
	return doc.find.all.on && doc.find.replace_mode && !doc.find.hide.row
}

// Why a replace leaves this tab alone, in the words of its heading and of the message. "": it does not.
all_tab_stays :: proc(src, d: ^Document, key: u64) -> string {
	switch {
	case about_tab(d):
		return "it cannot be edited"
	case d.table:
		return "it shows as a table"
	case doc_read_only_view(d):
		return "it is in the Read view"
	case eol_run_on(d):
		return "its line endings are being changed"
	}
	switch all_trouble(src, d, key) {
	case .Unread:
		return "it is not read yet"
	case .Fault:
		return "a part of it could not be read"
	case .Short:
		return "there is not enough memory for all matches"
	case .None:
	}
	return ""
}

// --- the lines that are left out ------------------------------------------------------------

// What is left out of `d`, nil: nothing. The places in it are good for the text of now.
all_out :: proc(app: ^App, src, d: ^Document) -> ^All_Out {
	t := all_tab_of(app, d)
	if t == nil || !all_out_sync(src, d, t, app.all.key) {return nil}
	return &t.out[0]
}

@(private = "file")
all_out_sync :: proc(src, d: ^Document, t: ^All_Tab, key: u64) -> bool {
	o := &t.out[0]
	if o.live && (o.key != key || o.epoch != d.offset_epoch) {
		// Another text. Is it the one before the replace that the list made, back again?
		// (Or the one after it, by Ctrl+Y.) The step beside it in the history says so: a number of
		// a state alone can come again when the file is read again.
		next := len(d.redo) > 0 && d.redo[len(d.redo) - 1].state_id == o.state || len(d.undo) > 0 && d.undo[len(d.undo) - 1].state_id == o.state
		was := &t.out[1]
		whole := o.all && len(o.lines) == 0 && o.why == .Person // it stays so
		if o.key == key && !whole && was.live && was.state == d.state_id && was.length == d.pt.length && next {
			o^, was^ = was^, o^
			o.epoch = d.offset_epoch
		} else if o.key != key || !o.all && len(o.lines) == 0 {
			o.live, was.live = false, false
		} else {
			if !o.all || len(o.lines) > 0 {
				o^, was^ = was^, o^ // the lines, for when that change is undone
				lines := o.lines
				clear(&lines)
				// Reading a file again forgets the undo steps; an edit leaves one.
				o^ = {live = true, key = key, all = true, lines = lines, why = .Text if len(d.undo) + len(d.redo) > 0 else .Disk}
			}
			o.epoch, o.length, o.view = d.offset_epoch, d.pt.length, {}
		}
	}
	if !o.live {return false}
	o.state = d.state_id
	if d == src && d.find.dirty { // these are the results of the text before
		o.view = {}
		return true
	}
	v := all_view(src, d, key)
	if v == o.view && d.pt.length == o.length {return true}
	if v.lines == 0 {return true} // it is searched again; the numbers come with the results
	p := all_peek(src, d)
	for &l in o.lines {
		if l.end >= o.length {l.end = all_line_end(d, l.ls)} // the last line got longer
		l.n = find_first_from(d, l.end + 1) - find_first_from(d, l.ls)
	}
	all_unpeek(d, p)
	o.view, o.length = v, d.pt.length
	return true
}

@(private = "file")
all_line_end :: proc(d: ^Document, ls: int) -> int {
	e, _ := base.pt_line_end_cap_ex(&d.pt, ls, max(int) / 2)
	return e
}

// The whole tab is out, and not because the person said so: "" or what its heading says then.
all_out_note :: proc(app: ^App, src, d: ^Document) -> string {
	o := all_out(app, src, d)
	if o == nil || !o.all || len(o.lines) > 0 {return ""}
	switch o.why {
	case .Person:
	case .Disk:
		return "changed on disk: look again"
	case .Text:
		return "changed: look again"
	}
	return ""
}

// Another search, while the list is open: a tab that is out as a whole is not in this one either.
all_out_keep :: proc(t: ^All_Tab, key: u64) {
	o := &t.out[0]
	o.live = o.live && o.all && len(o.lines) == 0
	o.key, o.view = key, {}
	t.out[1].live = false
}

// Is the line at `ls` left out?
all_line_out :: proc(o: ^All_Out, ls: int) -> bool {
	if o == nil {return false}
	_, found := slice.binary_search_by(o.lines[:], ls, proc(l: All_Line, ls: int) -> slice.Ordering {return slice.cmp(l.ls, ls)})
	return o.all != found
}

// Is the match at `at` left out? They are asked for in the order of the text; `next` goes along.
all_match_out :: proc(o: ^All_Out, at: int, next: ^int) -> bool {
	if o == nil {return false}
	for next^ < len(o.lines) && o.lines[next^].end < at {next^ += 1}
	return o.all != (next^ < len(o.lines) && o.lines[next^].ls <= at)
}

// How many matches of `d` are left out.
all_out_count :: proc(app: ^App, src, d: ^Document) -> (n: int) {
	o := all_out(app, src, d)
	if o == nil {return 0}
	for l in o.lines {n += l.n}
	return all_view(src, d, app.all.key).n - n if o.all else n
}

All_Mark :: enum u8 {
	None, // there is nothing to choose: a line near a match, a tab that no replace changes
	On, // it is replaced
	Off,
	Some, // of a tab: some of its lines
}

all_mark :: proc(app: ^App, src: ^Document, s: All_Seg, r: Filter_Row, head: bool) -> All_Mark {
	if !head && r.kind != .Match || s.trouble != .None || all_tab_stays(src, s.d, app.all.key) != "" {return .None}
	o := all_out(app, src, s.d)
	if !head {return .Off if all_line_out(o, r.line_start) else .On}
	n := all_out_count(app, src, s.d)
	if n == 0 {return .On}
	return .Off if n == all_view(src, s.d, app.all.key).n else .Some
}

// Space, Delete, or a click on the box: leave row `i` out, or take it back. On a heading its
// whole tab: a tab of which only some lines are replaced is taken as a whole first.
all_out_toggle :: proc(app: ^App, src: ^Document, segs: []All_Seg, i: int) {
	k, r, head, ok := all_row(src, segs, i)
	if !ok {return}
	s := segs[k]
	mark := all_mark(app, src, s, r, head)
	if mark == .None {
		if why := all_tab_stays(src, s.d, app.all.key); why != "" {app_note(app, fmt.tprintf("%s is not changed: %s.", doc_name_said(s.d), why))}
		return
	}
	t := all_tab(app, s.d)
	o := &t.out[0]
	if !all_out_sync(src, s.d, t, app.all.key) {
		lines := o.lines
		clear(&lines)
		o^ = {live = true, key = app.all.key, epoch = s.d.offset_epoch, state = s.d.state_id, length = s.d.pt.length, view = all_view(src, s.d, app.all.key), lines = lines}
	}
	o.why = .Person
	if head {
		clear(&o.lines)
		o.all = mark == .On
	} else {
		at, found := slice.binary_search_by(o.lines[:], r.line_start, proc(l: All_Line, ls: int) -> slice.Ordering {return slice.cmp(l.ls, ls)})
		if found {
			ordered_remove(&o.lines, at)
		} else {
			end := all_line_end(s.d, r.line_start)
			p := all_peek(src, s.d)
			n := find_first_from(s.d, end + 1) - find_first_from(s.d, r.line_start)
			all_unpeek(s.d, p)
			inject_at(&o.lines, at, All_Line{r.line_start, end, n})
		}
	}
	all_sum(app, src)
}

// --- the button ---------------------------------------------------------------------------------

// What the button says, and whether it does something now.
all_replace_label :: proc(doc: ^Document) -> (label: string, ready: bool) {
	s := doc.find.all.sum
	switch {
	case doc.find.bad:
		return "Replace", false
	case !s.final:
		return FIND_SEARCHING, false
	case s.take == 0:
		return "Nothing to replace", false
	}
	what := "Replace" if len(doc.find.replace) > 0 else "Remove"
	return fmt.tprintf("%s %s in %s", what, count_text(s.take), count_noun(s.take_tabs, "tab", "tabs")), true
}

ALL_OUT_HINT :: "Space leaves a line out"

// Enter in the replace field, and Ctrl+Enter: there is no replace of one match in the list.
all_replace_note :: proc(app: ^App, doc: ^Document) {
	label, ready := all_replace_label(doc)
	ch := command_chord(.Find_Replace_All)
	if !ready || ch == "" {return}
	app_note(app, fmt.tprintf("To make the change, press the button \"%s\" or %s.", label, ch))
}

// What the picture that comes now is made of.
all_seen_frame :: proc(app: ^App, src: ^Document) {
	for &t in app.all.tabs {t.seen = {}}
	if !all_replacing(src) {return}
	for d in app.docs {
		if d == nil || d.kind != .Text {continue}
		if v := all_view(src, d, app.all.key); v.n > 0 {all_tab(app, d).seen = {app.all.key, d.offset_epoch, d.revision, d.pt.length, v}}
	}
}

@(private = "file")
all_as_seen :: proc(app: ^App, src, d: ^Document, seen: All_Seen) -> bool {
	return seen.key == app.all.key && seen.epoch == d.offset_epoch && seen.revision == d.revision && seen.length == d.pt.length && seen.view == all_view(src, d, app.all.key) && all_final(src, d, app.all.key)
}

// THE BUTTON.
all_replace_run :: proc(app: ^App, src: ^Document) {
	if search_bad_pattern(src) {
		app_note(app, REGEX_BAD_NOTE)
		return
	}
	all_sum(app, src)
	label, ready := all_replace_label(src)
	if !ready {
		app_note(app, "The search still runs. The button says how many matches there are when it is done." if !src.find.all.final else fmt.tprintf("%s.", label))
		return
	}
	key := app.all.key
	src.find.owed = {}
	if reserve(&app.replaced, len(app.docs)) != nil { // each tab that is changed has to have its Undo
		app_note(app, NO_MEMORY_NOTE)
		return
	}
	matches, tabs := 0, 0
	left := make([dynamic]string, context.temp_allocator)
	leave :: proc(left: ^[dynamic]string, d: ^Document, why: string) {append(left, fmt.tprintf("%s, because %s", doc_name_said(d), why))}
	for slot in 0 ..< len(app.docs) {
		d := app.docs[slot]
		if d == nil || d.kind != .Text {continue}
		v := all_view(src, d, key)
		if v.n == 0 {
			if all_trouble(src, d, key) == .Unread {leave(&left, d, all_tab_stays(src, d, key))}
			continue
		}
		if why := all_tab_stays(src, d, key); why != "" {
			leave(&left, d, why)
			continue
		}
		seen := all_tab(app, d).seen
		if !all_as_seen(app, src, d, seen) {
			leave(&left, d, "it was not in the list yet" if seen.key == 0 else "its text changed just now")
			continue
		}
		if all_out_count(app, src, d) == v.n { // all of it is left out
			switch o := all_out(app, src, d); o.why {
			case .Person:
			case .Disk:
				leave(&left, d, "it changed on disk")
			case .Text:
				leave(&left, d, "its text changed")
			}
			continue
		}
		// Is its file still the one that was read? A look at the disk, for a large file only.
		if fresh := doc_source_fresh(d); fresh != .Ready || !all_as_seen(app, src, d, seen) {
			leave(&left, d, "its file is not on disk any more" if fresh == .Gone else "its file changed on disk")
			continue
		}
		if h := &d.find.history; reserve(&h.replaced, len(h.replaced) + 1) != nil {
			leave(&left, d, all_why_of(.No_Memory))
			continue
		}
		t := all_tab(app, d)
		o := all_out(app, src, d)
		before := d.state_id
		// The lines that are left out, for the text after it.
		next := All_Out{live = true, key = key}
		places := make([dynamic]^int, context.temp_allocator)
		if o != nil {
			next.all = o.all
			append(&next.lines, ..o.lines[:])
			if len(next.lines) != len(o.lines) { // no memory for them: then all of the tab
				clear(&next.lines)
				next.all, next.why = true, .Text
			}
			for &l in next.lines {append(&places, &l.ls, &l.end)}
		}
		p := all_peek(src, d)
		r := find_replace_all_ex(d, &Replace_With{repl = src.find.replace[:], out = o, places = places[:], held = d == src})
		all_unpeek(d, p)
		text := replace_refused_text(d, r)
		if r.why == .No_Memory {text = NO_MEMORY_NOTE}
		if text != "" || d.state_id == before {
			delete(next.lines)
			if r.why == .Stopped {
				append(&left, "the tabs after it, because the replace was stopped")
				break
			}
			if text != "" {leave(&left, d, all_why_of(r.why))}
			continue
		}
		_ = replace_undo_add(app, d, before, tabs == 0)
		matches += r.replaced
		tabs += 1
		if o != nil {
			delete(t.out[1].lines)
			t.out[1] = o^ // for its Undo
			next.epoch, next.state, next.length = d.offset_epoch, d.state_id, d.pt.length
			t.out[0] = next
		} else {
			delete(next.lines)
			t.out[1].live = false
		}
	}
	find_all_tick(app)
	if tabs > 0 {all_undo_mark(app, src)}
	note := fmt.tprintf("Replaced %s in %s.", count_noun(matches, "match", "matches"), count_noun(tabs, "tab", "tabs")) if tabs > 0 else "Nothing was replaced."
	if len(left) > 0 {
		show := left[:min(len(left), 2)]
		note = fmt.tprintf("%s Not changed: %s", note, strings.join(show, "; ", context.temp_allocator))
		if more := len(left) - len(show); more > 0 {note = fmt.tprintf("%s; and %s", note, count_noun(more, "more tab", "more tabs"))}
		note = fmt.tprintf("%s.", note)
	}
	// "Nothing was replaced" has no Undo of its own. The replace before it still has: Ctrl+Z.
	if tabs > 0 {replaced_notice(app, note, 0)} else {app_note(app, note)}
}

@(private = "file")
all_why_of :: proc(why: Replace_All_Why) -> string {
	#partial switch why {
	case .Faulted:
		return "a part of it could not be read"
	case .No_Room, .No_Memory, .Not_All:
		return "there is not enough memory for it"
	}
	return "it could not be changed"
}

@(private = "file")
all_steps :: proc(l: []Find_Text_Step) -> [2]int {return {len(l), int(uintptr(raw_data(l[len(l) - 1].text))) if len(l) > 0 else 0}}

// Ctrl+Z is about the replace from here on: it was made or taken back just now, or the list is
// opened over another tab, where the fields have steps of their own.
all_undo_mark :: proc(app: ^App, doc: ^Document) {
	app.all.undo = {doc.gen, all_steps(doc.find.history.undo[:]), all_steps(doc.find.history.redo[:])}
}

// Ctrl+Z (`redo`: Ctrl+Y) while the list is on the screen: is it the replace that goes back, or
// is made again? It is when nothing was typed or taken back in a field since.
all_undo_is_next :: proc(app: ^App, doc: ^Document, redo := false) -> bool {
	u := app.all.undo
	if u.gen != doc.gen {return false}
	if redo {return replace_again_live(app) && all_steps(doc.find.history.redo[:]) == u.redo}
	return replace_undo_live(app) && all_steps(doc.find.history.undo[:]) == u.undo
}
