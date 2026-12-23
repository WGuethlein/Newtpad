// Layer: base -- which hosts and peer addresses the HTML reader refuses to fetch
// an image from (HTML reader spec, review #11). Pure.
//
// Two questions, one parser:
//
//   host_is_literal_or_local(host) -- BEFORE any connection, from the URL's host:
//     `localhost` in any spelling, a name with no dot (an intranet name), and any
//     host that parses as an IP address at all. IPv4 is parsed the way inet_aton
//     parses it -- 1 to 4 parts, each decimal, octal (leading 0) or hex (0x) --
//     because that is how the resolver will read it: `127.1`, `0x7f.1`,
//     `0177.0.0.1` and `2130706433` are all 127.0.0.1.
//
//   peer_is_inward(addr) -- AFTER connecting, from the address WinHTTP reports:
//     loopback, unspecified, private, link-local, site-local, CGNAT, ULA, a tunnel
//     whose far end cannot be read, or an address that carries an inward IPv4 one.
//     This is what catches a public name that resolves inward.
package base

// Parse an IPv4 address as inet_aton does. The last part fills the remaining
// bytes: `a` is 32 bits, `a.b` is 8.24, `a.b.c` is 8.8.16.
@(optimization_mode = "favor_size")
ip4_parse :: proc(s: string) -> (addr: u32, ok: bool) {
	if len(s) == 0 {return}
	parts: [4]u64
	n := 0
	i := 0
	for {
		if n == 4 || i >= len(s) {return}
		base := u64(10)
		if s[i] == '0' && i + 1 < len(s) && (s[i + 1] | 32) == 'x' {
			base = 16
			i += 2
		} else if s[i] == '0' && i + 1 < len(s) && s[i + 1] != '.' {
			base = 8
			i += 1
		}
		v := u64(0)
		digits := 0
		for i < len(s) && s[i] != '.' {
			c := s[i] | 32 if s[i] >= 'A' else s[i]
			d := u64(99)
			switch {
			case c >= '0' && c <= '9':
				d = u64(c - '0')
			case c >= 'a' && c <= 'f':
				d = u64(c - 'a' + 10)
			}
			if d >= base {return}
			v = v * base + d
			if v > 0xFFFF_FFFF {return}
			digits += 1
			i += 1
		}
		if digits == 0 && base != 8 {return} // `0x` alone, or an empty part
		parts[n] = v
		n += 1
		if i >= len(s) {break}
		i += 1 // the dot
		if i >= len(s) {return} // a trailing dot is not an address
	}
	for k in 0 ..< n - 1 {if parts[k] > 0xFF {return}}
	last_bits := uint(32 - 8 * (n - 1))
	if last_bits < 32 && parts[n - 1] >= u64(1) << last_bits {return}
	a := u64(0)
	for k in 0 ..< n - 1 {a |= parts[k] << uint(24 - 8 * k)}
	a |= parts[n - 1]
	return u32(a), true
}

// Parse an IPv6 address (with an optional embedded dotted IPv4 tail). Brackets
// and a zone (`%eth0`) are stripped. Strict about the rest.
@(optimization_mode = "favor_size")
ip6_parse :: proc(s: string) -> (addr: [16]u8, ok: bool) {
	s := s
	if len(s) >= 2 && s[0] == '[' && s[len(s) - 1] == ']' {s = s[1:len(s) - 1]}
	for i in 0 ..< len(s) {if s[i] == '%' {s = s[:i];break}}
	if len(s) < 2 {return}
	words: [8]u16
	n := 0
	gap := -1
	i := 0
	if s[0] == ':' {
		if s[1] != ':' {return}
		gap = 0
		i = 2
	}
	for i < len(s) {
		if n == 8 {return}
		// An embedded IPv4 tail.
		rest := s[i:]
		dot := false
		for c in transmute([]u8)rest {
			if c == ':' {break}
			if c == '.' {dot = true}
		}
		if dot {
			v4, ok4 := ip4_parse(rest)
			if !ok4 || n > 6 {return}
			words[n] = u16(v4 >> 16)
			words[n + 1] = u16(v4)
			n += 2
			i = len(s)
			break
		}
		v, d := 0, 0
		for i < len(s) && s[i] != ':' {
			c := s[i] | 32
			switch {
			case s[i] >= '0' && s[i] <= '9':
				v = v * 16 + int(s[i] - '0')
			case c >= 'a' && c <= 'f':
				v = v * 16 + int(c - 'a' + 10)
			case:
				return
			}
			d += 1
			if d > 4 {return}
			i += 1
		}
		if d == 0 {return}
		words[n] = u16(v)
		n += 1
		if i < len(s) {
			i += 1
			if i < len(s) && s[i] == ':' {
				if gap >= 0 {return}
				gap = n
				i += 1
			} else if i >= len(s) {return}
		}
	}
	if gap < 0 && n != 8 {return}
	if gap >= 0 && n == 8 {return}
	out: [8]u16
	if gap >= 0 {
		for k in 0 ..< gap {out[k] = words[k]}
		tail := n - gap
		for k in 0 ..< tail {out[8 - tail + k] = words[gap + k]}
	} else {
		out = words
	}
	for k in 0 ..< 8 {
		addr[2 * k] = u8(out[k] >> 8)
		addr[2 * k + 1] = u8(out[k])
	}
	return addr, true
}

