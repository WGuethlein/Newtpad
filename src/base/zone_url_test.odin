#+build-project-name !product
package base

import "core:testing"

// The zone lookup's URL is exactly `\\host\newtpad\zone` (an earlier change review, attack
// 4/7): every other test fakes the zone, so only this pins what reaches urlmon.
@(test)
zone_lookup_url_shape :: proc(t: ^testing.T) {
	cases := [][2]string {
		{"files", `\\files\newtpad\zone`},
		{"10.1.2.3", `\\10.1.2.3\newtpad\zone`},
		{"xn--mnchen-3ya.example", `\\xn--mnchen-3ya.example\newtpad\zone`},
		{"nas_01.intranet.test", `\\nas_01.intranet.test\newtpad\zone`},
	}
	for c in cases {
		got := zone_lookup_url(c[0])
		testing.expectf(t, got == c[1], "zone_lookup_url(%q) = %q, want %q", c[0], got, c[1])
	}
	// Not a normal-form host: no URL, so no lookup.
	for h in ([]string{"", "Files", "a/b", `a\b`, "a b", "file://x", ".x", "x.", "x@ssl", "x:80"}) {
		got := zone_lookup_url(h)
		testing.expectf(t, got == "", "zone_lookup_url(%q) = %q, want \"\"", h, got)
	}
}
