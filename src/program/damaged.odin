// Layer: program -- what is said about text that is no text: bytes that are not UTF-8, and
// half of a UTF-16 surrogate pair. Newtpad keeps them as they are (encoding.odin, base),
// so these are notes, not warnings.
package main

import fmt "src:say"

// A paste whose text had `n` halves of a pair.
@(optimization_mode = "favor_size")
paste_replaced_text :: proc(n: int) -> string {
	if n == 1 {return "1 character in the copied text was damaged. It was pasted as \uFFFD."}
	return fmt.tprintf("%d characters in the copied text were damaged. They were pasted as \uFFFD.", n)
}

// What is said when a file opens, "" for one that is whole. Said on an open that the user
// asks for, not at each start that brings the tab back.
damaged_open_text :: proc(d: ^Document) -> string {
	n := d.damaged
	if n == 0 {return ""}
	if d.enc == .UTF8 {
		least := "At least " if d.damaged_least else ""
		if n == 1 {return fmt.tprintf("%s1 byte in this file is not UTF-8 text. It is kept as it is.", least)}
		return fmt.tprintf("%s%d bytes in this file are not UTF-8 text. They are kept as they are.", least, n)
	}
	if n == 1 {return "1 character in this file is damaged. It is kept as it is."}
	return fmt.tprintf("%d characters in this file are damaged. They are kept as they are.", n)
}
