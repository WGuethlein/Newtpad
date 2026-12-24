#+build-project-name !product
package base

import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"
import "core:unicode/utf8"

// Where the whole characters of `s` begin, and its end, by the walk.
@(private = "file")
whole_stops :: proc(s: string) -> []int {
	l := make([dynamic]int, context.temp_allocator)
	w: Whole_Walk
	it := char_iter(s)
	for r, off in char_next(&it) {if whole_step(&w, r) {append(&l, off)}}
	append(&l, len(s))
	return l[:]
}

// Our own table; `|` stands between two whole characters.
@(test)
test_whole_table :: proc(t: ^testing.T) {
	for want in ([]string {
			"a|b|c",
			"a|\r\n|b",
			"\n|\r|\r\n|\n",
			"e\u0301|x",
			"\n|\u0301|a", // an accent after a line break stands alone
			"\t|\u0301|a",
			" \u0301|a",
			"e\u0301\u0327\u20DD|x",
			"🇩🇪|🇫🇷|🇮|a",
			"a|🇩🇪|🇫🇷",
			"🇩\u200D|🇪",
			"🇩\u0301|🇪🇫",
			"👨\u200D👩\u200D👧\u200D👦|👨",
			"👍🏽|👍|🏳\uFE0F\u200D🌈|❤\uFE0F|x",
			"👩🏽\u200D🚀|🚀",
			"a\u200D|👩", // a joiner joins two pictures only
			"👩\u200D\u200D|👩",
			"👩\u200D\u0301|👩",
			"👩\u0301\u200D👩",
			"👩\u200D|a",
			"1\uFE0F\u20E3|2",
			"🏴\U000E0067\U000E0062\U000E0065\U000E006E\U000E0067\U000E007F|🏴",
			"ᄒ\u1161\u11AB|ᄀ\u1173\u11AF", // Hangul from its parts
			"ᄀᄀ가\u11A8|ᄀ각\u11A8|가\u1161|각|\u1161\u11A8\u11A8",
			"한|국|어",
			"क\u094Dष|क|ष",
			"क\u094D\u200Dत|न\u093F",
			"क\u093Cत"[:6] + "|त",
			"क\u094D|a|क\u093F|त",
			"\u0600१|\u0600|\n",
			"กำ|ก",
			"a|\u200B|b|\u202E|c|\u00AD|\uFEFF|\u2028|d",
			"a|\x92|\xC3|\u0301|b", // a byte that is not text: nothing joins it
			"\x9F|\u200D|👩",
			"中\U000E0100|中|文",
			"©\u0301|®",
		}) {
		s, _ := strings.remove_all(want, "|", context.temp_allocator)
		got := strings.builder_make(context.temp_allocator)
		stops := whole_stops(s)
		for at, k in stops[:len(stops) - 1] {
			if k > 0 {strings.write_byte(&got, '|')}
			strings.write_string(&got, s[at:stops[k + 1]])
		}
		testing.expectf(t, strings.to_string(got) == want, "got %q, want %q", strings.to_string(got), want)
	}
}

// Every text of three code points, one of each class, against the rules in Odin's own library. That one was checked with Unicode's GraphemeBreakTest.txt on
// 2026-12-23: 1,186 of 1,187, all but a joiner between two halves of flags. It does not know
// the controls above U+0300.
@(test)
test_whole_other_reader :: proc(t: ^testing.T) {
	SAMPLES := [?]rune{'a', ' ', 0x00, '\r', '\n', 0x7F, 0xE9, 0x300, 0x308, 0x34F, 0x200C, 0x903, 0x600, 0x1F1E6, 0x1F1FF, 0x1F469, 0xA9, 0x2764, 0x1F3FD, 0x200D, 0x915, 0x937, 0x94D, 0x93C, 0x1100, 0x1160, 0x11A8, 0xAC00, 0xAC01, 0x4E2D, 0x378}
	bad, texts, first := 0, 0, ""
	one :: proc(rs: []rune, bad, texts: ^int, first: ^string) {
		// What the other reader gets wrong (GB9b and GB12 after a control or a prepended sign,
		// GB9c without a linker, GB13 over a joiner).
		for r, i in rs[:len(rs) - 1] {
			#partial switch whole_class(r) {
			case .CR, .LF, .Control, .Prepend:
				return
			case .Flag:
				if whole_class(rs[i + 1]) != .Flag && whole_class(rs[len(rs) - 1]) == .Flag {return}
			case .Joiner:
				if whole_class(rs[i + 1]) == .Consonant {return}
			}
		}
		s := utf8.runes_to_string(rs, context.temp_allocator)
		gs, _, _, _ := utf8.decode_grapheme_clusters(s, true, context.temp_allocator)
		texts^ += 1
		stops := whole_stops(s)
		same := len(gs) == len(stops) - 1
		if same {for g, k in gs {same &&= g.byte_index == stops[k]}}
		if !same {
			bad^ += 1
			if first^ == "" || len(s) < len(first^) {first^ = s}
		}
	}
	for a in SAMPLES {
		for b in SAMPLES {
			for c in SAMPLES {one({a, b, c}, &bad, &texts, &first)}
		}
		if bad == 0 {free_all(context.temp_allocator)}
	}
	testing.expectf(t, bad == 0, "%d of %d texts, for one %q", bad, texts, first)
}

