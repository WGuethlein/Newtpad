// Layer: program -- F3 and Shift+F3 with the find card closed: the last search again,
// from the caret, with no card. With the card open the same keys step in it
// (.Find_Step_Next, commands.odin).
//
// The search is the find card's own, and so is the step (find_aim). The card is opened,
// steps and is closed inside one key press. A file can be too large for that: then the
// card stays up, which shows that a search runs, until the step is taken.
package main

import base "src:base"
import fmt "src:say"
import "core:time"

// The longest that a key press may wait for the scan.
FIND_AGAIN_WAIT :: 150 * time.Millisecond

// A step that its key press did not wait for: in this tab, for this search.
Find_Again :: struct {
	on:       bool,
	gen, key: u64,
}

find_again :: proc(app: ^App, doc: ^Document, forward: bool) {
	if app == nil || doc == nil || doc.kind != .Text {return}
	f := &doc.find
	if len(f.query) == 0 {
		// No search in this tab yet: the one of the tab that was used last.
		for slot in app.mru {
			if slot < 0 || slot >= len(app.docs) || app.docs[slot] == nil {continue}
			from := &app.docs[slot].find
			if len(from.query) == 0 {continue}
			append(&f.query, ..from.query[:])
			f.regex, f.case_sens, f.whole_word = from.regex, from.case_sens, from.whole_word
			break
		}
	}
	if len(f.query) == 0 {
		find_open(doc, false) // nothing was searched yet: ask what for
		return
	}
	lo, hi := doc_sel_range(doc)
	find_open_seeded(doc, f.replace_mode, "", false, no_jump = true)
	find_aim(doc, 1 if forward else -1, hi if forward else lo, reveal = true)
	app.again = {true, doc.gen, find_query_key(doc)}
	for t0 := base.tick(); app.again.on && time.tick_since(t0) < FIND_AGAIN_WAIT; {
		find_again_settle(app, doc)
		if !app.again.on {break}
		time.sleep(time.Millisecond)
		find_merge(doc)
	}
}

// Once per frame, after find_merge. A search that the person has changed, closed or left
// is theirs now, and so is its card.
find_again_tick :: proc(app: ^App) {
	if !app.again.on {return}
	if doc := app_active(app); doc != nil && doc.gen == app.again.gen && doc.find.active && find_query_key(doc) == app.again.key {
		find_again_settle(app, doc)
	} else {
		app.again = {}
	}
}

// A key or a letter that comes while the step still waits. The card is up only to show that
// a search runs, so it is not for the search field: the search is given up, and the key goes
// where it would without it.
find_again_drop :: proc(app: ^App) {
	if !app.again.on {return}
	if doc := app_active(app); doc != nil && doc.gen == app.again.gen && doc.find.active && find_query_key(doc) == app.again.key {find_again_close(doc, false)}
	app.again = {}
}

// `found`: the selection is the match, so Ctrl+F does not search for it. Any other
// selection was the person's before F3, and Ctrl+F may.
@(private = "file")
find_again_close :: proc(doc: ^Document, found: bool) {
	find_close(doc)
	if !found {doc.find.own = {}}
}

// Close the card when the step is taken, or when there is nothing to step to.
@(private = "file")
find_again_settle :: proc(app: ^App, doc: ^Document) {
	f := &doc.find
	if f.aim != 0 {return}
	app.again = {}
	found := f.current >= 0
	if !found {
		// The card stays when it has more to say than "none": a pattern that is wrong, a
		// file that could not be read, or a caret that was moved before the step.
		if find_total(doc) > 0 || search_bad_pattern(doc) || search_faulted(doc) {return}
		query := string(f.query[:])
		k := min(len(query), 60)
		for k < len(query) && query[k] & 0xC0 == 0x80 {k -= 1} // never a part of a character
		app_note(app, fmt.tprintf("No matches for “%s%s”.", query[:k], "…" if k < len(query) else ""))
	}
	find_again_close(doc, found)
}
