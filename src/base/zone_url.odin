// Layer: base -- the ONE string the zone worker gives MapUrlToZone (HANDOFF §6ey,
// design §2). Pure, so `odin test src\base` pins its shape.
//
// ONLY `\\<host>\newtpad\zone`: a host and two components. Measured on this
// machine, `file://host/` and `file://host/x` made urlmon try to resolve the name
// (2.3-18.4 s, ws2_32 / dnsapi / winhttp / davclnt loaded); this shape answered in
// tens of microseconds and loaded no network DLL. A change here is a network
// change: the test in zone_url_test.odin must fail first.
package base

import "core:strings"

// `host` is a server in its normal form (plat.server_normalize): lower-case
// ASCII letters, digits, `.`, `-`, `_`. Anything else gives "" (no lookup).
zone_lookup_url :: proc(host: string, allocator := context.temp_allocator) -> string {
	if len(host) == 0 || len(host) > 253 {return ""}
	for i in 0 ..< len(host) {
		c := host[i]
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '.' || c == '-' || c == '_') {return ""}
	}
	if host[0] == '.' || host[len(host) - 1] == '.' {return ""}
	return strings.concatenate({"\\\\", host, "\\newtpad\\zone"}, allocator)
}
