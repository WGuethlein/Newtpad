#+build-project-name !product
// Tests of the case folding. fold_pairs.txt is what Python's str.casefold says of every single
// letter that it changes to one other letter (Unicode 15.1): "from to", in hex.
package base

import "core:math/rand"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"

@(private = "file")
pairs :: proc() -> (out: [dynamic][2]rune) {
	out = make([dynamic][2]rune, context.temp_allocator)
	s := #load("fold_pairs.txt", string)
	for line in strings.split_lines_iterator(&s) {
		k := strings.index_byte(line, ' ')
		if k < 0 {continue}
		a, _ := strconv.parse_int(line[:k], 16)
		b, _ := strconv.parse_int(line[k + 1:], 16)
		append(&out, [2]rune{rune(a), rune(b)})
	}
	return
}

@(test)
test_fold_against_casefold :: proc(t: ^testing.T) {
	to := make(map[rune]rune, context.temp_allocator)
	missing := 0
	for p in pairs() {
		to[p[0]] = p[1]
		if !fold_same(p[0], p[1]) || !fold_same(p[1], p[0]) {
			missing += 1
			testing.expectf(t, false, "U+%04X and U+%04X are one letter", int(p[0]), int(p[1]))
		}
	}
	testing.expect(t, len(to) > 1400, "all of the pairs")
	// The other way: all forms that we give have one casefold, and each form gives the same ones.
	extra := 0
	for r := rune(0); r <= utf8.MAX_RUNE; r += 1 {
		f: [FOLD_FORMS]rune
		n := fold_forms(r, &f)
		for x in f[1:n] {
			g: [FOLD_FORMS]rune
			if fold_forms(x, &g) != n || !fold_same(x, r) {testing.expectf(t, false, "U+%04X and U+%04X have other forms", int(r), int(x))}
			a, b := to[r] or_else r, to[x] or_else x
			if a != b {extra += 1}
		}
	}
	// Letters that str.casefold makes two or three of, and that have one other form here: ẞ and ß, the
	// 27 Greek capitals with an iota beside them (ᾈ and ᾀ), ΐ and ΰ, which Unicode has twice each, and
	// ﬅ and ﬆ. Each is counted from both sides.
	testing.expect_value(t, extra, 2 * 31)
}

// The walk over all pairs gives each letter that has another form once, and only those.
@(test)
test_fold_next :: proc(t: ^testing.T) {
	at: Fold_At
	seen := make(map[rune]rune, context.temp_allocator)
	for l, to in fold_next(&at) {
		testing.expectf(t, l not_in seen, "U+%04X comes once", int(l))
		seen[l] = to
	}
	n := 0
	for r := rune(0); r <= utf8.MAX_RUNE; r += 1 {
		if to := fold_of(r); to != r {
			n += 1
			testing.expectf(t, seen[r] == to, "U+%04X folds to U+%04X", int(r), int(to))
		}
	}
	testing.expect_value(t, len(seen), n)
}

@(private = "file")
folded :: proc(s: string, to: map[rune]rune) -> []rune {
	out := make([dynamic]rune, context.temp_allocator)
	for i := 0; i < len(s); {
		c := char_at(transmute([]u8)s[i:])
		append(&out, rune(-1 - int(s[i])) if c.bad else to[c.r] or_else c.r)
		i += c.size
	}
	return out[:]
}

@(private)
has :: proc(s, q: string) -> bool {
	t, _ := fold_text_make(transmute([]u8)q, true, context.temp_allocator)
	return fold_has(&t, s)
}

@(test)
test_fold_match_model :: proc(t: ^testing.T) {
	to := make(map[rune]rune)
	defer delete(to)
	for p in pairs() {to[p[0]] = p[1]}
	letters := [?]string{"k", "K", "\u212A", "s", "S", "ſ", "é", "É", "Ä", "ä", "п", "П", "σ", "Σ", "ς", "i", "I", "İ", "ı", "Å", "\u212B", "å", "θ", "ϴ", "a", " ", "日", "\xE2", "\xC3", "\xFF", "ꭰ", "Ꭰ", "𐐀", "𐐨"}
	word :: proc(letters: []string, n: int) -> string {
		sb := strings.builder_make(context.temp_allocator)
		for _ in 0 ..< n {strings.write_string(&sb, letters[rand.int_max(len(letters))])}
		return strings.to_string(sb)
	}
	hits, longer := 0, 0
	for run in 0 ..< 60_000 {
		if run % 500 == 0 {free_all(context.temp_allocator)}
		q, s := word(letters[:], 1 + rand.int_max(4)), word(letters[:], rand.int_max(7))
		qf, sf := folded(q, to), folded(s, to)
		want := -1
		if len(sf) >= len(qf) {
			want = 0
			for r, i in qf {if sf[i] != r {want = -1;break}}
			if want == 0 {for _ in qf {want += char_at(transmute([]u8)s[want:]).size}}
		}
		ft, _ := fold_text_make(transmute([]u8)q, true)
		got := fold_match(&ft, transmute([]u8)s)
		// A stray byte that begins a good character is decided by the scan (its `edges`).
		if got >= 0 && got < len(s) && char_floor(transmute([]u8)s, got) != got {got = -1}
		if got != want {testing.expectf(t, false, "%q in %q: %d, want %d", q, s, got, want)}
		if got >= 0 {
			hits += 1
			if got != len(q) {longer += 1}
			testing.expect(t, got <= ft.most && (ft.fixed < 0 || ft.fixed == got) && ft.first[s[0]], "the most, the fixed length and the first byte hold")
			testing.expect(t, fold_equal(q, s[:got]), "and the two are equal")
		}
		fold_text_free(&ft)
	}
	testing.expectf(t, hits > 500 && longer > 50, "%d matches, %d of another length", hits, longer)
	testing.expect(t, has("ПРИВЕТ, мир", "привет") && has("eine Grüße", "GRÜSSE"[:4]) && !has("strasse", "straße") && has("STRAẞE", "straße") && has("abc", ""))
}
