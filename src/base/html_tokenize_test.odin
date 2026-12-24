#+build-project-name !product
package base

import "core:fmt"
import "core:strings"
import "core:testing"

// Tokenize `src` into a compact trace: `T"text"`, `<name a=v>`, `</name>`.
// Adjacent Text tokens are merged (chunking is not part of the contract).
@(private = "file")
trace :: proc(src: string, attrs := true) -> string {
	b := transmute([]u8)src
	t := new(Html_Tokenizer)
	defer {html_tokenizer_destroy(t);free(t)}
	html_tokenizer_init(t, html_source_bytes(&b), max(int), nil)
	sb := strings.builder_make(context.temp_allocator)
	text := strings.builder_make(context.temp_allocator)
	flush :: proc(sb, text: ^strings.Builder) {
		if strings.builder_len(text^) > 0 {
			fmt.sbprintf(sb, "T\"%s\"", strings.to_string(text^))
			strings.builder_reset(text)
		}
	}
	for html_next(t) {
		tok := &t.tok
		switch tok.kind {
		case .Text:
			strings.write_string(&text, tok.text)
		case .Start:
			flush(&sb, &text)
			fmt.sbprintf(&sb, "<%s", tok.name)
			if attrs {
				for a in Html_Attr {
					if a in tok.has {fmt.sbprintf(&sb, " %v=\"%s\"", a, tok.attrs[a])}
					if a in tok.over {fmt.sbprintf(&sb, " %v=OVER", a)}
				}
			}
			if tok.self_closing {strings.write_string(&sb, "/")}
			strings.write_string(&sb, ">")
		case .End:
			flush(&sb, &text)
			fmt.sbprintf(&sb, "</%s>", tok.name)
		case .Eof:
		}
	}
	flush(&sb, &text)
	return strings.to_string(sb)
}

@(private = "file")
expect_trace :: proc(t: ^testing.T, src, want: string, attrs := true, loc := #caller_location) {
	got := trace(src, attrs)
	testing.expectf(t, got == want, "\n  src  %q\n  got  %s\n  want %s", src, got, want, loc = loc)
}

// Test 6 (tokenizer half): raw-text elements. Their content is not markup, and
// `</script` inside a JS string still ends the element, as the standard says.
@(test)
html_tok_raw_text :: proc(t: ^testing.T) {
	expect_trace(t, "a<script>if (x<y) {s = '<b>'}</script>b", `T"a"<script></script>T"b"`)
	expect_trace(t, "<script>var s = '</script>';</script>z", `<script></script>T"';"</script>T"z"`)
	expect_trace(t, "<script>x</scriptx></SCRIPT >y", `<script></script>T"y"`)
	expect_trace(t, "<style>p{}</style><textarea><b>t</b></textarea>", `<style></style><textarea></textarea>`)
	expect_trace(t, "<title>A &amp; <b>B</b></title>", `<title>T"A & <b>B</b>"</title>`)
	expect_trace(t, "<xmp>&amp; <i></xmp>", `<xmp>T"&amp; <i>"</xmp>`)
	expect_trace(t, "<plaintext>a</plaintext><b>", `<plaintext>T"a</plaintext><b>"`)
	expect_trace(t, "<script>never closed <p>x", `<script>`)
}

// Test 7 (tokenizer half): character references.
@(test)
html_tok_references :: proc(t: ^testing.T) {
	expect_trace(t, "&lt;&gt;&amp;&quot;&apos;&eacute;&Eacute;&hellip;&rarr;", "T\"<>&\"'éÉ…→\"")
	expect_trace(t, "&#65;&#x42;&#X43;&#0000068;&#69", `T"ABCDE"`)
	// 0, surrogates, > U+10FFFF, more than 8 digits -> U+FFFD.
	expect_trace(t, "&#0;&#xD800;&#x110000;&#123456789;", `T"����"`)
	// 0x80-0x9F through Windows-1252.
	expect_trace(t, "&#x80;&#150;&#x9F;&#x81;", `T"€–Ÿ�"`)
	// No digits: literal. Unknown name: literal.
	expect_trace(t, "&#;&#x;&bogus;&;& x", `T"&#;&#x;&bogus;&;& x"`)
	// Legacy no-`;` forms in text when the next byte is not alphanumeric.
	expect_trace(t, "&amp &copy2 &lt< &nbsp.", "T\"& &copy2 << \u00a0.\"")
	// In an attribute, not before `=` or an alphanumeric.
	expect_trace(t, `<a href="?a=1&amp;b=2&copy=3&lt x">`, `<a Href="?a=1&b=2&copy=3< x">`)
	// A long digit run is consumed without a giant peek window.
	long := strings.concatenate({"&#", strings.repeat("0", 500, context.temp_allocator), "65;x"}, context.temp_allocator)
	expect_trace(t, long, `T"Ax"`)
	// Every name in the table is sorted (the binary search needs it) and found.
	for i in 0 ..< HTML_ENTITY_COUNT {
		n := html_entity_name_at(i)
		if i > 0 {testing.expectf(t, html_entity_name_at(i - 1) < n, "entity table not sorted at %d (%s)", i, n)}
		testing.expectf(t, html_entity_lookup(n) > 0, "entity %s not found", n)
	}
	testing.expect_value(t, HTML_ENTITY_COUNT, 253)
	// html_ref names the legacy no-`;` forms by code point: each needs one name.
	for cp in ([]int{38, 60, 62, 34, 160, 169, 174}) {
		n := 0
		for i in 0 ..< HTML_ENTITY_COUNT {if html_entity_lookup(html_entity_name_at(i)) == cp {n += 1}}
		testing.expectf(t, n == 1, "code point %d has %d names", cp, n)
	}
}

