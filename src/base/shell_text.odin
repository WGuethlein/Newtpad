// Layer: base -- what text may be handed to Windows' shell. Pure.
//
// Three questions, each asked at the place that hands the text over:
//
//   program_path_ok -- the program: a full path, never a bare name.
//   shell_path_ok   -- a path that goes between quotes on Explorer's command line.
//   url_shell_text  -- a web or mail address, in the form the shell is given.
//
// and one asked where a document's text becomes a path:
//
//   link_path_ok    -- a link target that could be the name of a file at all.
package base

@(private = "file")
is_path_sep :: proc(b: u8) -> bool {return b == '\\' || b == '/'}

// Is `exe` a full path (`X:\...` or `\\...`)? A bare name is looked up in the
// current folder too, which is whatever folder Newtpad was started from.
@(optimization_mode = "favor_size")
program_path_ok :: proc(exe: string) -> bool {
	if !shell_path_ok(exe) || len(exe) < 4 {return false}
	if is_path_sep(exe[0]) && is_path_sep(exe[1]) {return true}
	c := exe[0] | 32
	return c >= 'a' && c <= 'z' && exe[1] == ':' && is_path_sep(exe[2])
}

// May `path` stand between quotes on a command line? A quote mark would end the
// quoted text and start a new argument; no Windows file name holds one, nor a
// control character. Asked by the procedure that builds the command line, so no
// caller can forget it.
@(optimization_mode = "favor_size")
shell_path_ok :: proc(path: string) -> bool {
	for i in 0 ..< len(path) {
		if c := path[i]; c < 0x20 || c == 0x7F || c == '"' {return false}
	}
	return len(path) > 0
}

// Could this resolved link target be a file's path? Stricter than shell_path_ok:
// the text comes from a document, and `< > | * ?` cannot be in a file name
// either. The `?` of the `\\?\` prefix is part of the prefix, not of a name, so
// the prefix is skipped first.
@(optimization_mode = "favor_size")
link_path_ok :: proc(path: string) -> bool {
	if !shell_path_ok(path) {return false}
	p := path
	if len(p) >= 4 && is_path_sep(p[0]) && is_path_sep(p[1]) && p[2] == '?' && is_path_sep(p[3]) {p = p[4:]}
	for i in 0 ..< len(p) {
		switch p[i] {
		case '<', '>', '|', '*', '?':
			return false
		}
	}
	return true
}

// A host name in its ASCII form, lower-cased, into `out`; "" when it has none.
// The platform's idn_to_ascii.
Host_To_Ascii :: #type proc(host: string, out: []u8) -> string

// Must this byte of a web address be written as `%XX`? A quote mark or a space
// can end the argument in the command line a browser or a mail program is
// started with; the rest is not allowed in an address (RFC 3986). `%` is not
// here: an escape that is already written stays as it is.
@(private = "file")
url_must_escape :: proc(c: u8) -> bool {
	switch c {
	case '"', '<', '>', '\\', '^', '`':
		return true
	}
	return c <= 0x20 || c >= 0x7F
}

// The letters Windows' conversion maps to another name than a browser does
// (`straße` becomes `strasse`), and the two joiners it drops. Converted, the
// address would open another site.
@(private = "file")
host_letter_differs :: proc(r: rune) -> bool {
	switch r {
	case '\u00df', '\u1e9e', '\u03c2', '\u200c', '\u200d':
		return true
	}
	return false
}

// May this character stand in a host that is handed over? Not a control
// character, a quote mark, a space or `< > \ ^ |` and the backtick, nor one that
// Windows gives an older program as one of those (its text in the PC's own code
// page: a full-width `＂` becomes `"`). U+FFFD is text that could not be read.
@(private = "file")
host_letter_ok :: proc(r: rune) -> bool {
	r := r
	if r >= 0xFF01 && r <= 0xFF5E {r -= 0xFEE0} // the full-width forms of ASCII
	if r < 0x80 {return !url_must_escape(u8(r)) && r != '|'}
	switch r {
	case 0x80 ..= 0xA0, 0x1680, 0x2000 ..= 0x200B, 0x2028 ..= 0x202F, 0x205F, 0x3000, 0xFEFF, 0xFFFD:
		return false // controls and spaces (0x200C and 0x200D join letters: they stay)
	case 0xAB, 0xBB, 0x02B9, 0x02BA, 0x02DD, 0x030E, 0x2018 ..= 0x201F, 0x2032 ..= 0x2037, 0x2039, 0x203A, 0x275B ..= 0x275E, 0x301D ..= 0x301F:
		return false // quote marks
	case 0x2329, 0x232A, 0x3008, 0x3009, 0x2215, 0x2216, 0x2223, 0x2758:
		return false // brackets, slashes and bars
	}
	return true
}

