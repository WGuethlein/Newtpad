#+build-project-name !product
package base

import "core:strings"
import "core:testing"
import "core:unicode/utf8"

@(private = "file")
name_is :: proc(t: ^testing.T, text, want: string, loc := #caller_location) {
	buf: [TEXT_NAME_BYTES]u8
	got := text_name(transmute([]u8)text, &buf)
	testing.expectf(t, got == want, "%q: %q, want %q", text, got, want, loc = loc)
}

@(test)
text_name_first_words :: proc(t: ^testing.T) {
	name_is(t, "", "")
	name_is(t, "Shopping", "Shopping")
	name_is(t, "Shopping list\nmilk", "Shopping list")
	name_is(t, "\r\n\r\n   \r\n  Call Anna  \r\nx", "Call Anna")
	name_is(t, "a\t\tb   c", "a b c")
	name_is(t, "Shopping:", "Shopping")
	name_is(t, "What now?", "What now?")
	name_is(t, "42", "42")
	// No word: the next line that has one, else no name.
	name_is(t, "---\ntitle: Foo", "title: Foo")
	name_is(t, "!!!\n...\n", "")
	name_is(t, " \n\t\n", "")
	name_is(t, "{\n  \"name\": \"newtpad\",\n}", "\"name\": \"newtpad\"")
}

@(test)
text_name_marks :: proc(t: ^testing.T) {
	name_is(t, "# Plan for May", "Plan for May")
	name_is(t, "### Plan ###", "Plan")
	name_is(t, "#hashtag", "#hashtag")
	name_is(t, "- milk\n- eggs", "milk")
	name_is(t, "- [ ] pay rent", "pay rent")
	name_is(t, "* [x] pay rent", "pay rent")
	name_is(t, "• milk", "milk")
	name_is(t, "12. twelve", "twelve")
	name_is(t, "3) three", "three")
	name_is(t, "> > quoted", "quoted")
	name_is(t, "**Bold** move", "Bold** move")
	name_is(t, "**Bold**", "Bold")
	name_is(t, "`make all`", "make all")
	name_is(t, "-5 degrees", "-5 degrees")
	name_is(t, "3.14 is pi", "3.14 is pi")
	name_is(t, "2026-12-23 log", "2026-12-23 log")
	// While the item is typed there is always a name, once there was one.
	for s in ([?][2]string{{"-", ""}, {"- ", ""}, {"- m", "m"}, {"1", "1"}, {"1.", "1."}, {"1. ", "1."}, {"1. m", "m"}, {"1. !", "1. !"}, {"#", ""}, {"# ", ""}, {"# P", "P"}}) {
		name_is(t, s[0], s[1])
	}
}

@(test)
text_name_length :: proc(t: ^testing.T) {
	name_is(t, "the quick brown fox jumps over the lazy dog", "the quick brown fox jumps over the lazy")
	forty := strings.repeat("x", 40, context.temp_allocator)
	name_is(t, strings.repeat("x", 3000, context.temp_allocator), forty)
	name_is(t, strings.concatenate({"see ", strings.repeat("y", 100, context.temp_allocator)}, context.temp_allocator), strings.concatenate({"see ", strings.repeat("y", 36, context.temp_allocator)}, context.temp_allocator))
	// Grown letter by letter, a name changes its beginning never and is always valid.
	long := "Frühstück 早餐 שלום עולם और यह बहुत लंबा है 👨‍👩‍👧 end of it all, really"
	prev: [TEXT_NAME_BYTES]u8
	prev_n := 0
	it := char_iter(long)
	for {
		_, _, ok := char_next(&it)
		if !ok {break}
		buf: [TEXT_NAME_BYTES]u8
		got := text_name(transmute([]u8)long[:it.at], &buf)
		testing.expectf(t, utf8.valid_string(got) && char_count(got) <= TEXT_NAME_MAX, "%q", got)
		k := min(len(got), prev_n)
		testing.expectf(t, got[:k] == string(prev[:k]), "%q after %q", got, string(prev[:prev_n]))
		prev_n = copy(prev[:], got)
	}
	// A letter and its accent, or an emoji of three, is not cut in two.
	name_is(t, strings.concatenate({strings.repeat("x", 39, context.temp_allocator), "e\u0301z"}, context.temp_allocator), strings.repeat("x", 39, context.temp_allocator))
}

@(test)
text_name_odd_text :: proc(t: ^testing.T) {
	name_is(t, "שלום עולם", "שלום עולם")
	name_is(t, "買い物リスト\n牛乳", "買い物リスト")
	name_is(t, "\ufeffHi", "Hi")
	name_is(t, "a\u202eb\u2066c", "abc") // nothing that turns round the window title
	name_is(t, "a\x00b\x1b[0m", "ab[0m")
	name_is(t, "caf\xc3\nx", "caf") // a damaged letter
	name_is(t, "\xff\xfe\xff\nok", "ok")
	// Letters that draw nothing are no name, alone or in one.
	for r in ([?]string{"\u3164", "\u115f", "\u1160", "\u2800", "\uffa0"}) {
		name_is(t, r, "")
		name_is(t, strings.concatenate({r, r, "\nnext"}, context.temp_allocator), "next")
		name_is(t, strings.concatenate({"a", r, "b"}, context.temp_allocator), "ab")
	}
	// Nothing in the first 4 KB: no name, and no long look.
	name_is(t, strings.concatenate({strings.repeat("\n", TEXT_NAME_SCAN, context.temp_allocator), "late"}, context.temp_allocator), "")
}

@(test)
file_name_safe_test :: proc(t: ^testing.T) {
	for c in ([?][2]string {
			{"Shopping list", "Shopping list"},
			{"What now?", "What now"},
			{"10/12 call: Anna", "10-12 call Anna"},
			{"a:b", "a-b"},
			{"\"name\": \"newtpad\"", "name newtpad"},
			{"C:\\dir\\f", "C--dir-f"},
			{"end...", "end"},
			{"%TEMP%\\x", "TEMP-x"},
			{"50% off", "50 off"},
			{"<<<>>>", ""},
			{"con", "_con"},
			{"NUL.txt notes", "_NUL.txt notes"},
			{"COM1", "_COM1"},
			{"company", "company"},
			{"v1.2 notes", "v1.2 notes"},
			{"买/卖", "买-卖"},
		}) {
		got := file_name_safe(c[0])
		testing.expectf(t, got == c[1], "%q: %q, want %q", c[0], got, c[1])
	}
}
