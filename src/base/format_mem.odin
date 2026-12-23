// Layer: base -- the limits of a formatter (json_format, css_format, xml_format,
// html_format): how large its output may grow, and a failed allocation that is
// noticed.
//
// The input's size does not bound the output's. Every element of a deep list goes
// on a line of its own, with one indent per level before it, so a file of 1 MB can
// ask for hundreds. And `append` says that it could not grow only in a return
// value; what it could not add is simply not there. A formatter that went on would
// hand back a text with a hole in it, and that text replaces the user's.
package base

import "base:runtime"

// The largest output a formatter returns. A minified file grows about twice; this
// leaves four times for the largest input the command takes (FORMAT_MAX, 256 MB).
FORMAT_OUT_MAX :: 1 << 30

// An allocator that passes every request on and remembers a failure. A formatter
// makes all its memory through one of these, so a single flag covers every
// `append` and `make` in it, in the procedures it calls as well.
Format_Mem :: struct {
	inner:  runtime.Allocator,
	failed: bool,
}

format_mem_allocator :: proc(m: ^Format_Mem) -> runtime.Allocator {return {procedure = format_mem_proc, data = m}}

@(private = "file")
format_mem_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	m := (^Format_Mem)(data)
	out, err := m.inner.procedure(m.inner.data, mode, size, alignment, old, old_size, loc)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if size > 0 && (err != nil || out == nil) {m.failed = true}
	}
	return out, err
}

Format_Stop :: enum u8 {
	None,
	Too_Large, // the output passed the limit
	No_Memory, // an allocation failed: what was written is not whole
}

// Must the formatter stop, with `n` bytes written? Asked before every token and
// once at the end, so the output passes the limit by one token at most before it
// is dropped.
format_stop :: proc(m: ^Format_Mem, n, max_out: int) -> Format_Stop {
	if m.failed {return .No_Memory}
	return .Too_Large if n > max_out else .None
}
