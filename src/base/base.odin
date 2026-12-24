// Layer: base — fundamental types, arena allocators, strings.
// The bottom of the dependency stack: base -> platform -> renderer -> ui -> program.
// base depends on nothing above it and never touches Win32/COM.
//
// Here: one copy of three small calls that the compiler otherwise puts whole into every
// caller (0.6 KB for each search for a byte). The call itself costs a nanosecond.
package base

import "core:strings"
import "core:time"

find_byte :: #force_no_inline proc "contextless" (s: string, c: u8) -> int {return strings.index_byte(s, c)}

find_last_byte :: #force_no_inline proc "contextless" (s: string, c: u8) -> int {return strings.last_index_byte(s, c)}

// The clock that every wait and every animation reads.
tick :: #force_no_inline proc "contextless" () -> time.Tick {return time.tick_now()}