// `url` (http, https or mailto: the caller has checked) in the form the shell is
// given, or ok=false when it has no such form.
//
//   - Space and control characters around it are dropped, as a browser does.
//   - Outside the host, a byte url_must_escape names is written `%XX`. In the
//     path of a web address `\` is written `/`: that is how a browser reads it,
//     and `%5C` would be another page.
//   - A host in another script goes as its ASCII form (`to_ascii`), or as it is
//     written when Windows has none or would name another site: the browser
//     converts it itself. A host is never escaped: one that holds a character
//     host_letter_ok turns down is refused, and nothing else is.
//
// An ordinary address comes back as it is, with nothing allocated.
@(optimization_mode = "favor_size")
url_shell_text :: proc(url: string, to_ascii: Host_To_Ascii, allocator := context.temp_allocator) -> (out: string, ok: bool) {
	u := url
	for len(u) > 0 && u[0] <= 0x20 {u = u[1:]}
	for len(u) > 0 && u[len(u) - 1] <= 0x20 {u = u[:len(u) - 1]}
	if len(u) == 0 {return "", false}
	clean := true
	for i in 0 ..< len(u) {if url_must_escape(u[i]) || u[i] == '|' {clean = false}}
	if clean {return u, true}

	// The host's place: after `scheme://` and any `user@`, up to `/ ? # \`. A
	// mailto: address has none (RFC 6068 escapes the whole of it).
	auth, host, end := 0, 0, 0
	web := false
	for i in 0 ..< len(u) {
		if u[i] != ':' {continue}
		if i + 2 < len(u) && u[i + 1] == '/' && u[i + 2] == '/' {
			web = true
			auth = i + 3
		}
		break
	}
	if web {
		end = len(u)
		scan: for i in auth ..< len(u) {
			switch u[i] {
			case '/', '?', '#', '\\':
				end = i
				break scan
			}
		}
		host = auth
		for i in auth ..< end {if u[i] == '@' {host = i + 1}}
	}

	b := make([dynamic]u8, 0, len(u) * 3 + 256, allocator)
	escape :: proc(b: ^[dynamic]u8, s: string, slash: bool) {
		HEX := "0123456789ABCDEF"
		slash := slash
		for i in 0 ..< len(s) {
			c := s[i]
			if c == '?' || c == '#' {slash = false} // the path ends here
			switch {
			case c == '\\' && slash:
				append(b, '/')
			case url_must_escape(c):
				append(b, '%', HEX[c >> 4], HEX[c & 15])
			case:
				append(b, c)
			}
		}
	}
	if web {
		append(&b, ..transmute([]u8)u[:auth])
		escape(&b, u[auth:host], false)
		h, port := u[host:end], ""
		// The last `:` starts the port, unless it is inside an IPv6 address.
		for i := len(h) - 1; i >= 0 && h[i] != ']'; i -= 1 {
			if h[i] == ':' {
				h, port = h[:i], h[i:]
				break
			}
		}
		for r in u[host:end] {if !host_letter_ok(r) {return "", false}}
		ascii, same := true, true
		for r in h {
			if r >= 0x80 {ascii = false}
			if host_letter_differs(r) {same = false}
		}
		buf: [256]u8
		if !ascii && same {
			// Used only if it is a plain name: a conversion that brings in a `/` has
			// made another address.
			a := to_ascii(h, buf[:])
			plain := a != ""
			for i in 0 ..< len(a) {
				switch a[i] {
				case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '-', '.', '_':
				case:
					plain = false
				}
			}
			if plain {h = a}
		}
		append(&b, ..transmute([]u8)h)
		append(&b, ..transmute([]u8)port)
	}
	escape(&b, u[end:], web)
	return string(b[:]), true
}
