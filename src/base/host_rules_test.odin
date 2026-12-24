#+build-project-name !product
package base

import "core:testing"

@(test)
host_rules_refuse_local_and_literal :: proc(t: ^testing.T) {
	refused := []string {
		"localhost", "localhost.", "LocalHost", "a.localhost", "a.localhost.", "intranet", "intranet.",
		"127.1", "0x7f.1", "0177.0.0.1", "2130706433", "127.0.0.1", "0x7f000001", "1.2.3.4",
		"[::1]", "::1", "::ffff:127.0.0.1", "[fe80::1%25eth0]", "", ".",
	}
	for h in refused {testing.expectf(t, host_is_literal_or_local(h), "host %q should be refused", h)}
	allowed := []string{"example.com", "example.com.", "cdn.example.co.uk", "1.2.3.example.com", "x1.y2"}
	for h in allowed {testing.expectf(t, !host_is_literal_or_local(h), "host %q should be allowed", h)}
}

@(test)
host_rules_ip4_forms :: proc(t: ^testing.T) {
	Case :: struct {
		s:  string,
		v:  u32,
		ok: bool,
	}
	cases := []Case {
		{"127.0.0.1", 0x7F000001, true},
		{"127.1", 0x7F000001, true},
		{"0x7f.1", 0x7F000001, true},
		{"0177.0.0.1", 0x7F000001, true},
		{"2130706433", 0x7F000001, true},
		{"10.0.0.1", 0x0A000001, true},
		{"0", 0, true},
		{"256.1.1.1", 0, false},
		{"1.2.3.4.5", 0, false},
		{"1.2.3.", 0, false},
		{"08.1.1.1", 0, false},
		{"4294967296", 0, false},
		{"1.16777216", 0, false},
		{"0x", 0, false},
		{"a.b", 0, false},
	}
	for c in cases {
		v, ok := ip4_parse(c.s)
		testing.expectf(t, ok == c.ok && (!ok || v == c.v), "ip4_parse(%q) = %x, %v; want %x, %v", c.s, v, ok, c.v, c.ok)
	}
}

@(test)
host_rules_peer_classifier :: proc(t: ^testing.T) {
	inward := []string {
		"127.0.0.1", "0.0.0.0", "10.0.0.1", "172.16.0.1", "172.31.255.255", "192.168.1.1",
		"100.64.0.1", "100.127.255.255", "169.254.1.1", "::", "::1", "::ffff:127.0.0.1",
		"::ffff:10.1.2.3", "fe80::1", "fd00::1", "fc00::1", "64:ff9b::10.0.0.1", "not an address",
		// Site-local, both ends of fec0::/10 beside link-local's.
		"fe80::", "febf:ffff::1", "fec0::1", "feff:ffff::1",
		// 6to4 around an inward address: 127.0.0.1, 10.0.0.1, 192.168.1.1, 169.254.1.1.
		"2002:7f00:1::1", "2002:a00:1::", "2002:c0a8:101::1", "2002:a9fe:101::5",
		// Teredo, whatever it carries.
		"2001::1", "2001:0:4136:e378:8000:63bf:3fff:fdd2", "2001:0:ffff:ffff::",
		// The local-use NAT64 block, also around a public address, and the unassigned rest.
		"64:ff9b:1::10.0.0.1", "64:ff9b:1::8.8.8.8", "64:ff9b:1:ffff::1", "64:ff9b::1:8.8.8.8",
	}
	for a in inward {testing.expectf(t, peer_is_inward(a), "peer %q should be inward", a)}
	outward := []string {
		"8.8.8.8", "172.32.0.1", "100.128.0.1", "93.184.216.34", "2606:2800:220:1:248:1893:25c8:1946", "::ffff:8.8.8.8",
		"64:ff9b::8.8.8.8", "2002:808:808::1", // NAT64 and 6to4 around a public address
		"2001:1::1", "2001:4860:4860::8888", "2003::1", "2a00:1450:4001:81b::200e", // beside Teredo and 6to4
		// Not refused on purpose: proxies give public names an address in this block.
		"198.18.0.1",
	}
	for a in outward {testing.expectf(t, !peer_is_inward(a), "peer %q should be allowed", a)}
}

// GitHub's release hosts, exactly: the updater may reach these through a proxy on
// a private address. A look-alike must not count.
@(test)
host_release_source :: proc(t: ^testing.T) {
	for h in ([]string{"github.com", "objects.githubusercontent.com", "release-assets.githubusercontent.com"}) {
		testing.expectf(t, host_is_release_source(h), "%q is a release host", h)
	}
	for h in ([]string{"", "api.github.com", "evilgithub.com", "github.com.example.com", "xgithubusercontent.com", ".githubusercontent.com", "githubusercontent.com", "a.githubusercontent.com.example.com", "github.co", "GITHUB.COM"}) {
		testing.expectf(t, !host_is_release_source(h), "%q is not a release host", h)
	}
}

// The names Windows' conversion would send to another site, and near ones that
// have one ASCII form.
@(test)
host_name_differs_rule :: proc(t: ^testing.T) {
	for h in ([]string{"straße.de", "STRAẞE.de", "a.straße.de", "σίγμας.gr", "a\u200cb.example", "a\u200db.example"}) {
		testing.expectf(t, host_name_differs(h), "%q becomes another name", h)
	}
	for h in ([]string{"", "strasse.de", "example.com", "bücher.example", "пример.example", "σίγμα.gr", "例え.jp", "xn--strae-oqa.de"}) {
		testing.expectf(t, !host_name_differs(h), "%q has one form", h)
	}
}
