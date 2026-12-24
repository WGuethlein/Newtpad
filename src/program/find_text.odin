// Layer: program -- the TEXT of Find: what the two fields own, and which search
// text the results on screen belong to (filter bar design, 2026-12-23, the design).
//
// A regex that is being typed does not compile at most of its letters. Such a text
// starts no search: the matches, the filter list, the marks and the scroll position
// stay those of the last text that did compile (Find_Good), and the field says why.
// The rule holds for every restart, not only for a typed letter: an edit or an append
// under a half-typed regex searches the good text again, so the list stays right.
package main

// The last search text that compiled, with the options it ran with. No bytes: none.
Find_Good :: struct {
	query:      [dynamic]u8,
	regex:      bool,
	case_sens:  bool,
	whole_word: bool,
}

// Everything the fields own on the heap (doc_close, a reload's put).
find_fields_free :: proc(f: ^Find) {
	delete(f.query)
	delete(f.replace)
	delete(f.good.query)
	find_history_free(&f.history)
	hide_free(&f.hide)
	f.query, f.replace, f.good = {}, {}, {}
}

// Does the text in the field fail to compile now?
find_text_bad :: proc(doc: ^Document) -> bool {
	return doc.find.regex && len(doc.find.query) > 0 && find_pattern_reason(doc) != ""
}

// Remember what is searched from here on.
find_good_keep :: proc(f: ^Find) {
	clear(&f.good.query)
	append(&f.good.query, ..f.query[:])
	f.good.regex, f.good.case_sens, f.good.whole_word = f.regex, f.case_sens, f.whole_word
}

// Exchange the field's text and options with the good ones. A restart under a bad
// regex does this before it starts and again when it is done, so that nothing below it
// has to know which of the two texts it runs.
find_good_swap :: proc(f: ^Find) {
	f.query, f.good.query = f.good.query, f.query
	f.regex, f.good.regex = f.good.regex, f.regex
	f.case_sens, f.good.case_sens = f.good.case_sens, f.case_sens
	f.whole_word, f.good.whole_word = f.good.whole_word, f.whole_word
}

// The text the results belong to: the field's, or the good one behind a bad regex.
find_shown_query :: proc(doc: ^Document) -> string {
	return string(doc.find.good.query[:]) if doc.find.bad else string(doc.find.query[:])
}

// What a replace says while the regex does not compile. It would replace the matches
// of another text than the one in the field.
REGEX_BAD_NOTE :: "The regex is not valid. Nothing was replaced."
