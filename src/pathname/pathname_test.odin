#+build-project-name !product
package pathname

import "core:math/rand"
import "core:path/filepath"
import "core:strings"
import "core:testing"

@(test)
same_parts_as_core :: proc(t: ^testing.T) {
	check :: proc(t: ^testing.T, p: string) {
		testing.expectf(t, base(p) == filepath.base(p), "base %q: core %q, ours %q", p, filepath.base(p), base(p))
		testing.expectf(t, dir(p) == filepath.dir(p), "dir %q: core %q, ours %q", p, filepath.dir(p), dir(p))
		testing.expectf(t, ext(p) == filepath.ext(p), "ext %q: core %q, ours %q", p, filepath.ext(p), ext(p))
	}
	join_check :: proc(t: ^testing.T, e: []string) {
		want, _ := filepath.join(e, context.temp_allocator)
		got, _ := join(e, context.temp_allocator)
		testing.expectf(t, want == got, "join %q: core %q, ours %q", e, want, got)
	}
	for p in ([]string {"", ".", "..", "C:", "C:\\", "C:\\a", "C:/a/b.txt", "a\\b\\", "\\\\host\\share\\a.b.c", "\\\\?\\C:\\x\\y.z", "\\\\.\\pipe\\a", "\\\\host", "über\\漢.字"}) {
		check(t, p)
		join_check(t, {p})
		join_check(t, {p, "tabs", "x.txt"})
	}
	pieces := []string{"\\", "/", "\\\\", ".", "..", "C:", "c:", "1:", "a", "bc", "x.y", "?", "\\\\?\\", "\\\\.\\", "host", " ", "é"}
	rand.reset(7)
	for _ in 0 ..< 200000 {
		free_all(context.temp_allocator)
		words: [3]string
		for &w in words {
			b := strings.builder_make(context.temp_allocator)
			for _ in 0 ..< rand.int_max(6) {strings.write_string(&b, rand.choice(pieces))}
			w = strings.to_string(b)
		}
		check(t, words[0])
		join_check(t, words[:1 + rand.int_max(3)])
	}
}
