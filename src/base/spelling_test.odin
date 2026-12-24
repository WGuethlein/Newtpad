#+build-project-name !product
package base

import "core:strings"
import "core:testing"

@(test)
test_us_spelling_rewrites_old_spellings :: proc(t: ^testing.T) {
	cases := [?][2]string {
		{"md_callout_grey", "md_callout_gray"},
		{"Md_Callout_Grey", "Md_Callout_Gray"},
		{"MD_CALLOUT_GREY", "MD_CALLOUT_GRAY"},
		{"colour", "color"},
		{"Edit Colour Rules", "Edit Color Rules"},
		{"centre the licence", "center the license"},
		{"Behaviour", "Behavior"},
		{"cancelled", "canceled"},
	}
	for c in cases {
		got, changed := us_spelling(c[0])
		testing.expectf(t, changed && got == c[1], "us_spelling(%q) = %q, %v (want %q)", c[0], got, changed, c[1])
	}
	// A name already in the new spelling is returned as it is, unchanged.
	for s in ([]string{"md_callout_gray", "Syn_Keyword", "", "gr", "progress"}) {
		got, changed := us_spelling(s)
		testing.expectf(t, !changed && got == s, "us_spelling(%q) = %q, %v (want it unchanged)", s, got, changed)
	}
}

// A .lang file written before v0.142.0 can name a role in its old spelling.
// The roles here are local: the program's list holds Md_Callout_Gray as a fill
// role, and the point is only that the old name lands on the new one.
@(test)
test_lang_role_old_spelling_lands :: proc(t: ^testing.T) {
	roles := Lang_Roles{[]string{"Text_Primary", "Md_Callout_Gray"}, []string{"Bg_Base", "Bg_Gray"}}
	r, ok := lang_role_index(roles, "Md_Callout_Grey")
	testing.expectf(t, ok && r == 1, "Md_Callout_Grey -> %d, %v (want 1, the Md_Callout_Gray slot)", r, ok)

	src := "format = 1\nid = \"t\"\nname = \"T\"\n[[keywords]]\nrole = \"Md_Callout_Grey\"\nwords = [\"quiet\"]\n"
	d, errs, _, pok := lang_parse(src, roles)
	testing.expectf(t, pok, "a definition naming Md_Callout_Grey loads (%d errors)", len(errs))
	if pok {
		toks: [64]Token
		line := "a quiet word"
		n, _ := lex_lang(&d, transmute([]u8)line, .Normal, toks[:])
		at := strings.index(line, "quiet")
		testing.expectf(t, lang_role_at(toks[:n], at, 5) == 1, "...and colors `quiet` with Md_Callout_Gray")
		lang_destroy(&d)
	}

	// A fill role in its old spelling is still refused as a fill role, not
	// as an unknown name: the message names the real problem.
	src2 := "format = 1\nid = \"t\"\nname = \"T\"\n[[keywords]]\nrole = \"Bg_Grey\"\nwords = [\"quiet\"]\n"
	d2, errs2, _, ok2 := lang_parse(src2, roles)
	if ok2 {lang_destroy(&d2)}
	testing.expectf(t, !ok2 && len(errs2) > 0 && strings.contains(errs2[0].msg, "background role"), "Bg_Grey is refused as a background role (%v)", errs2[0].msg if len(errs2) > 0 else "")
}
