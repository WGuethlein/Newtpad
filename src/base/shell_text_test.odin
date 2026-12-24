#+build-project-name !product
package base

import "core:testing"

@(test)
shell_text_program_path :: proc(t: ^testing.T) {
	good := []string{`C:\Windows\explorer.exe`, `c:/tools/a.exe`, `\\server\share\newtpad.exe`, `\\?\C:\a\newtpad.exe`, `D:\a folder\newtpad.exe`}
	for s in good {testing.expectf(t, program_path_ok(s), "program %q should be accepted", s)}
	bad := []string{"", "explorer.exe", "explorer", `.\explorer.exe`, `tools\a.exe`, `C:explorer.exe`, `\explorer.exe`, `\`, "C:", "1:\\a.exe", "C:\\a\" b.exe", "C:\\a\x00.exe"}
	for s in bad {testing.expectf(t, !program_path_ok(s), "program %q should be refused", s)}
}

@(test)
shell_text_paths :: proc(t: ^testing.T) {
	Case :: struct {
		p:    string,
		sink: bool, // shell_path_ok
		link: bool, // link_path_ok
	}
	cases := []Case {
		{`C:\Users\John Doe\notes.txt`, true, true},
		{`C:\a,b;c=d&e(1)[2]{3}'4'%5%^6!~#$@+.txt`, true, true},
		{`\\files.intranet.test\team\plan.txt`, true, true},
		{`C:\Müller\Übersicht 日本.md`, true, true},
		{`C:\log.txt:stream`, true, true}, // a stream's name is not this rule's business
		// The extended prefix, in every spelling a link can carry.
		{`\\?\C:\a\b.txt`, true, true},
		{`\\?\UNC\srv\share\b.txt`, true, true},
		{`//?/C:/a/b.txt`, true, true},
		// The prefix is skipped once, and only at the start.
		{`\\?\C:\a\b?.txt`, true, false},
		{`\\?\\\?\C:\a.txt`, true, false},
		{`C:\\?\a.txt`, true, false},
		{`\\srv\?\a.txt`, true, false},
		{`C:\a?.txt`, true, false},
		{`C:\a*.txt`, true, false},
		{`C:\a<b.txt`, true, false},
		{`C:\a>b.txt`, true, false},
		{`C:\a|b.txt`, true, false},
		// Never, anywhere.
		{"", false, false},
		{`C:\a"b.txt`, false, false},
		{`\\one.test\share\x.txt","\\two.test\share\x.txt`, false, false},
		{`\\?\C:\a"b.txt`, false, false},
		{"C:\\a\x00b.txt", false, false},
		{"C:\\a\nb.txt", false, false},
		{"C:\\a\tb.txt", false, false},
		{"C:\\a\x1fb.txt", false, false},
		{"C:\\a\x7fb.txt", false, false},
	}
	for c in cases {
		testing.expectf(t, shell_path_ok(c.p) == c.sink, "shell_path_ok(%q) should be %v", c.p, c.sink)
		testing.expectf(t, link_path_ok(c.p) == c.link, "link_path_ok(%q) should be %v", c.p, c.link)
	}
}

// A stand-in for Windows: three names, everything else has no ASCII form.
@(private = "file")
fake_ascii :: proc(host: string, out: []u8) -> string {
	r := ""
	switch host {
	case "münchen.de":
		r = "xn--mnchen-3ya.de"
	case "例え.jp":
		r = "xn--r8jz45g.jp"
	case "evil．com":
		r = "evil.com/x" // a conversion that brings in a separator is not a host
	case "straße.de", "βόλος.gr":
		r = "wrong.example" // what Windows gives is another site than a browser's
	}
	return string(out[:copy(out, r)])
}

