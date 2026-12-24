#+build-project-name !product
package base

import "core:math/rand"
import "core:strings"
import "core:testing"

// What each row's expected value comes from.
@(private = "file")
Ml_From :: enum {
	Spec, // CommonMark 0.31 (its section on links): the rule or the example
	Today, // not a link in CommonMark, or a Windows path: read as before this table
	Ours, // an extension both leave open: a path with spaces that also has a title
}

@(private = "file")
Ml_Row :: struct {
	s:     string, // read from its first `[`
	label: string,
	addr:  string,
	rest:  string, // what is left after the link
	from:  Ml_From,
}

@(private = "file")
ML_ROWS := []Ml_Row {
	// --- the plain forms -------------------------------------------------------
	{`[link](/uri)`, `link`, `/uri`, ``, .Spec},
	{`[link](/uri) and more`, `link`, `/uri`, ` and more`, .Spec},
	{`[](./target.md)`, ``, `./target.md`, ``, .Spec},
	{`[link]()`, `link`, ``, ``, .Spec},
	{`[link](<>)`, `link`, ``, ``, .Spec},
	{`[a](https://example.com/a_b*c?q=1&r=2#frag)`, `a`, `https://example.com/a_b*c?q=1&r=2#frag`, ``, .Spec},
	{`[link](#fragment)`, `link`, `#fragment`, ``, .Spec},
	{`[link](foo%20b)`, `link`, `foo%20b`, ``, .Spec}, // an escape of an address is not ours to read
	{"[link](   /uri\n  \"title\"  )", `link`, `/uri`, ``, .Spec},
	// --- the title: double quotes, single quotes, parentheses --------------------
	{`[link](/uri "title")`, `link`, `/uri`, ``, .Spec},
	{`[link](/uri 'title')`, `link`, `/uri`, ``, .Spec},
	{`[link](/uri (title))`, `link`, `/uri`, ``, .Spec},
	{`[link](/uri "title") after`, `link`, `/uri`, ` after`, .Spec},
	{`[a](./notes.md "Title")`, `a`, `./notes.md`, ``, .Spec},
	{`[a](https://example.com/x "Title")`, `a`, `https://example.com/x`, ``, .Spec},
	{`[a](https://example.com "Title")`, `a`, `https://example.com`, ``, .Spec},
	{`[link](/url "title \"q\" end")`, `link`, `/url`, ``, .Spec},
	{`[link](/url 'title "and" title')`, `link`, `/url`, ``, .Spec},
	{`[link](/url "a (b) c :)")`, `link`, `/url`, ``, .Spec},
	{`[link](/url (a \(b\) c))`, `link`, `/url`, ``, .Spec},
	{`[link]("title")`, `link`, `"title"`, ``, .Spec}, // a title alone is an address
	{`[link](/url"title")`, `link`, `/url"title"`, ``, .Spec}, // no space, no title
	{"[link](/url\u00a0\"title\")", `link`, "/url\u00a0\"title\"", ``, .Spec}, // only ASCII space counts
	{`[link](/url "title "and" title")`, `link`, `/url "title "and" title"`, ``, .Today},
	{`[link](/url "title" x)`, `link`, `/url "title" x`, ``, .Today},
	// --- angle brackets ----------------------------------------------------------
	{`[link](</my uri>)`, `link`, `/my uri`, ``, .Spec},
	{`[a](<a b.md>)`, `a`, `a b.md`, ``, .Spec},
	{`[a](<b)c>)`, `a`, `b)c`, ``, .Spec},
	{`[link](<foo(and(bar)>)`, `link`, `foo(and(bar)`, ``, .Spec},
	{`[a](<a b.md> "Title")`, `a`, `a b.md`, ``, .Spec},
	{`[a](<a\<b\>c>)`, `a`, `a<b>c`, ``, .Spec},
	{`[a](<b)c`, ``, ``, ``, .Today}, // no `)` after it: see the row below
	{`[a](<b>c)`, `a`, `<b>c`, ``, .Today},
	{`[link](/my uri)`, `link`, `/my uri`, ``, .Today},
	// --- parentheses in the address ------------------------------------------------
	{`[link](foo(and(bar)))`, `link`, `foo(and(bar))`, ``, .Spec},
	{`[a](https://en.wikipedia.org/wiki/Foo_(bar))`, `a`, `https://en.wikipedia.org/wiki/Foo_(bar)`, ``, .Spec},
	{`([a](https://en.wikipedia.org/wiki/Foo_(bar)))`, `a`, `https://en.wikipedia.org/wiki/Foo_(bar)`, `)`, .Spec},
	{`[a](./notes_(1).md "Title (1)")`, `a`, `./notes_(1).md`, ``, .Spec},
	{`[a](x_(1)) and (more)`, `a`, `x_(1)`, ` and (more)`, .Spec},
	{`[a](https://example.com/a_(b)`, `a`, `https://example.com/a_(b`, ``, .Today}, // not balanced
	// --- a backslash that escapes ----------------------------------------------------
	{`[link](\(foo\))`, `link`, `(foo)`, ``, .Spec},
	{`[link](foo\(and\(bar\))`, `link`, `foo(and(bar)`, ``, .Spec},
	{`[link](foo\)\:)`, `link`, `foo):`, ``, .Spec},
	{`[a](notes\[1\].md)`, `a`, `notes[1].md`, ``, .Spec},
	{`[a](https://example.com/a\_b\*c)`, `a`, `https://example.com/a_b*c`, ``, .Spec},
	{`[a](https://example.com/a\(b)`, `a`, `https://example.com/a(b`, ``, .Spec},
	{`[link](foo\bar)`, `link`, `foo\bar`, ``, .Spec}, // `b` is no punctuation: a plain backslash
	// --- a backslash that is a folder separator (Windows) ------------------------------
	{`[a](C:\dir\x.txt)`, `a`, `C:\dir\x.txt`, ``, .Today},
	{`[a](C:\dir\_x.txt)`, `a`, `C:\dir\_x.txt`, ``, .Today},
	{`[a](C:\dir\)`, `a`, `C:\dir\`, ``, .Today},
	{`(see [a](C:\dir\))`, `a`, `C:\dir\`, `)`, .Today},
	{`(see [a](C:\_old\))`, `a`, `C:\_old\`, `)`, .Today}, // each backslash before punctuation
	{`(see [a](\\?\-x\))`, `a`, `\\?\-x\`, `)`, .Today},
	{`[a](C:\dir\[x]\y.txt)`, `a`, `C:\dir\[x]\y.txt`, ``, .Today},
	{`[a](C:\dir\(old)\y.txt)`, `a`, `C:\dir\(old)\y.txt`, ``, .Ours},
	{`[a](\\server\share\_x.txt)`, `a`, `\\server\share\_x.txt`, ``, .Today},
	{`[a](\\?\C:\dir\-x.txt)`, `a`, `\\?\C:\dir\-x.txt`, ``, .Today},
	{`[a](sub\_private.md)`, `a`, `sub\_private.md`, ``, .Today},
	{`[a](app\[slug].md)`, `a`, `app\[slug].md`, ``, .Today},
	{`[a](.\-x.md)`, `a`, `.\-x.md`, ``, .Today},
	{`[a](.\(old).md)`, `a`, `.\(old).md`, ``, .Ours},
	{`[a](docs\sub\[x].md)`, `a`, `docs\sub\[x].md`, ``, .Today},
	{`[a](sub\(x.md)`, `a`, `sub\(x.md`, ``, .Today}, // CommonMark reads `sub(the project notes`; it is a folder today
	{`[a](sub\\x.md)`, `a`, `sub\\x.md`, ``, .Today},
	// --- a Windows path with spaces, no link in CommonMark, one here ---------------------
	{`[a](C:\my docs\x.txt)`, `a`, `C:\my docs\x.txt`, ``, .Today},
	{`[a](C:\my docs\x.txt "Title")`, `a`, `C:\my docs\x.txt`, ``, .Ours},
	{`[a](C:\my docs\x.txt 'Title :)') after`, `a`, `C:\my docs\x.txt`, ` after`, .Ours},
	{`[a](<C:\my docs\x.txt> "Title")`, `a`, `C:\my docs\x.txt`, ``, .Spec},
	{`[a](<C:\my docs\>)`, `a`, `C:\my docs\`, ``, .Ours},
	{`[a](C:\Program Files (x86)\x.txt)`, `a`, `C:\Program Files (x86)\x.txt`, ``, .Ours},
	{`[a](C:\Program Files (x86))`, `a`, `C:\Program Files (x86)`, ``, .Ours},
	{`[a](C:\a(b.txt)`, `a`, `C:\a(b.txt`, ``, .Today},
	{`[a](C:\a(b.txt) and (more)`, `a`, `C:\a(b.txt`, ` and (more)`, .Today},
	{`[a](my notes.md)`, `a`, `my notes.md`, ``, .Today},
	{`[a](my notes.md "Title")`, `a`, `my notes.md`, ``, .Ours},
	{`[a](see (a) and b (c))`, `a`, `see (a`, ` and b (c))`, .Today}, // prose: no more is hidden than before
	// --- the label ----------------------------------------------------------------------
	{`[link [foo [bar]]](/uri)`, `link [foo [bar]]`, `/uri`, ``, .Spec},
	{`[link \[bar](/uri)`, `link [bar`, `/uri`, ``, .Spec},
	{`[a \] b](x.md)`, `a ] b`, `x.md`, ``, .Spec},
	{`[snake\_case](x.md)`, `snake_case`, `x.md`, ``, .Spec},
	{"[a `]` b](x.md)", "a `]` b", `x.md`, ``, .Spec},
	{`[![moon](moon.jpg)](/uri)`, `moon`, `/uri`, ``, .Spec},
	{`[![Build [x]](b.svg "t")  ok](https://example.com/ci)`, `Build [x]  ok`, `https://example.com/ci`, ``, .Spec},
	{`[![](b.svg)](/uri)`, `![](b.svg)`, `/uri`, ``, .Ours}, // nothing to draw: the source is shown
	{`[link [bar](/uri)`, `link [bar`, `/uri`, ``, .Today}, // CommonMark links `bar` alone, to the same place
	{`[foo [bar](/a)](/b)`, `foo [bar`, `/a`, `](/b)`, .Today}, // the same
	{`[C:\temp\](C:\temp\)`, `C:\temp\`, `C:\temp\`, ``, .Today},
	{`[C:\a\_b.txt](x.md)`, `C:\a\_b.txt`, `x.md`, ``, .Today}, // a path as the label keeps its separators
}

// No link: what CommonMark and the reading before this table agree on.
@(private = "file")
ML_NONE := []string {
	`[link] (/uri)`, `[link]`, `[link](`, `[link](/uri`, `[link`, `[`, `[link] bar](/uri)`, `[link]: /uri`, `[a]](b)`, `[x] [ ]`,
}

@(private = "file")
ml_read :: proc(s: string) -> (label, addr, rest: string, ok: bool) {
	at := strings.index_byte(s, '[')
	l, lok := md_link_read(s, at)
	if !lok {return}
	return md_link_label(s, l), md_link_address(s, l), s[l.next:], true
}

@(test)
md_link_table :: proc(t: ^testing.T) {
	testing.expect(t, len(ML_ROWS) >= 40)
	for r in ML_ROWS {
		label, addr, rest, ok := ml_read(r.s)
		want := r.s != `[a](<b)c` // the one row here that is no link: `)` is inside the brackets
		if !want {
			testing.expectf(t, ok && addr == `<b`, "%v %q: as before, up to the first `)`: %q %v", r.from, r.s, addr, ok)
			continue
		}
		testing.expectf(t, ok && label == r.label && addr == r.addr && rest == r.rest, "%v %q: label %q, address %q, rest %q (%v); want %q, %q, %q", r.from, r.s, label, addr, rest, ok, r.label, r.addr, r.rest)
	}
	for s in ML_NONE {
		_, addr, _, ok := ml_read(s)
		testing.expectf(t, !ok, "%q is no link (address %q)", s, addr)
	}
}

// The reading before this one, kept as the measure: the first `]`, then the first `)`.
@(private = "file")
ml_before :: proc(s: string, at: int) -> (label, addr: string, next: int, ok: bool) {
	rb := strings.index_byte(s[at:], ']')
	if rb <= 0 || at + rb + 1 >= len(s) || s[at + rb + 1] != '(' {return}
	a := at + rb + 2
	k := strings.index_byte(s[a:], ')')
	if k < 0 {return}
	return s[at + 1:at + rb], s[a:a + k], a + k + 1, true
}

// Over random text of the characters that matter:
//   - what was a link still is one;
//   - with none of the new syntax in it, it is the same link;
//   - every offset is in order and in range.
@(test)
md_link_keeps_what_worked :: proc(t: ^testing.T) {
	PARTS := []string{"[", "]", "(", ")", "a", "b.md", "/", "\\", " ", "\"", "'", "<", ">", "!", "`", "_", ".", ":", "C:\\", "\\\\", "https://x.y/", "](", "\n", "é"}
	state := rand.create(0x4E57)
	context.random_generator = rand.default_random_generator(&state)
	links, plain := 0, 0
	for _ in 0 ..< 1_000_000 {
		sb := strings.builder_make(context.temp_allocator)
		strings.write_byte(&sb, '[')
		for _ in 0 ..< 1 + rand.int_max(14) {strings.write_string(&sb, PARTS[rand.int_max(len(PARTS))])}
		s := strings.to_string(sb)
		l, ok := md_link_read(s, 0)
		ends := md_link_ends(s)
		le, oke := md_link_read(s, 0, &ends)
		testing.expectf(t, le == l && oke == ok, "%q: the ends of the text change the answer: %v %v, %v %v", s, le, oke, l, ok)
		label0, addr0, next0, ok0 := ml_before(s, 0)
		if ok0 {links += 1}
		if ok0 && !ok {testing.expectf(t, false, "%q was a link and is none now", s)}
		if ok {
			sane := 1 <= l.label[0] && l.label[0] <= l.label[1] && l.label[1] < l.addr[0] && l.addr[0] <= l.addr[1] && l.addr[1] < l.next && l.next <= len(s)
			testing.expectf(t, sane, "%q: offsets out of order: %v", s, l)
			if !sane {continue}
			_ = md_link_label(s, l)
			_ = md_link_address(s, l)
		}
		if ok0 && strings.index_any(label0, "[\\`!") < 0 && strings.index_any(addr0, " \n\"'<>(\\") < 0 {
			plain += 1
			same := ok && md_link_label(s, l) == label0 && md_link_address(s, l) == addr0 && l.next == next0
			testing.expectf(t, same, "%q: a plain link changed: %q %q, was %q %q", s, md_link_label(s, l) if ok else "", md_link_address(s, l) if ok else "", label0, addr0)
		}
		free_all(context.temp_allocator)
	}
	testing.expectf(t, links > 10_000 && plain > 4_000, "the random text has links in it (%d, %d plain)", links, plain)
}

when ODIN_TEST {
	// Text made to be slow: no reading may look at the whole of it from every bracket.
	@(test)
	md_link_is_bounded :: proc(t: ^testing.T) {
		N :: 256 * 1024
		for part in ([]string{"[", "[a", "[a](", "[a](b ", "[a](<", "[a](b \"", "[a](b (", "[`", "[a]`", "![", "[\\", "[a](((((", "[a](C:\\ "}) {
			sb := strings.builder_make(context.temp_allocator)
			for strings.builder_len(sb) < N {strings.write_string(&sb, part)}
			s := strings.to_string(sb)
			steps := 0
			for i := 0; i < len(s); i += 1 {
				if s[i] == '\\' {i += 1} // an escaped bracket starts nothing (md_inline)
				if i >= len(s) || s[i] != '[' {continue}
				_, _ = md_link_read(s, i)
				steps += md_link_steps_for_test
				md_link_steps_for_test = 0
			}
			testing.expectf(t, steps <= 400 * N, "%q repeated to %d bytes: %d steps, %d for each byte", part, N, steps, steps / N)
			free_all(context.temp_allocator)
		}
	}
}
