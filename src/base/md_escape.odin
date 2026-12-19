// Layer: base -- the one producer of "which bytes may a backslash escape" in
// the Markdown preview's grammar.
//
// It lives here, not in program/markdown.odin, because two things must agree on
// it: the preview's inline parser (md_inline), which READS `\` + byte as that
// byte, and the HTML reader's converter (html_reader.odin), which WRITES every
// such byte in text with a backslash so the preview reads it back literally. Two
// copies would drift; one cannot (HTML reader spec §3, review #5).
package base

// The punctuation CommonMark lets a backslash escape. Restricted to that set on
// purpose: escaping a letter is not an escape, it is a backslash followed by a
// letter, and treating it as one would eat backslashes out of Windows paths.
// `%` and `&` are NOT in it -- see the HTML reader spec §3.9 items 4 and 5.
md_escapable :: proc(c: u8) -> bool {
	switch c {
	case '\\', '`', '*', '_', '{', '}', '[', ']', '(', ')', '#', '+', '-', '.', '!', '|', '~', '<', '>', '"', '$', '\'', ',', ':', ';', '=', '?', '@', '^':
		return true
	}
	return false
}