@(private = "file")
rnd :: proc(r: ^u64, n: int) -> int {
	r^ ~= r^ << 13
	r^ ~= r^ >> 7
	r^ ~= r^ << 17
	return int(r^ % u64(n))
}

// At one place, against the walk from the start: at every byte of random texts, bytes that are
// no text among them, in a slice and in a tree of small pieces.
@(test)
test_whole_places :: proc(t: ^testing.T) {
	PARTS := [?]string{"a", "b", " ", "\r\n", "\n", "\r", "\u0301", "\u200D", "\uFE0F", "👩", "👧", "🇩", "🇪", "🇫", "🏽", "क", "\u094D", "ष", "ᄀ", "\u1161", "\u11A8", "가", "\u0600", "\x92", "\xE2\x80", "\xED\xA0\xBD", "中", "é"}
	seed := u64(0x9E3779B97F4A7C15)
	wrong, first := 0, ""
	for round in 0 ..< 3000 {
		b := strings.builder_make(context.temp_allocator)
		few := round % 3 == 0 // long runs of a few parts: flags, marks, joined pictures
		from := rnd(&seed, len(PARTS) - 4)
		for _ in 0 ..< 1 + rnd(&seed, 400 if round % 50 == 0 else 14) {
			strings.write_string(&b, PARTS[from + rnd(&seed, 4)] if few else PARTS[rnd(&seed, len(PARTS))])
		}
		s := strings.to_string(b)
		text := transmute([]u8)s
		stops := whole_stops(s)
		pt := pt_init(nil)
		for at := 0; at < len(s); {
			n := min(1 + rnd(&seed, 9), len(s) - at)
			pt_insert(&pt, at, text[at:at + n])
			at += n
		}
		for i in 0 ..= len(s) {
			k, on := slice.binary_search(stops, i)
			floor := stops[k] if on else stops[k - 1]
			next := stops[min(k + 1, len(stops) - 1)] if on else stops[k]
			prev := stops[max(k - 1, 0)]
			land := i if on else (floor if s[floor] == '\r' else next)
			back := whole_back(text, i)
			ok := whole_floor(text, i) == floor && whole_next(text, i) == next && whole_prev(text, i) == prev && whole_land(text, i) == land
			ok &&= whole_floor(&pt, i) == floor && whole_next(&pt, i) == next && whole_prev(&pt, i) == prev && whole_land(&pt, i) == land
			ok &&= whole_back(&pt, i) == back && (i == 0 ? back == 0 : back >= prev && back < i)
			if !ok {
				wrong += 1
				if first == "" || len(s) < len(first) {first = strings.clone(s, context.temp_allocator)}
			}
		}
		pt_destroy(&pt)
	}
	testing.expectf(t, wrong == 0, "%d places wrong, for one in %q", wrong, first)
}

