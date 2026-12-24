// Layer: base -- the old (British) spellings a user's file can still hold.
//
// Newtpad writes American English since v0.142.0. A name a user
// typed into one of their own files -- a theme key, a rules.txt or .lang role --
// must keep working in the spelling it was written in, so every reader of such
// a name tries it as written first and, only when that finds nothing, tries it
// again through us_spelling. Names are never written back in the old spelling.
//
// The only stored name the conversion renamed is the `Md_Callout_Grey` role
// (theme key `md_callout_grey`). The other pairs are here for the command
// palette, where a typed "colour" should still find "Edit Color Rules…", and so
// that a future rename of a name holding one of them is covered without a new
// table.
package base

import "core:strings"

US_SPELLING_PAIRS :: [?][2]string {
	{"grey", "gray"},
	{"colour", "color"},
	{"centre", "center"},
	{"behaviour", "behavior"},
	{"licence", "license"},
	{"cancelled", "canceled"},
}

// `s` with every old spelling replaced by the new one, matched without regard
// to case; each replaced letter keeps the case it had (`Grey` -> `Gray`,
// `GREY` -> `GRAY`). changed=false, and `s` itself, when there was nothing to
// replace. Temp-allocated.
@(optimization_mode = "favor_size")
us_spelling :: proc(s: string) -> (out: string, changed: bool) {
	pairs := US_SPELLING_PAIRS
	b: strings.Builder
	i := 0
	outer: for i < len(s) {
		for p in pairs {
			old, new := p[0], p[1]
			if i + len(old) <= len(s) && strings.equal_fold(s[i:i + len(old)], old) {
				if !changed {
					changed = true
					b = strings.builder_make(0, len(s) + 8, context.temp_allocator)
					strings.write_string(&b, s[:i])
				}
				for k in 0 ..< len(new) {
					c := new[k]
					// The case of the old letter at the same place, or of the last
					// one when the new spelling is longer.
					ref := s[i + min(k, len(old) - 1)]
					if ref >= 'A' && ref <= 'Z' && c >= 'a' && c <= 'z' {c -= 'a' - 'A'}
					strings.write_byte(&b, c)
				}
				i += len(old)
				continue outer
			}
		}
		if changed {strings.write_byte(&b, s[i])}
		i += 1
	}
	if !changed {return s, false}
	return strings.to_string(b), true
}
