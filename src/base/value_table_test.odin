#+build-project-name !product
package base

import "core:math/rand"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"

@(test)
values_are_found_and_put_in_order :: proc(t: ^testing.T) {
	rand.reset(77)
	low :: proc(s: string) -> string {
		b := make([]u8, len(s), context.temp_allocator)
		for &c, i in b {c = s[i] + 32 if s[i] >= 'A' && s[i] <= 'Z' else s[i]}
		return string(b)
	}
	for round in 0 ..< 60 {
		defer free_all(context.temp_allocator)
		v: Value_Table
		defer value_free(&v)
		seen := make(map[string]int, context.temp_allocator)
		list := make([dynamic]string, context.temp_allocator)
		head := "https://example.com/a/long/way/" if round % 3 == 0 else ""
		letters := "aAbB\x00zé0"
		numeric := round % 4 == 1
		for _ in 0 ..< (60000 if round == 4 else 3000) {
			sb := strings.builder_make(context.temp_allocator)
			if numeric {
				strings.write_int(&sb, rand.int_max(4000) - 2000)
				if rand.int_max(3) == 0 {strings.write_string(&sb, ".0")}
			} else {
				if rand.int_max(5) > 0 {strings.write_string(&sb, head)}
				for _ in 0 ..< rand.int_max(5 + round % 13) {strings.write_byte(&sb, letters[rand.int_max(len(letters))])}
			}
			s := strings.to_string(sb)
			if rand.int_max(100) == 0 {s = ""}
			i, ok := value_add(&v, s)
			k, had := seen[s]
			if !had {
				k = len(list)
				seen[s] = k
				append(&list, s)
			}
			if !ok || i != k {testing.expectf(t, false, "%q has number %d, not %d", s, i, k);return}
		}
		number := proc(s: string) -> f64 {f, _ := strconv.parse_f64(s);return f}
		for how in Value_Order {
			if (how == .Number || how == .List_Number) != numeric {continue}
			order := value_order(&v, how, number)
			defer delete(order)
			if !testing.expect_value(t, len(order), len(list)) {return}
			for k in 1 ..< len(order) {
				a, b := list[order[k - 1].i], list[order[k].i]
				good: bool
				switch how {
				case .Text:
					good = a < b
				case .Number:
					good = a == "" || b != "" && number(a) <= number(b)
				case .List:
					good = low(a) < low(b) || low(a) == low(b) && a < b
				case .List_Number:
					good = a == "" || b != "" && (number(a) < number(b) || number(a) == number(b) && a < b)
				}
				if !good {testing.expectf(t, false, "%v: %q before %q", how, a, b);return}
			}
			seen_all := make([]bool, len(order), context.temp_allocator)
			for k in order {seen_all[k.i] = true}
			testing.expect(t, slice.all_of(seen_all, true))
		}
		order := value_order(&v, .Text)
		defer delete(order)
		testing.expect(t, value_renumber(&v, order))
		for _ in 0 ..< 50 {
			s := list[rand.int_max(len(list))]
			i, ok := value_find(&v, s, proc(a, b: string, _: rawptr) -> bool {return a < b}, nil)
			testing.expect(t, ok && value_at(&v, i) == s)
		}
		stop := true
		v.stop = &stop
		testing.expect(t, value_order(&v, .Text) == nil)
	}
}