@(test)
test_whole_back :: proc(t: ^testing.T) {
	// `|` is where Backspace at the end deletes from.
	for r in ([]string{"a|b", "ae|\u0301", "ae\u0301|\u0327", "x|👨\u200D👩\u200D👧", "🇩🇪|🇫🇷", "x|👍🏽", "x|1\uFE0F\u20E3", "x|❤\uFE0F", "x|中\U000E0100", "a|\r\n", "a\r\n|b", "ᄒ\u1161|\u11AB", "क|\u094D", "a|\x92", "가|각", "|a", "x\u200D|\u0301"}) {
		s, _ := strings.remove_all(r, "|", context.temp_allocator)
		testing.expect_value(t, whole_back(transmute([]u8)s, len(s)), strings.index_byte(r, '|'))
	}
	testing.expect_value(t, whole_back([]u8{}, 0), 0)
}

// A letter with 100,000 accents is one whole character and costs one key press no time to
// speak of; a text without an end of them is cut and still goes on. A family over the border
// of every read.
@(test)
test_whole_long :: proc(t: ^testing.T) {
	marks := strings.repeat("\u0301", 100_000, context.temp_allocator)
	s := strings.concatenate({"xe", marks, "y"}, context.temp_allocator)
	pt := pt_init(transmute([]u8)s)
	defer pt_destroy(&pt)
	end := len(s) - 1
	from := time.tick_now()
	testing.expect_value(t, whole_next(&pt, 1), end)
	testing.expect_value(t, whole_prev(&pt, end), 1)
	testing.expect_value(t, whole_floor(&pt, end / 2 | 1), 1)
	testing.expect_value(t, whole_land(&pt, end / 2 | 1), end)
	testing.expect_value(t, whole_back(&pt, end), end - 2)
	took := time.duration_milliseconds(time.tick_since(from))
	testing.expectf(t, took < 1000, "%f ms", took)

	huge := strings.concatenate({"e", strings.repeat(marks, 15, context.temp_allocator)}, context.temp_allocator)
	h := pt_init(transmute([]u8)huge)
	defer pt_destroy(&h)
	at, steps := 0, 0
	for at < len(huge) && steps < 10 {at = whole_next(&h, at);steps += 1}
	testing.expect_value(t, at, len(huge))
	for at > 0 && steps < 20 {at = whole_prev(&h, at);steps += 1}
	testing.expect_value(t, at, 0)

	FAMILY :: "👨\u200D👩\u200D👧\u200D👦"
	for at in ([]int{256, 512, 4096, 65536}) do for back in 0 ..= len(FAMILY) {
		text := strings.concatenate({strings.repeat("a", at - back, context.temp_allocator), FAMILY, "b"}, context.temp_allocator)
		p := pt_init(transmute([]u8)text)
		lo := at - back
		testing.expect_value(t, whole_next(&p, lo), lo + len(FAMILY))
		testing.expect_value(t, whole_prev(&p, lo + len(FAMILY)), lo)
		testing.expect_value(t, whole_next(&p, lo - 1), lo)
		pt_destroy(&p)
	}
}

// Word steps, both ways, against a list of whole characters each with the class of its first
// byte: a stop is where a character that is no space follows one of another class.
@(test)
test_whole_words :: proc(t: ^testing.T) {
	PARTS := [?]string{"a", "b", " ", "!", "#", "\r\n", "\u0301", "\u200D", "👩", "🇩", "\u0600", "中", "\x92"}
	seed := u64(0x2545F4914F6CDD1D)
	wrong, first := 0, ""
	for _ in 0 ..< 2000 {
		b := strings.builder_make(context.temp_allocator)
		for _ in 0 ..< 1 + rnd(&seed, 12) {strings.write_string(&b, PARTS[rnd(&seed, len(PARTS))])}
		s := strings.to_string(b)
		pt := pt_init(transmute([]u8)s)
		stops := whole_stops(s)
		tokens := make([dynamic]int, context.temp_allocator)
		append(&tokens, 0)
		for at, k in stops[:len(stops) - 1] {
			if k > 0 && char_class(s[at]) != .Space && char_class(s[at]) != char_class(s[stops[k - 1]]) {append(&tokens, at)}
		}
		append(&tokens, len(s))
		for at in stops {
			r, l := len(s), 0
			for x in tokens {if x > at {r = x;break}}
			for x in tokens {if x < at {l = x}}
			if pt_word_right(&pt, at) != r || pt_word_left(&pt, at) != l {
				wrong += 1
				if first == "" || len(s) < len(first) {first = s}
			}
		}
		pt_destroy(&pt)
	}
	testing.expectf(t, wrong == 0, "%d steps wrong, for one in %q", wrong, first)
}