@(private = "file")
@(optimization_mode = "favor_size")
ip4_inward :: proc(a: u32) -> bool {
	b0, b1 := a >> 24, (a >> 16) & 0xFF
	switch {
	case b0 == 0, b0 == 127, b0 == 10:
		return true // unspecified/this-network, loopback, private
	case b0 == 172 && b1 >= 16 && b1 <= 31, b0 == 192 && b1 == 168:
		return true // private
	case b0 == 169 && b1 == 254:
		return true // link-local
	case b0 == 100 && b1 >= 64 && b1 <= 127:
		return true // CGNAT
	case b0 >= 224:
		return true // multicast, reserved, broadcast: never an image server
	}
	return false
}

// Is the connected peer address loopback, unspecified, private, link-local,
// site-local, CGNAT or ULA, or does it carry an IPv4 address that is (mapped,
// NAT64, 6to4)? An address that does not parse is inward too: refuse what cannot
// be classified.
@(optimization_mode = "favor_size")
peer_is_inward :: proc(addr: string) -> bool {
	if v4, ok := ip4_parse(addr); ok {return ip4_inward(v4)}
	a, ok := ip6_parse(addr)
	if !ok {return true}
	zero10 := true
	for k in 0 ..< 10 {if a[k] != 0 {zero10 = false}}
	if zero10 {
		v4 := u32(a[12]) << 24 | u32(a[13]) << 16 | u32(a[14]) << 8 | u32(a[15])
		if a[10] == 0xFF && a[11] == 0xFF {return ip4_inward(v4)} // ::ffff:a.b.c.d
		if a[10] == 0 && a[11] == 0 {return true} // ::, ::1 and the deprecated ::a.b.c.d
	}
	switch {
	case a[0] & 0xFE == 0xFC:
		return true // ULA fc00::/7
	case a[0] == 0xFE && a[1] & 0x80 == 0x80:
		return true // link-local fe80::/10, and site-local fec0::/10 before ULA replaced it
	case a[0] == 0xFF:
		return true // multicast
	case a[0] == 0x00 && a[1] == 0x64 && a[2] == 0xFF && a[3] == 0x9B:
		// NAT64 64:ff9b::/96 wraps an IPv4 address: classify that. The rest of the
		// block, 64:ff9b:1::/48 above all, is for a network's own translation.
		for k in 4 ..< 12 {if a[k] != 0 {return true}}
		return ip4_inward(u32(a[12]) << 24 | u32(a[13]) << 16 | u32(a[14]) << 8 | u32(a[15]))
	case a[0] == 0x20 && a[1] == 0x02:
		// 6to4 2002::/16 carries the far end's IPv4 address in the next four bytes.
		return ip4_inward(u32(a[2]) << 24 | u32(a[3]) << 16 | u32(a[4]) << 8 | u32(a[5]))
	case a[0] == 0x20 && a[1] == 0x01 && a[2] == 0 && a[3] == 0:
		return true // Teredo 2001::/32: a PC behind a NAT, never an image server
	}
	return false
}

// Does this host name another site once Windows has made it ASCII? Its conversion
// still turns the German sharp s into `ss` and the Greek final sigma into the
// other one, and drops the two joiners, while a browser keeps all of them: for
// `straße.example` Windows asks `strasse.example`, which somebody else may own.
// So such a name is never converted here: a picture is not fetched from it, and a
// link hands it to the browser as it is written. Every other script has one ASCII
// form. `host` as written, UTF-8.
@(optimization_mode = "favor_size")
host_name_differs :: proc(host: string) -> bool {
	for r in host {
		switch r {
		case '\u00df', '\u1e9e', '\u03c2', '\u200c', '\u200d':
			return true
		}
	}
	return false
}

// GitHub's hosts for a release: the download address, and the host it redirects
// to for the file itself. `host` is lowercase (http_url_split made it so).
@(optimization_mode = "favor_size")
host_is_release_source :: proc(host: string) -> bool {
	SUFFIX :: ".githubusercontent.com"
	if host == "github.com" {return true}
	return len(host) > len(SUFFIX) && host[len(host) - len(SUFFIX):] == SUFFIX
}

// Refuse a URL host before any connection: `localhost` in every spelling, a
// name with no dot, and anything that parses as an IP address.
@(optimization_mode = "favor_size")
host_is_literal_or_local :: proc(host: string) -> bool {
	h := host
	if len(h) == 0 {return true}
	if h[0] == '[' || ip6_like(h) {return true}
	if h[len(h) - 1] == '.' {h = h[:len(h) - 1]}
	if len(h) == 0 {return true}
	if _, ok := ip4_parse(h); ok {return true}
	lower: [256]u8
	if len(h) > len(lower) {return true}
	dots := 0
	for i in 0 ..< len(h) {
		c := h[i]
		if c >= 'A' && c <= 'Z' {c += 32}
		lower[i] = c
		if c == '.' {dots += 1}
	}
	l := string(lower[:len(h)])
	if dots == 0 {return true}
	if l == "localhost" || (len(l) > 10 && l[len(l) - 10:] == ".localhost") {return true}
	return false
}

@(private = "file")
@(optimization_mode = "favor_size")
ip6_like :: proc(h: string) -> bool {
	for c in transmute([]u8)h {if c == ':' {return true}}
	return false
}
