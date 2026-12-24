#+build-project-name !product
package base

import "core:testing"

// The table that moved here from program/markdown.odin:2552 (where it was a
// file-private proc), pasted byte for byte from that line at ac52f62. If the
// moved producer drops or gains a byte, the preview's escapes and the HTML
// reader's escaping both change -- and this fails first.
@(private = "file")
MD_ESCAPABLE_AT_AC52F62 :: "\\`*_{}[]()#+-.!|~<>\"$',:;=?@^"

@(test)
md_escapable_matches_the_moved_table :: proc(t: ^testing.T) {
	want: [256]bool
	for c in transmute([]u8)string(MD_ESCAPABLE_AT_AC52F62) {want[c] = true}
	for c in 0 ..< 256 {
		testing.expectf(t, md_escapable(u8(c)) == want[c], "md_escapable(0x%2x %q) = %v, the old table says %v", c, rune(c), md_escapable(u8(c)), want[c])
	}
	// The two bytes the HTML reader's spec leans on NOT being escapable.
	testing.expect(t, !md_escapable('%'), "% must not be escapable")
	testing.expect(t, !md_escapable('&'), "& must not be escapable")
}
