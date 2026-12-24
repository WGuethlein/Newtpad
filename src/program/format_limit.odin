// Layer: program -- what Format Document says when a limit stops it. The limits
// themselves are base's (format_mem.odin).
package main

import fmt "src:say"
import base "src:base"

// The largest result Format Document takes. A variable so formatlimittest can
// reach it with a small file instead of a gigabyte.
g_format_out_max := base.FORMAT_OUT_MAX

FORMAT_NO_MEMORY_NOTE :: "There is not enough memory to format this file. The file was not changed."

// Why the text was not formatted, with the line that the caret has just gone to.
@(optimization_mode = "favor_size")
format_refused_text :: proc(doc: ^Document, what, why: string, meaning: bool) -> string {
	if meaning {return "The text was not formatted. Its spaces and line breaks have a meaning, and formatting would change it."}
	if what == "HTML" { // what a browser takes is more than what can be formatted
		if ln, exact := doc_cursor_line(doc); exact && ln > 0 {return fmt.tprintf("The text was not formatted. Line %s: %s.", count_text(ln), why)}
		return fmt.tprintf("The text was not formatted. At the caret, %s.", why)
	}
	if ln, exact := doc_cursor_line(doc); exact && ln > 0 {return fmt.tprintf("This is not valid %s. Line %s: %s.", what, count_text(ln), why)}
	return fmt.tprintf("This is not valid %s. At the caret, %s.", what, why)
}

// The notice for a formatter that stopped for its limits, "" when it did not.
@(optimization_mode = "favor_size")
format_limit_note :: proc(too_large, no_memory: bool) -> string {
	if too_large {return fmt.tprintf("The formatted text would be larger than %d MB. The file was not changed.", g_format_out_max / (1024 * 1024))}
	return FORMAT_NO_MEMORY_NOTE if no_memory else ""
}
