#+build-project-name !product
// Tests of Text_Set, against looking for each text in turn.
package base

import "core:math/rand"
import "core:strings"
import "core:testing"

@(private = "file")
model_hidden :: proc(line: string, texts: []string, fold: bool) -> bool {
	for t in texts {
		if t == "" {continue}
		if fold && has(line, t) || strings.contains(line, t) {return true}
	}
	return false
}

// The line, read in parts that end anywhere.
@(private = "file")
set_hidden :: proc(set: ^Text_Set, line: string) -> (hidden: bool, ended: bool) {
	state: i32
	b := transmute([]u8)line
	for len(b) > 0 {
		k := 1 + rand.int_max(len(b))
		i, why := text_set_read(set, &state, b[:k])
		if why != 0 {return why == TEXT_SET_HIT, i < k}
		b = b[k:]
	}
	return false, false
}

@(test)
test_text_set_model :: proc(t: ^testing.T) {
	few := [?]string{"a", "b", "A", "B", " ", "é", "É", "è"}
	many := [?]string{"a", "k", "K", "\u212A", "s", "ſ", "S", "é", "É", "п", "П", "Å", "\u212B", "θ", "ϴ", "Ⴀ", "ⴀ", "𐐀", "𐐨", "日"}
	letters := few[:]
	word :: proc(letters: []string, n: int) -> string {
		sb := strings.builder_make(context.temp_allocator)
		for _ in 0 ..< n {strings.write_string(&sb, letters[rand.int_max(len(letters))])}
		return strings.to_string(sb)
	}
	hidden_n := 0
	for run in 0 ..< 12_000 {
		letters = few[:] if run % 3 == 0 else many[:]
		texts := make([]string, rand.int_max(12), context.temp_allocator)
		for &x in texts {x = word(letters, rand.int_max(6))}
		fold := run % 2 == 0
		set, ok := text_set_make(texts, fold)
		testing.expect(t, ok, "made")
		for _ in 0 ..< 6 {
			line := word(letters, rand.int_max(40))
			want := model_hidden(line, texts, fold)
			got, _ := set_hidden(set, strings.concatenate({line, "\nabABcé aaaa"}, context.temp_allocator))
			if want {hidden_n += 1}
			if got != want {
				testing.expectf(t, false, "%q with %q, fold %v: %v", line, texts, fold, got)
				return
			}
		}
		text_set_free(set)
		if run % 200 == 0 {free_all(context.temp_allocator)}
	}
	testing.expectf(t, hidden_n > 2000, "enough lines are hidden: %d", hidden_n)
}

@(test)
test_text_set_edges :: proc(t: ^testing.T) {
	// The end of one is the beginning of another, and one lies inside another.
	set, _ := text_set_make({"abcd", "bcx", "cxy", "", "q\nr"}, false)
	defer text_set_free(set)
	for c in ([]struct {
			line:   string,
			hidden: bool,
		}{{"abcxy", true}, {"abc", false}, {"ababcd", true}, {"acxz", false}, {"", false}, {"xq", true}, {"r", false}, {"ABCD", false}}) {
		got, _ := set_hidden(set, c.line)
		testing.expectf(t, got == c.hidden, "%q: %v", c.line, got)
	}
	// All bytes, each a text: a byte that is no character is none.
	all: [255]string
	bytes: [256]u8
	k := 0
	for b in 0 ..< 256 {
		bytes[b] = u8(b)
		if b == '\n' {continue}
		all[k] = string(bytes[b:][:1])
		k += 1
	}
	full, ok := text_set_make(all[:], false)
	defer text_set_free(full)
	testing.expect(t, ok, "made")
	for b in 0 ..< 256 {
		state: i32
		_, why := text_set_read(full, &state, bytes[b:][:1])
		testing.expect_value(t, why, TEXT_SET_END if b == '\n' else TEXT_SET_HIT if b < 0x80 else 0)
	}
}
