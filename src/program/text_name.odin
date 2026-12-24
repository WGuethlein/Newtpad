// Layer: program -- the name of a text that has no file: its first words (base/text_name.odin).
// Everything that names a tab asks doc_display_name (app.odin), or doc_name_said for a
// sentence; everything that needs a file name for it asks save_as_name or text_file_name.
package main

import fmt "src:say"
import "core:strings"
import base "src:base"

UNTITLED :: "Untitled"

// The first words of a text that has no file (base.text_name), "" when it has none or
// when the tab has another name. It is live while the person types: the head is read
// again after each edit, and only then.
//
// The result is the document's own memory, until its next edit.
doc_text_name :: proc(d: ^Document) -> string {
	if d == nil || d.kind != .Text || d.path != "" || d.recovered_title != "" || about_tab(d) {return ""}
	if d.name_rev != d.revision + 1 || d.name_len != d.pt.length {
		buf := make([]u8, min(d.pt.length, base.TEXT_NAME_SCAN), context.temp_allocator)
		got := base.pt_read(&d.pt, 0, buf)
		d.name_n = len(base.text_name(buf[:got], &d.name_buf))
		d.name_rev, d.name_len = d.revision + 1, d.pt.length
	}
	return string(d.name_buf[:d.name_n])
}

// The name inside a sentence. The first words of a text get quotation marks, so nobody
// reads them as a part of the sentence or as the name of a file.
doc_name_said :: proc(d: ^Document) -> string {
	if n := doc_text_name(d); n != "" {return fmt.tprintf("“%s”", n)}
	return doc_display_name(d)
}

// The file name for a text that has no name of a file: its first words as Windows takes
// them, or "Untitled".
text_file_name :: proc(head: []u8) -> string {
	buf: [base.TEXT_NAME_BYTES]u8
	if s := base.file_name_safe(base.text_name(head, &buf)); s != "" {return s}
	return UNTITLED
}

// The name that Save As suggests: only for a text with no file, and only when it has words.
save_as_name :: proc(d: ^Document) -> string {
	s := base.file_name_safe(doc_text_name(d))
	return s if s == "" else strings.concatenate({s, ".txt"}, context.temp_allocator)
}