@(test)
shell_text_urls :: proc(t: ^testing.T) {
	Case :: struct {
		url, want: string,
	}
	// Ordinary addresses: byte for byte as written.
	same := []string {
		"https://example.com",
		"http://example.com/",
		"HTTPS://Example.COM/Path?Q=1#Frag",
		"https://example.com:8443/a/b.html?x=1&y=2;z=3#top",
		"https://user:pw@example.com/a",
		"https://[2001:db8::1]:8080/x",
		"https://example.com/caf%C3%A9?q=a%20b%22c",
		"https://example.com/100%",
		"https://example.com/a%zz%4",
		"https://en.wikipedia.org/wiki/Foo_(bar)",
		"https://example.com/~me/a,b;c='d'!$*+@:=|{x}[y]",
		"https://web.archive.org/web/2020/https://example.com/a",
		"https://example.com?q=1",
		"https://example.com#x",
		"mailto:a@example.com",
		"mailto:a@example.com?subject=Hello%20World&body=1%0A2",
		"mailto:a@example.com,b@example.com?cc=c@example.com",
		"https://github.com/WGuethlein/Newtpad/issues/new?title=Crash%3A%20ACCESS_VIOLATION&body=Newtpad%201.0%20crashed.%0A%0A(0xC0000005)",
	}
	for u in same {
		got, ok := url_shell_text(u, fake_ascii)
		testing.expectf(t, ok && got == u, "url %q should pass unchanged, got %q %v", u, got, ok)
	}
	cases := []Case {
		{`https://example.com/a" --marker "b`, "https://example.com/a%22%20--marker%20%22b"},
		{`mailto:a@example.com" /marker "b`, "mailto:a@example.com%22%20/marker%20%22b"},
		{"https://example.com/a b?c d#e f", "https://example.com/a%20b?c%20d#e%20f"},
		{"https://example.com/a<b>c^d`e", "https://example.com/a%3Cb%3Ec%5Ed%60e"},
		{"https://example.com/a\x01b\x7f/c", "https://example.com/a%01b%7F/c"},
		// An escape already there is kept; the byte beside it is not.
		{"https://example.com/a%20b c", "https://example.com/a%20b%20c"},
		{"https://example.com/caf\u00e9?q=\u00fc#\u65e5", "https://example.com/caf%C3%A9?q=%C3%BC#%E6%97%A5"},
		{"mailto:j\u00f6rg@example.com?subject=Gr\u00fc\u00dfe", "mailto:j%C3%B6rg@example.com?subject=Gr%C3%BC%C3%9Fe"},
		// A browser reads `\` in a web address's host and path as `/`.
		{`https://example.com\a\b?c\d`, "https://example.com/a/b?c%5Cd"},
		{`https://good.example\@other.example/`, "https://good.example/@other.example/"},
		{`mailto:a@example.com?body=c:\x`, "mailto:a@example.com?body=c:%5Cx"},
		// Space around the address is not part of it.
		{"https://example.com/a \t", "https://example.com/a"},
		{"https://example.com ", "https://example.com"},
		// A host in another script goes as its ASCII form.
		{"https://m\u00fcnchen.de", "https://xn--mnchen-3ya.de"},
		{"https://m\u00fcnchen.de:8443/stra\u00dfe?x=1", "https://xn--mnchen-3ya.de:8443/stra%C3%9Fe?x=1"},
		{"https://j\u00f6rg:p@m\u00fcnchen.de/a", "https://j%C3%B6rg:p@xn--mnchen-3ya.de/a"},
		{"http://\u4f8b\u3048.jp?q", "http://xn--r8jz45g.jp?q"},
		// Windows' conversion names another site than a browser's for these letters,
		// and has none for the last three: the host goes as it is written.
		{"https://stra\u00dfe.de", "https://stra\u00dfe.de"},
		{"https://stra\u00dfe.de/\u00fc?x=\u00df", "https://stra\u00dfe.de/%C3%BC?x=%C3%9F"},
		{"https://user:p@stra\u00dfe.de:8443/a b", "https://user:p@stra\u00dfe.de:8443/a%20b"},
		{"https://STRA\u1e9eE.de/", "https://STRA\u1e9eE.de/"},
		{"https://\u03b2\u03cc\u03bb\u03bf\u03c2.gr/", "https://\u03b2\u03cc\u03bb\u03bf\u03c2.gr/"},
		{"https://a\u200db.example/", "https://a\u200db.example/"},
		{"https://a\u200cb.example/", "https://a\u200cb.example/"},
		{"https://a_b.m\u00fcnchen.de/x", "https://a_b.m\u00fcnchen.de/x"},
		{"https://\U0001F4A9.la/", "https://\U0001F4A9.la/"},
		{"https://evil\uff0ecom/", "https://evil\uff0ecom/"}, // its conversion holds a `/`: not used
	}
	for c in cases {
		got, ok := url_shell_text(c.url, fake_ascii)
		testing.expectf(t, ok && got == c.want, "url %q should become %q, got %q %v", c.url, c.want, got, ok)
	}
	refused := []string {
		"",
		`https://exa"mple.com/`,
		"https://exa mple.com/",
		"https://example.com<x>/",
		"https://example.com^/",
		"https://example.com`/",
		"https://exam\x01ple.com/",
		"https://exa|mple.com/",
		"https://example.com:80 80/",
		// What an older program reads as a quote mark, a space or a `<`: it asks
		// Windows for the text in the PC's own code page.
		"https://stra\u00dfe\uff02.de/",
		"https://stra\u00dfe\u201d.de/",
		"https://stra\u00dfe\u02ba.de/",
		"https://stra\u00dfe\u00a0x.de/",
		"https://stra\u00dfe\u3000x.de/",
		"https://stra\u00dfe\uff1c.de/",
		"https://stra\u00dfe\u0085.de/",
		"https://stra\xffe.de/", // not text at all
	}
	for u in refused {
		got, ok := url_shell_text(u, fake_ascii)
		testing.expectf(t, !ok && got == "", "url %q should be refused, got %q %v", u, got, ok)
	}
	// Whatever goes in, nothing on this list comes out.
	for b in 0 ..< 256 {
		raw := [?]u8{'h', 't', 't', 'p', 's', ':', '/', '/', 'a', '.', 'b', '/', 'x', u8(b), 'y', '?', u8(b), 'z'}
		got, ok := url_shell_text(string(raw[:]), fake_ascii)
		clean := ok
		for i in 0 ..< len(got) {
			switch c := got[i]; c {
			case '"', '<', '>', '\\', '^', '`':
				clean = false
			case:
				if c <= 0x20 || c >= 0x7F {clean = false}
			}
		}
		testing.expectf(t, clean, "byte %d in a path and a query: %q %v", b, got, ok)
	}
}