// Test 16 (tokenizer half): a 10 MB attribute and a 10 MB word are scanned, and
// stored capped. The memory assert is on the tokenizer's own buffers.
@(test)
html_tok_huge_inputs :: proc(t: ^testing.T) {
	big := strings.repeat("x", 10 * 1024 * 1024)
	defer delete(big)
	src := strings.concatenate({`<a title="`, big, `" href="h" id="`, big, `">w</a>`})
	defer delete(src)
	b := transmute([]u8)src
	tz := new(Html_Tokenizer)
	defer {html_tokenizer_destroy(tz);free(tz)}
	html_tokenizer_init(tz, html_source_bytes(&b), max(int), nil)
	testing.expect(t, html_next(tz) && tz.tok.kind == .Start)
	testing.expect_value(t, len(tz.tok.attrs[.Title]), HTML_ALT_CAP)
	testing.expect_value(t, tz.tok.attrs[.Href], "h")
	testing.expect(t, .Id in tz.tok.over && .Id not_in tz.tok.has, "a 10 MB id is ignored")
	for a in Html_Attr {
		testing.expectf(t, cap(tz.abuf[a]) <= 4 * HTML_HREF_CAP, "attr %v buffer grew to %d", a, cap(tz.abuf[a]))
	}
	// A 10 MB word comes out in chunks, every one capped.
	b2 := transmute([]u8)big
	tz2 := new(Html_Tokenizer)
	defer {html_tokenizer_destroy(tz2);free(tz2)}
	html_tokenizer_init(tz2, html_source_bytes(&b2), max(int), nil)
	total := 0
	for html_next(tz2) {
		testing.expect(t, len(tz2.tok.text) <= HTML_TEXT_CHUNK + 4)
		total += len(tz2.tok.text)
	}
	testing.expect_value(t, total, len(big))
	testing.expect(t, cap(tz2.text) <= 2 * HTML_TEXT_CHUNK + 16, "text buffer stays chunk-sized")
	// A data: src may be 8 MB; any other src is capped at 8 KB.
	d := strings.concatenate({`<img src="data:image/png;base64,`, strings.repeat("A", 100_000, context.temp_allocator), `"><img src="`, strings.repeat("B", 100_000, context.temp_allocator), `">`})
	defer delete(d)
	db := transmute([]u8)d
	tz3 := new(Html_Tokenizer)
	defer {html_tokenizer_destroy(tz3);free(tz3)}
	html_tokenizer_init(tz3, html_source_bytes(&db), max(int), nil)
	testing.expect(t, html_next(tz3))
	testing.expect_value(t, len(tz3.tok.attrs[.Src]), 100_000 + len("data:image/png;base64,"))
	testing.expect(t, html_next(tz3))
	testing.expect(t, .Src in tz3.tok.over && .Src not_in tz3.tok.has, "an 100 KB https src is over the cap")
}

// Test 18: the malformed shapes. Never a failure; the standard's answers.
@(test)
html_tok_malformed :: proc(t: ^testing.T) {
	expect_trace(t, "a<!-- never closed <b>x", `T"a"`)
	expect_trace(t, "a<!---->b<!-->c<!--->d<!-- x -- y -->e", `T"abcde"`, false)
	expect_trace(t, `<a href="unterminated>x</a>`, ``)
	expect_trace(t, "x<b", `T"x"`)
	expect_trace(t, "x<b class='", `T"x"`)
	expect_trace(t, "a < b <3 <> <=", `T"a < b <3 <> <="`)
	expect_trace(t, "a</>b", `T"ab"`, false)
	expect_trace(t, "a</ x>b</3>c", `T"abc"`, false)
	expect_trace(t, "<!DOCTYPE html><?xml x?><![CDATA[y]]>z", `T"z"`)
	expect_trace(t, "<P CLASS=x ID='i' hidden>a</P>", `<p Id="i" Class="x">T"a"</p>`)
	expect_trace(t, "<br/><img src=a.png alt=b/>", `<br/><img Src="a.png" Alt="b/">`)
	expect_trace(t, "<a href=1 href=2>", `<a Href="1">`)
	expect_trace(t, "a\r\nb\rc\x00d\xffe", "T\"a\nb\nc\ufffdd\ufffde\"")
	expect_trace(t, "</p\n  junk='>'>x", `</p>T"x"`)
	expect_trace(t, "<input type=checkbox checked>", `<input Type="checkbox" Checked="">`)
}
