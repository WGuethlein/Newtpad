// Layer: program -- the words of Find and of the filter bar, and how a count is
// written (filter bar design, 2026-12-23, the design).
//
// ONE PRODUCER PER STATEMENT. The count in the field, the number of lines beside it
// and the line of text in an empty list are said about the same search at the same
// time, so they are made here, side by side, from the same questions: is the search
// over (find_settled), is the regex complete (search_bad_pattern), is there a
// current match. Made apart, they disagree: "0 of 160" beside "Showing 160".
//
// A count is grouped in threes and right for one, here and in the footer.
package main

import fmt "src:say"
import "core:strings"

// 1234567 -> "1,234,567". Temp-allocated. For counts; a line number or a column is
// a name, not a count, and stays as the gutter writes it.
count_text :: proc(n: int) -> string {
	digits := fmt.tprintf("%d", abs(n))
	if len(digits) <= 3 && n >= 0 {return digits}
	sb := strings.builder_make(context.temp_allocator)
	if n < 0 {strings.write_byte(&sb, '-')}
	for c, i in digits {
		if i > 0 && (len(digits) - i) % 3 == 0 {strings.write_byte(&sb, ',')}
		strings.write_rune(&sb, c)
	}
	return strings.to_string(sb)
}

// "1 line", "1,234 lines".
@(optimization_mode = "favor_size")
count_noun :: #force_no_inline proc(n: int, one, many: string) -> string {
	return fmt.tprintf("%s %s", count_text(n), one if n == 1 else many)
}

count_lines :: proc(n: int) -> string {return count_noun(n, "line", "lines")}

// The count in the field: "3 of 160", or "160 matches" when no match is the current
// one -- never "0 of 160". `more`: the number is not final (the search still runs, or
// there was no memory for more).
@(optimization_mode = "favor_size")
find_count_words :: proc(current, total: int, more: bool) -> string {
	plus := "+" if more else ""
	if current >= 0 {return fmt.tprintf("%s of %s%s", count_text(current + 1), count_text(total), plus)}
	return fmt.tprintf("%s%s %s", count_text(total), plus, "match" if total == 1 && !more else "matches")
}

// How many lines the filter shows, beside the field. `long` says all there is to say;
// `short` is what stays when there is no room for it (ui.find_bar_layout chooses).
//
//   - an empty field filters nothing: the whole text shows;
//   - while the search runs, the number says that it is not the last one;
//   - "of 401" only once the line index knows the total: a large file that is still
//     being indexed says how many it shows and no total that it cannot back;
//   - over a table or the reader nothing is filtered, and the words do not say so;
//   - behind a bad regex the list is another text's, and the words name that text;
//   - with no memory for more, WHICH lines are missing: those after the last match found.
//
// `widest`: the same words with the highest number they can come to, every line of the
// file: what the layout keeps room for.
filter_lines_text :: proc(doc: ^Document, widest := false) -> (long, short: string) {
	if doc.find.all.on {return all_lines_text(doc, widest)}
	n := find_line_count(doc)
	if widest {n = max(n, doc_line_count(doc))}
	switch {
	case !doc_filtering(doc):
		total := doc_line_count(doc)
		short = count_lines(total)
		return fmt.tprintf("All %s", short) if total != 1 else short, short
	case widest:
		// The settled words, in every state: what gives way must not change when the
		// search ends either.
		short = fmt.tprintf("%s of %s", count_text(n), count_lines(n))
	case !find_settled(doc):
		short = fmt.tprintf("%s so far", count_lines(n))
		return short, short
	case !doc_index_done(doc):
		short = fmt.tprintf("%s+ lines", count_text(n)) if filter_lines_more(doc) else count_lines(n)
	case:
		short = fmt.tprintf("%s%s of %s", count_text(n), "+" if filter_lines_more(doc) else "", count_lines(doc_line_count(doc)))
	}
	long = short
	if doc_read_only_view(doc) {
		// The table and the reader do not draw the list: they show the whole file.
		short = fmt.tprintf("%s match", short)
		return fmt.tprintf("%s, this view shows all lines", short), short
	}
	if doc.find.bad && n > 0 {
		long = fmt.tprintf("%s, still for \"%s\"", short, menu_quote_24(find_shown_query(doc)))
		// The short form gives up the total, not the word that the lines are another text's.
		short = fmt.tprintf("%s, old search", fmt.tprintf("%s+ lines", count_text(n)) if filter_lines_more(doc) else count_lines(n))
	} else if doc.find.truncated {
		long = fmt.tprintf("%s, no memory for the rest", short)
	} else if search_faulted(doc) && n > 0 {
		long = fmt.tprintf("%s, the rest could not be read", short)
	}
	return
}

// The number of lines is not the last one: the search still runs, had no memory
// for more, or met bytes that cannot be read.
filter_lines_more :: proc(doc: ^Document) -> bool {
	return !find_settled(doc) || doc.find.truncated || search_faulted(doc)
}

// The one line of text of a list with no lines, "" when there are lines or no filter.
// It keeps apart what an empty screen cannot: nothing found YET, nothing there, and a
// regex that does not say yet what to look for.
@(optimization_mode = "favor_size")
filter_empty_text :: proc(doc: ^Document) -> string {
	if doc.find.all.on { // all_draw says it in the list, a sentence a row
		lines := all_empty_text(doc)
		return strings.trim_space(fmt.tprintf("%s %s", lines[0], lines[1]))
	}
	if !doc_filtering(doc) || find_line_count(doc) > 0 {return ""}
	switch {
	case doc.find.bad:
		return "The lines show when the regex is valid."
	case !find_settled(doc):
		return FIND_SEARCHING
	case search_faulted(doc):
		return FIND_UNREADABLE // not "No lines": part of the text was never looked at
	case doc.find.truncated:
		return FIND_NO_MEMORY
	}
	if hide_on(doc) && find_shown_query(doc) == "" {return "All lines are hidden."}
	if hide_on(doc) {return fmt.tprintf("No lines with \"%s\" that are not hidden", find_shown_query(doc))}
	return fmt.tprintf("No lines with \"%s\"", find_shown_query(doc))
}

// The filter's state in one string, for the driver and the tests.
filter_banner_text :: proc(doc: ^Document) -> string {
	if s := filter_empty_text(doc); s != "" {return s}
	long, _ := filter_lines_text(doc)
	return long
}
