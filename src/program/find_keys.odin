// Layer: program -- WHO HAS THE KEYBOARD while Find is open (filter bar design,
// 2026-12-23, the design and the design).
//
// Always one of three, and only that one draws a caret:
//
//   - a FIELD of Find (or one of its buttons, App.focus);
//   - the LIST, while lines are filtered (doc.fsel.focus, find_list_has_keys);
//   - the TEXT (Find.text_keys): a press in it takes the keyboard and the card stays
//     open, so that find, click, change, find next is one flow.
//
// The typed characters, the key route, the drawn carets, the field's ring and F6 all
// ask the three procedures below. A second rule in any of them is how the letters come
// to go somewhere else than where the caret is.
package main

// The text has the keyboard. Never while the filter shows its list: the text is not on
// the screen then.
@(optimization_mode = "favor_size")
find_text_has_keys :: #force_no_inline proc(doc: ^Document) -> bool {
	return doc != nil && doc.find.active && doc.find.text_keys && !doc_filtering(doc)
}

// A field of Find has it, or a button of Find that Tab reached.
@(optimization_mode = "favor_size")
find_field_has_keys :: #force_no_inline proc(doc: ^Document) -> bool {
	return doc != nil && doc.find.active && !find_text_has_keys(doc) && !find_list_has_keys(doc)
}

// A press in the text, or a jump to a line of it.
find_give_text_keys :: proc(doc: ^Document) {
	if doc == nil || !doc.find.active || doc_filtering(doc) {return}
	doc.find.text_keys = true
	doc.fsel.focus = false
}

@(optimization_mode = "favor_size")
find_give_field_keys :: #force_no_inline proc(doc: ^Document, field: int) {
	if doc == nil {return}
	find_current_settle(doc)
	doc.find.text_keys = false
	doc.fsel.focus, doc.find.all.keys = false, false
	doc.find.field = field
}

// Ctrl+F and Ctrl+H. When the keyboard comes from somewhere else (`had` is false,
// focus_in_field), all of the search text is selected, so that the next letter starts a
// new search; a field that had the keyboard keeps its caret and its selection.
find_open_keyed :: proc(doc: ^Document, replace_mode, had: bool) {
	find_open(doc, replace_mode)
	if !had {field_select_all(&doc.find.fstate[0], doc.find.query[:])}
}

// Typed in the list: the letters, a Backspace and a paste go to the SEARCH text, also when
// the replace field had the keyboard before the list.
find_list_to_field :: proc(doc: ^Document) {if doc.fsel.focus || doc.find.all.keys {find_give_field_keys(doc, 0)}}

// The second row is on the screen: the replacement's, or a hidden text's. Not in the filter bar over a table or the reader:
// they take no replace.
find_replace_row :: proc(doc: ^Document) -> bool {
	return (doc.find.replace_mode || doc.find.hide.row) && !(doc.filter && doc_read_only_view(doc) && !doc.find.all.on)
}

// A row that is gone holds no keyboard (after a command that changed the view).
find_row_settle :: proc(doc: ^Document) {
	if doc != nil && doc.find.active && doc.find.field == 1 && !find_replace_row(doc) && doc.filter && doc_read_only_view(doc) {doc.find.field = 0}
}

// A selection becomes the search text of Ctrl+F, Ctrl+H and Ctrl+L only when it says
// something new. Two do not: the match that Find itself selected (a regex would become
// the text of one of its matches), and, `own`, a selection that was already there when
// Find closed (the search that was typed over it would be lost). Both hold until the
// selection or the text changes.
Find_Own :: struct {
	on:     bool,
	lo, hi: int,
	rev:    u64, // doc.revision
}

find_own_keep :: proc(doc: ^Document) {
	lo, hi := doc_sel_range(doc)
	doc.find.own = {hi > lo, lo, hi, doc.revision}
}

find_sel_is_own :: proc(doc: ^Document) -> bool {
	f := &doc.find
	if len(f.query) == 0 {return false}
	if f.active {return find_sel_is_current(doc)}
	lo, hi := doc_sel_range(doc)
	return f.own.on && f.own.rev == doc.revision && f.own.lo == lo && f.own.hi == hi
}

// The keyboard is in the text or the list, and the caret there is not on the current
// match any more: the person went somewhere else.
find_current_left :: proc(doc: ^Document) -> bool {
	return (find_text_has_keys(doc) || find_list_has_keys(doc)) && !find_sel_is_current(doc)
}

// The keyboard goes from the text or the list to a field, and the caret is somewhere else
// than on the current match: that match is not the one the person looks at, so no match is
// the current one, and the next step or replace starts at that caret (find_next).
find_current_settle :: proc(doc: ^Document) {
	if !find_current_left(doc) {return}
	f := &doc.find
	f.current, f.last_current = -1, -1
	f.aim, f.ended = 0, false
}

// The last Replace found no match below it, and the person has not gone anywhere since:
// Replace waits for them to say where to go on (replace_next).
find_ended :: proc(doc: ^Document) -> bool {
	f := &doc.find
	return f.ended && f.current < 0 && doc.cursor == f.aim_cursor && doc.anchor == f.aim_anchor
}

// Next and Previous go on from where the person is. In a field that is the current
// match (find_next, find_prev); in the text or the list it is the caret, and `at` is
// the offset that find_aim steps from: the far end of the selection.
//
// `current` is put on the caret's near side as well, because find_all_step asks it
// whether the step leaves this tab.
find_step_from_caret :: proc(doc: ^Document, forward: bool) -> (at: int, ok: bool) {
	f := &doc.find
	if f.dirty && find_text_has_keys(doc) {find_merge(doc)} // an edit of this very frame
	if find_total(doc) == 0 || !find_current_left(doc) {return}
	if find_list_has_keys(doc) && !filter_sel_live(doc) {return}
	lo, hi := doc_view_sel_range(doc)
	at = hi if forward else lo
	k := find_first_from(doc, at)
	f.current = k - 1 if forward else k
	return at, true
}

// Ctrl+L: the filter comes on again. The list is where it was, but for one case: another
// match became the current one since then, and that is the one to show.
filter_back_on :: proc(doc: ^Document) {
	f := &doc.find
	cur, _, ok := find_current_match(doc)
	if !ok {cur = -1}
	if doc.filter_return.valid && cur >= 0 && cur != doc.filter_return.cur {
		doc.filter_return = {}
		filter_sel_clear(doc)
	}
	find_set_filter(doc, true)
	filter_show_current(doc)
}

// The filter comes on over an open search: its current match stays the current one,
// selected in the list and on the screen.
filter_show_current :: proc(doc: ^Document) {
	f := &doc.find
	if filter_sel_live(doc) {return}
	m, n, ok := find_current_match(doc)
	if !ok {return}
	if !filter_off_listed(doc, m) {return}
	filter_sel_set(doc, m, false)
	filter_sel_set(doc, m + n, true)
	doc.fsel.moved = false // the person did not go there
	doc.fsel.reveal = true
}
