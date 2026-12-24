#+build-project-name !product
package say

import "core:fmt"
import "core:testing"

// The same line from both, for every flag and size in front of every verb the type takes.
@(test)
same_words_as_core_fmt :: proc(t: ^testing.T) {
	Small :: enum u8 {Zero, One, Many = 200}
	Signed :: enum {Neg = -5, Zero = 0, Big = 1 << 40}
	Named :: distinct i32
	flags := []string{"", "-", "0", "+", " ", "#", "+0", "-0", "0#", "+ ", "- "}
	sizes := []string{"", "1", "2", "4", "9", "20", ".0", ".1", ".2", "10.2", "6.0", ".7"}
	count := 0
	same :: proc(t: ^testing.T, count: ^int, flags, sizes: []string, v: any, verbs: string) {
		for verb in verbs {for f in flags {for z in sizes {
			form := fmt.tprintf("a%%%s%s%cb", f, z, verb)
			want, got := fmt.tprintf(form, v), tprintf(form, v)
			testing.expectf(t, want == got, "%s of %v: core %q, say %q", form, v, want, got)
			count^ += 1
		}}}
	}
	ints := []i64{0, 1, -1, 7, 42, 255, -128, 65535, 1000000, min(i64), max(i64)}
	for n in ints {
		same(t, &count, flags, sizes, n, "dvixX")
		same(t, &count, flags, sizes, u64(n), "dvxX")
		same(t, &count, flags, sizes, i32(n), "dvxX")
		same(t, &count, flags, sizes, u32(n), "dvxX")
		same(t, &count, flags, sizes, i16(n), "dvxX")
		same(t, &count, flags, sizes, u16(n), "dvxX")
		same(t, &count, flags, sizes, i8(n), "dvxX")
		same(t, &count, flags, sizes, u8(n), "dvxX")
		same(t, &count, flags, sizes, Named(n), "dvxX")
		same(t, &count, flags, sizes, uintptr(n), "dvxX")
		same(t, &count, flags, sizes, rawptr(uintptr(n)), "pvxX")
		same(t, &count, flags, sizes, n > 0, "vt")
	}
	for f in ([]f64{0, 1, -1, 0.5, 1.005, 3.14159265, -2.5, 1e9, 1e21, 1e-7, 123456.789, 1e308, 1 / f64(ints[0]), -1 / f64(ints[0])}) {
		same(t, &count, flags, sizes, f, "fvge")
		same(t, &count, flags, sizes, f32(f), "fvge")
	}
	for r in ([]rune{'a', '\n', 'é', '漢', '🎉', '"', 0, 0xFFFD}) {
		same(t, &count, flags, sizes, r, "cvqdxX")
		same(t, &count, flags, sizes, i32(r), "c")
	}
	texts := []string{"", "a", "plain text", "über", "漢字 🎉", "tab\tnl\n \"q\" \\ \x01 \x7f", "\xff\xfe bad", "%d {}"}
	for s in texts {
		same(t, &count, flags, sizes, s, "svq")
		c := fmt.ctprintf("%s", s)
		same(t, &count, flags, sizes, c, "svq")
	}
	for e in Small {same(t, &count, flags, sizes, e, "svqd")}
	same(t, &count, flags, sizes, Small(9), "svqd")
	for e in ([]Signed{.Neg, .Zero, .Big, Signed(3), Signed(-9)}) {same(t, &count, flags, sizes, e, "svqd")}
	testing.expect(t, count > 10000)
}

@(test)
same_lines_as_core_fmt :: proc(t: ^testing.T) {
	line :: proc(t: ^testing.T, form: string, args: ..any) {
		want, got := fmt.tprintf(form, ..args), tprintf(form, ..args)
		testing.expectf(t, want == got, "%q: core %q, say %q", form, want, got)
	}
	line(t, "")
	line(t, "%d %d %v %d", u128(0), max(u128), u128(1) << 64, transmute(u128)[16]u8{0 = 1, 15 = 9})
	line(t, "no verb")
	line(t, "100%% of %d, %s", 3, "x")
	line(t, "%s%s", "a", "b")
	line(t, "a {{b}} }", )
	line(t, "%d and %d", 1)
	line(t, "%d", 1, "two", 3)
	line(t, "%s", nil)
	line(t, "[%9.1f] %s %s\n", 12.25, "WARN", "é")
	line(t, "%-34s|%10s|%10.2f", "mark", "delta", 1.234)
	line(t, "0x%04X %08X %02x", 0x10DE, u32(0xC0000005), u8(7))

	buf: [8]u8
	core_buf: [8]u8
	testing.expect_value(t, bprintf(buf[:], "%s", "longer than that"), fmt.bprintf(core_buf[:], "%s", "longer than that"))
	testing.expect_value(t, bprintf(buf[:], "%d-%d", 12345, 67890), fmt.bprintf(core_buf[:], "%d-%d", 12345, 67890))
	a := aprintf("%s-%d", "own", 4)
	defer delete(a)
	testing.expect_value(t, a, "own-4")
}

// What the program does not print must be seen, not crash.
@(test)
unknown_types_show :: proc(t: ^testing.T) {
	testing.expect_value(t, tprintf("%v", struct {a: int}{1}), "%!v(type)")
	testing.expect_value(t, tprintf("%d", "text"), "%!d(type)")
	testing.expect_value(t, tprintf("%s", 4), "%!s(type)")
}
