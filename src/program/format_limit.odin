// Layer: program -- what Format Document says when a limit stops it. The limits
// themselves are base's (format_mem.odin).
package main

import "core:fmt"
import base "src:base"

// The largest result Format Document takes. A variable so formatlimittest can
// reach it with a small file instead of a gigabyte.
g_format_out_max := base.FORMAT_OUT_MAX

FORMAT_NO_MEMORY_NOTE :: "There is not enough memory to format this file. The file was not changed."

// The notice for a formatter that stopped for its limits, "" when it did not.
format_limit_note :: proc(too_large, no_memory: bool) -> string {
	if too_large {return fmt.tprintf("The formatted text would be larger than %d MB. The file was not changed.", g_format_out_max / (1024 * 1024))}
	return FORMAT_NO_MEMORY_NOTE if no_memory else ""
}
