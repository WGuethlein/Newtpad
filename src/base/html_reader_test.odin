#+build-project-name !product
package base

import "core:fmt"
import "core:strings"
import "core:testing"
import "core:time"

// Numbered cases follow the HTML reader spec. Each names the sabotage it
// was run against in its comment.

@(private = "file")
conv :: proc(src: string, lim := Html_Limits{}, out: ^Html_Out = nil) -> string {
	b := transmute([]u8)src
	o: Html_Out
	ok := html_to_md(html_source_bytes(&b), lim, nil, &o)
	assert(ok)
	md := strings.clone(string(o.md[:]), context.temp_allocator)
	if out != nil {out^ = o} else {html_out_destroy(&o)}
	return md
}

@(private = "file")
expect_md :: proc(t: ^testing.T, src, want: string, loc := #caller_location) {
	got := conv(src)
	testing.expectf(t, got == want, "\n  src  %q\n  got  %q\n  want %q", src, got, want, loc = loc)
}

// Every line of the shadow is within HTML_MD_LINE, except fence bodies (any
// length) and pipe-table rows (HTML_ROW_CAP). Returns the longest offender.
@(private = "file")
longest_bad_line :: proc(o: ^Html_Out) -> int {
	md := string(o.md[:])
	worst := 0
	i := 0
	for i < len(md) {
		j := i
		for j < len(md) && md[j] != '\n' {j += 1}
		in_fence := false
		for f in o.fences {if i > int(f.start) && i < int(f.end) {in_fence = true}}
		n := j - i
		cap := HTML_ROW_CAP if n > 0 && md[i] == '|' else HTML_MD_LINE
		if !in_fence && n > cap {worst = max(worst, n)}
		i = j + 1
	}
	return worst
}

// 1. Headings. Sabotage: `#` for every level; no heading cap.
@(test)
html_conv_headings :: proc(t: ^testing.T) {
	expect_md(t, "<h1>a</h1><h2>b</h2><h3>c</h3><h4>d</h4><h5>e</h5><h6>f</h6>", "# a\n\n## b\n\n### c\n\n#### d\n\n##### e\n\n###### f\n")
	expect_md(t, "<h2>one<br>two</h2>", "## one two\n")
	expect_md(t, "<h1>a<h2>b</h1>", "# a\n\n## b\n") // a heading closes an open heading
	o: Html_Out
	md := conv(strings.concatenate({"<h1>", strings.repeat("word ", 1000, context.temp_allocator), "</h1>"}, context.temp_allocator), {}, &o)
	defer html_out_destroy(&o)
	first := md[:strings.index_byte(md, '\n')]
	testing.expectf(t, strings.has_prefix(first, "# ") && len(first) <= HTML_MD_HEADING + 2 + 450, "the heading line is capped (got %d bytes)", len(first))
	testing.expect(t, strings.count(md, "# ") == 1 && strings.count(md, "word") == 1000, "the rest continues as a paragraph, nothing lost")
}

// 2. Whitespace. Sabotage: collapse U+00A0.
@(test)
html_conv_whitespace :: proc(t: ^testing.T) {
	expect_md(t, "<p>  a \n\t b   c  </p>", "a b c\n")
	expect_md(t, "<p>a&nbsp;&nbsp;b &nbsp; c</p>", "a\u00a0\u00a0b \u00a0 c\n")
	expect_md(t, "<p>a <br> b</p>", "a<br>b\n")
	expect_md(t, "<p><br>a</p>", "a\n") // a <br> at block start is dropped
	expect_md(t, "<p>a<b> b </b>c</p>", "a **b** c\n")
	expect_md(t, "x<span> </span>y", "x y\n")
}

// 3. Lists. Sabotage: no implied </li>.
@(test)
html_conv_lists :: proc(t: ^testing.T) {
	expect_md(t, "<ol start=3><li>x<li>y</ol>", "3. x\n\n4. y\n")
	expect_md(t, "<ul><li>a<ul><li>b<ul><li>c</ul></ul></ul>", "- a\n\n  - b\n\n    - c\n")
	expect_md(t, "<ul><li>a<li>b</ul>", "- a\n\n- b\n")
	expect_md(t, "<li>stray", "- stray\n")
	expect_md(t, "<ul><li></li><li>x</ul>", "- \n\n- x\n")
	expect_md(t, "<ul><li><input type=checkbox checked> done<li><input type=CHECKBOX> todo</ul>", "- [x] done\n\n- [ ] todo\n")
	expect_md(t, "<ol><li><p>a</p><p>b</p></ol>", "1. a\n\n   b\n")
	// A quote that starts an item goes on the line after the marker (T9): the
	// preview draws `7. > q` as the quote with no `7.`. Sabotage: a quote shares
	// the marker line again (only after a task box, as before T9).
	expect_md(t, "<ol start=7><li><blockquote><p>q</p></blockquote><li>n</ol>", "7. \n   > q\n\n8. n\n")
	expect_md(t, "<ul><li><input type=checkbox><blockquote>q</blockquote></ul>", "- [ ] \n  > q\n")
}

// 4. <p> closed by a block. Sabotage: no implied </p>.
@(test)
html_conv_implied_p :: proc(t: ^testing.T) {
	expect_md(t, "<p>a<div>b</div>c", "a\n\nb\n\nc\n")
	expect_md(t, "<p>a<ul><li>b</ul>c", "a\n\n- b\n\nc\n")
	expect_md(t, "<p>a<table><tr><td>b</table>c", "a\n\n| b |\n| --- |\n\nc\n")
	expect_md(t, "<blockquote><p>a<blockquote>b</blockquote></blockquote>", "> a\n>\n> > b\n")
	expect_md(t, "a</p>b", "a\n\nb\n")
	// The Markdown above is the same with or without the implied close (every
	// block start ends the current block). The stack is not: old pages use a
	// bare <p> as a separator, and 600 of them must not fill the 512-deep stack
	// so that a later list is no longer a list.
	md := conv(strings.concatenate({strings.repeat("<p>x", 600, context.temp_allocator), "<ul><li>y</ul>"}, context.temp_allocator))
	testing.expectf(t, strings.has_suffix(md, "x\n\n- y\n"), "600 bare <p> then a list: %q", md[max(0, len(md) - 20):])
}

// 5. Inline formatting is counters. Sabotage: counters as a stack (</b> also
// closing an <i> opened inside it); no restore at a cell.
@(test)
html_conv_formatting :: proc(t: ^testing.T) {
	expect_md(t, "<b><i>x</b>y</i>", "***x**y*\n")
	expect_md(t, "<p><b>a</p><p>b</b>c</p>", "**a**\n\n**b**c\n")
	expect_md(t, "<table><tr><td><b>a<td>b</table>c", "| **a** | b |\n| --- | --- |\n\nc\n")
	expect_md(t, "<s>a</s><u>b</u><mark>c</mark><sub>d</sub><sup>e</sup><kbd>f</kbd><del>g</del><em>h</em>", "~~a~~<u>b</u><mark>c</mark><sub>d</sub><sup>e</sup><kbd>f</kbd>~~g~~*h*\n")
	expect_md(t, "<q>a</q> <code>x`y</code> <tt>z</tt>", "“a” ``x`y`` `z`\n")
	expect_md(t, "<code>`a</code>", "`` `a ``\n")
	expect_md(t, strings.concatenate({strings.repeat("<b>", 200, context.temp_allocator), "x", strings.repeat("</b>", 63, context.temp_allocator), "y"}, context.temp_allocator), "**xy**\n") // saturates at 64: 63 closes leave it bold
}

// 8. Escaping. Sabotage: skip `#`.
@(test)
html_conv_escaping :: proc(t: ^testing.T) {
	all := "\\`*_{}[]()#+-.!|~<>\"$',:;=?@^"
	src := strings.concatenate({"<p>", strings.repeat("x", 1, context.temp_allocator)}, context.temp_allocator)
	_ = src
	// every md_escapable byte, written with a backslash
	b := strings.builder_make(context.temp_allocator)
	for c in transmute([]u8)all {
		if c == '<' {strings.write_string(&b, "&lt;")} else if c == '"' {strings.write_string(&b, "&quot;")} else {strings.write_byte(&b, c)}
	}
	md := conv(strings.concatenate({"<p>a", strings.to_string(b), "</p>"}, context.temp_allocator))
	want := strings.builder_make(context.temp_allocator)
	strings.write_byte(&want, 'a')
	for c in transmute([]u8)all {
		strings.write_byte(&want, '\\')
		strings.write_byte(&want, c)
	}
	strings.write_byte(&want, '\n')
	testing.expectf(t, md == strings.to_string(want), "every escapable byte escaped:\n got  %q\n want %q", md, strings.to_string(want))
	expect_md(t, "<p># not a heading</p><p>- not an item</p><p>1. no</p><p>&gt; no</p>", "\\# not a heading\n\n\\- not an item\n\n1\\. no\n\n\\> no\n")
	expect_md(t, "<p>%%G</p>", "%%G\n") // present; H9 keeps it from vanishing
	expect_md(t, "<p>==x== $$m$$ [[w]] [^1] [!note] ![[e]]</p>", "\\=\\=x\\=\\= \\$\\$m\\$\\$ \\[\\[w\\]\\] \\[\\^1\\] \\[\\!note\\] \\!\\[\\[e\\]\\]\n")
}

// 9. <pre>. Sabotage: fixed 3-tick fence.
@(test)
html_conv_pre :: proc(t: ^testing.T) {
	expect_md(t, "<pre>\n  a &lt; b\n```\n\tc</pre>", "````\n  a < b\n```\n\tc\n````\n")
	expect_md(t, "<pre class=\"x language-python\"><code>p</code></pre>", "```python\np\n```\n")
	expect_md(t, "<pre><code class=\"lang-js\">x<b>y</b><br>z</code></pre>", "```js\nxy\nz\n```\n")
	o: Html_Out
	long := strings.repeat("q", 20_000, context.temp_allocator)
	md := conv(strings.concatenate({"<pre>", long, "</pre>"}, context.temp_allocator), {}, &o)
	defer html_out_destroy(&o)
	testing.expect(t, strings.contains(md, strings.concatenate({"\n", long, "\n"}, context.temp_allocator)), "a 20,000-byte fence line is kept whole")
	testing.expect_value(t, len(o.fences), 1)
	if len(o.fences) == 1 {
		testing.expect_value(t, int(o.fences[0].start), 0)
		testing.expect_value(t, int(o.fences[0].end), len(md) - 1)
	}
}

// 10. Tables. Sabotage: always a data table.
@(test)
html_conv_tables :: proc(t: ^testing.T) {
	expect_md(t, "<table><thead><tr><th align=right>A<th align=center>B</thead><tr><td>1<td>2</table>", "| A | B |\n| ---: | :---: |\n| 1 | 2 |\n")
	expect_md(t, "<table><tr><td>x<td>y<tr><th>H<th>I</table>", "| H | I |\n| --- | --- |\n| x | y |\n")
	expect_md(t, "<table><tr><td>a<td>b<td>c<tr><td>d</table>", "| a | b | c |\n| --- | --- | --- |\n| d |  |  |\n")
	expect_md(t, "<table><tr><td>a|b<td><a href=x.html>l|m</a><td><code>c|d</code></table>", "| a\\|b | [l\\|m](nwt:0) | `c\\|d` |\n| --- | --- | --- |\n")
	expect_md(t, "<table><caption>Cap</caption><tr><td>a</table>", "*Cap*\n\n| a |\n| --- |\n")
	expect_md(t, "<table><tr><td>a<div>b</div>c</table>", "| a<br>b<br>c |\n| --- |\n")
	expect_md(t, "<table><tr><td><p>block</p><td>two</table>", "block\n\ntwo\n")
	expect_md(t, "<ul><li><table><tr><td><p>x</p><p>y</p></table></ul>", "- x\n\n  y\n")
	expect_md(t, "<table><tr><td><img src=a.png alt=pic>t</table>", "| *pic*<br>t |\n| --- |\n")
	expect_md(t, "<table><tr><td><table><tr><td>in</table><td>o</table>", "| in |\n| --- |\n\no\n")
	// 40 columns: 32 columns, the rest joined into the last.
	{
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, "<table><tr>")
		for i in 0 ..< 40 {strings.write_string(&b, "<td>c")}
		md := conv(strings.concatenate({strings.to_string(b), "</table>"}, context.temp_allocator))
		first := md[:strings.index_byte(md, '\n')]
		testing.expectf(t, strings.count(first, "|") == 33, "40 cells -> 32 columns (%d pipes)", strings.count(first, "|"))
		testing.expect(t, strings.has_suffix(first, "| c c c c c c c c c |"), "extra cells join the last")
	}
	// A 7,000-byte row: a layout table.
	{
		o: Html_Out
		md := conv(strings.concatenate({"<table><tr><td>", strings.repeat("w ", 3500, context.temp_allocator), "<td>z</table>"}, context.temp_allocator), {}, &o)
		defer html_out_destroy(&o)
		testing.expect(t, !strings.contains(md, "|"), "a row over 6,000 bytes is a layout table")
		testing.expect_value(t, longest_bad_line(&o), 0)
	}
	// Nesting past 4 flattens to text.
	{
		deep := strings.concatenate({strings.repeat("<table><tr><td><p>", 6, context.temp_allocator), "core", strings.repeat("</table>", 6, context.temp_allocator)}, context.temp_allocator)
		md := conv(deep)
		testing.expectf(t, strings.contains(md, "core"), "deep tables keep their text: %q", md)
	}
}

// 11. Images and their resources. Sabotage: classify before percent-decoding.
@(test)
html_conv_images :: proc(t: ^testing.T) {
	o: Html_Out
	md := conv("<p>an <img src='a b.png' alt='A]b|c' width=300 height=200> in text</p>", {}, &o)
	testing.expect_value(t, md, "an\n\n![A b c|300x200](nwt:0)\n\nin text\n")
	testing.expect(t, len(o.res) == 1 && o.res[0].kind == .Image_Local && o.res[0].url == "a b.png" && o.res[0].w == 300 && o.res[0].h == 200)
	html_out_destroy(&o)
	Case :: struct {
		src:  string,
		kind: Html_Res_Kind,
		url:  string,
		host: string,
	}
	cases := []Case {
		{"img/a.png?x=1#f", .Image_Local, "img\\a.png", ""},
		{"a%20b.png", .Image_Local, "a b.png", ""},
		{"file:///C:/x/y.png", .Image_Local, "C:\\x\\y.png", ""},
		{"https://Cdn.Example.com/i.png", .Image_Remote, "https://Cdn.Example.com/i.png", "cdn.example.com"},
		{"https://example.com:443/i.png", .Image_Remote, "https://example.com:443/i.png", "example.com"},
		{"//example.com/i.png", .Image_Remote, "https://example.com/i.png", "example.com"},
		{"%2F%2Fexample.com/i.png", .Image_Remote, "https://example.com/i.png", "example.com"},
		{"http://example.com/i.png", .Image_Refused, "http://example.com/i.png", "example.com"},
		{"https://example.com:5001/i.png", .Image_Refused, "https://example.com:5001/i.png", "example.com"},
		{"https://127.1/i.png", .Image_Refused, "https://127.1/i.png", "127.1"},
		{"https://localhost./i.png", .Image_Refused, "https://localhost./i.png", "localhost."},
		// A share is a local image resource: the image door reads it only on
		// an allowed server. Device paths stay refused.
		{"file://host/share/i.png", .Image_Local, "\\\\host\\share\\i.png", ""},
		{"file://host/share/a%20b.png?q#f", .Image_Local, "\\\\host\\share\\a b.png", ""},
		{"\\\\server\\share\\i.png", .Image_Local, "\\\\server\\share\\i.png", ""},
		{"%5C%5Cserver%5Cshare%5Ci.png", .Image_Local, "\\\\server\\share\\i.png", ""},
		{"file://./pipe/x", .Image_Refused, "", ""},
		{"file://?/C:/i.png", .Image_Refused, "", ""},
		{"\\\\\\x\\i.png", .Image_Refused, "", ""},
		{"\\\\?\\C:\\i.png", .Image_Refused, "", ""},
		{"\\\\.\\pipe\\x", .Image_Refused, "", ""},
		{"data:image/png;base64,AAAA", .Image_Data, "data:image/png;base64,AAAA", ""},
		{"data:text/html,hi", .Image_Refused, "data:", ""},
		{"javascript:alert(1)", .Image_Refused, "", ""},
	}
	for cs in cases {
		o2: Html_Out
		conv(strings.concatenate({"<img src=\"", cs.src, "\">"}, context.temp_allocator), {}, &o2)
		ok := len(o2.res) == 1 && o2.res[0].kind == cs.kind && o2.res[0].url == cs.url && o2.res[0].host == cs.host
		testing.expectf(t, ok, "img %q -> %v, want %v %q %q", cs.src, o2.res[:], cs.kind, cs.url, cs.host)
		html_out_destroy(&o2)
	}
	// A refused data: image says WHICH refusal (T9): "data:" is not an image, and
	// HTML_DATA_LARGE is over a cap. A page cannot write the tokenizer's marker: its
	// control byte arrives as U+FFFD, and a %01 is decoded only after the check.
	// Sabotage: keep bare "data:" at the tokenizer's 8 MB cut -> the big one says
	// "data:" (could not be shown) instead of too large.
	{
		big := strings.concatenate({"<img src=\"data:image/png;base64,", strings.repeat("A", HTML_DATA_SRC_CAP + 16, context.temp_allocator), "\">"}, context.temp_allocator)
		for cs in ([][2]string{{big, HTML_DATA_LARGE}, {"<img src=\"data:\">", "data:"}, {"<img src=\"data:\x01\">", "data:"}, {"<img src=\"data:%01\">", "data:"}}) {
			o5: Html_Out
			conv(cs[0], {}, &o5)
			ok := len(o5.res) == 1 && o5.res[0].kind == .Image_Refused && o5.res[0].url == cs[1]
			testing.expectf(t, ok, "img %q... -> %q, want %q", cs[0][:min(len(cs[0]), 40)], o5.res[0].url if len(o5.res) > 0 else "", cs[1])
			html_out_destroy(&o5)
		}
	}
	// The fetch gets the URL as written; the rules saw it decoded.
	// Sabotage: fetch the decoded url -> `%2F` and `%3F` reach the server as `/`, `?`.
	Fetch :: struct {
		src, url, fetch: string,
	}
	for cs in ([]Fetch {
			{"https://img.example.com/a%2Fb%3Fc%20d.png?x=%26", "https://img.example.com/a/b?c d.png?x=&", "https://img.example.com/a%2Fb%3Fc%20d.png?x=%26"},
			{"//img.example.com/a%2Fb.png", "https://img.example.com/a/b.png", "https://img.example.com/a%2Fb.png"},
			{"%2F%2Fimg.example.com/a.png", "https://img.example.com/a.png", "https://img.example.com/a.png"},
		}) {
		o4: Html_Out
		conv(strings.concatenate({"<img src=\"", cs.src, "\">"}, context.temp_allocator), {}, &o4)
		ok := len(o4.res) == 1 && o4.res[0].kind == .Image_Remote && o4.res[0].url == cs.url && o4.res[0].fetch == cs.fetch
		testing.expectf(t, ok, "img %q -> url %q fetch %q, want %q %q", cs.src, o4.res[0].url if len(o4.res) > 0 else "", o4.res[0].fetch if len(o4.res) > 0 else "", cs.url, cs.fetch)
		html_out_destroy(&o4)
	}
	// srcset when there is no src; no src at all is the alt text.
	o3: Html_Out
	conv("<img srcset='s.png 1x, t.png 2x' alt=a><img alt=onlyalt>", {}, &o3)
	testing.expect(t, len(o3.res) == 1 && o3.res[0].url == "s.png")
	testing.expect(t, strings.contains(string(o3.md[:]), "onlyalt"))
	html_out_destroy(&o3)
	// An image-only link: the image, then a link labeled with its alt.
	expect_md(t, "<a href='https://e.com/'><img src='i.png' alt='Home'></a>", "![Home](nwt:1)\n\n[Home](nwt://0)\n")
	expect_md(t, "<a href='https://e.com/'><img src='https://cdn.e.com/i.png'></a>", "![](nwt:1)\n\n[cdn.e.com](nwt://0)\n")
}

// 12. Links. Sabotage: keep empty-label links.
@(test)
html_conv_links :: proc(t: ^testing.T) {
	o: Html_Out
	md := conv("<p><a href='https://e.com/a?b'>one</a> <a href='mailto:x@e.com'>two</a> <a href='//e.com/p'>three</a> <a href='my%20file.txt#s'>four</a> <a href='file:///C:/d/f.md'>five</a> <a href='javascript:x()'>six</a> <a href='#top'>seven</a> <a href='x.html'></a> <a href=' '>eight</a></p>", {}, &o)
	testing.expect_value(t, md, "[one](nwt://0) [two](nwt://1) [three](nwt://2) [four](nwt:3) [five](nwt:4) six [seven](#top) eight\n")
	Want :: struct {
		kind: Html_Res_Kind,
		url:  string,
	}
	wants := []Want{{.Link_Url, "https://e.com/a?b"}, {.Link_Url, "mailto:x@e.com"}, {.Link_Url, "https://e.com/p"}, {.Link_Path, "my file.txt"}, {.Link_Path, "C:\\d\\f.md"}, {.Link_Path, "x.html"}}
	for w, i in wants {
		ok := i < len(o.res) && o.res[i].kind == w.kind && o.res[i].url == w.url
		testing.expectf(t, ok, "res[%d] = %v, want %v", i, o.res[i] if i < len(o.res) else Html_Res{}, w)
	}
	html_out_destroy(&o)
	expect_md(t, "<a href=x>a [b] c</a>", "[a [b](nwt:0)\\] [c](nwt:0)\n")
	expect_md(t, "<a href=x>a<a href=y>b</a>", "[a](nwt:0) [b](nwt:1)\n") // <a> closes an open <a>
	// Links that touch are two words; text that touches a link is not split (T9).
	// Sabotage: no space between touching links -> "[Features](nwt:0)[Pricing](nwt:1)".
	// A permalink mark after a heading is dropped; the same mark to a URL, or a
	// fragment link with words, is kept (T9). Sabotage: keep the mark.
	expect_md(t, "<h2 id=s>Setup<a class=headerlink href=\"#s\">¶</a></h2><p>x <a href=#s>#</a> y <a href=#s>see setup</a> <a href=u>¶</a></p>", "## Setup\n\nx y [see setup](#s) [¶](nwt:0)\n")
	expect_md(t, "<nav><a href=f>Features</a><a href=p>Pricing</a><a href=b>Blog</a></nav>", "[Features](nwt:0) [Pricing](nwt:1) [Blog](nwt:2)\n")
	expect_md(t, "<p><a href=x>one</a>, <a href=y>two</a>. <a href=z>three</a>s</p>", "[one](nwt:0)\\, [two](nwt:1)\\. [three](nwt:2)s\n")
	// A button is a box: its label does not run into its neighbors. Sabotage: no
	// space at a button's edges -> "AcceptReject".
	expect_md(t, "<p>Cookies.<button>Accept</button><button>Reject</button>Thanks</p>", "Cookies\\. Accept Reject Thanks\n")
	expect_md(t, "<b><a href=x>bold link</a></b>", "**[bold link](nwt:0)**\n")
	expect_md(t, "<a href=x><h3>Title</h3><p>desc</p></a>", "### [Title](nwt:0)\n\n[desc](nwt:0)\n")
	expect_md(t, "<a href='file://host/x'>unc</a> <a href='%5C%5Cs%5Cx'>unc2</a> <a href='data:text/html,x'>d</a>", "unc unc2 d\n")
	// A 3,000-byte label: three consecutive links to the same target.
	md2 := conv(strings.concatenate({"<a href=x>", strings.repeat("y", 3000, context.temp_allocator), "</a>"}, context.temp_allocator))
	testing.expectf(t, strings.count(md2, "](nwt:0)") == 3, "3 consecutive links: %d", strings.count(md2, "](nwt:0)"))
}

// 13. Anchors. Sabotage: the next block for an inline id.
@(test)
html_conv_anchors :: proc(t: ^testing.T) {
	o: Html_Out
	md := conv("<h2 id=intro>Intro</h2><p>one <span id=mid>two</span></p><p>three <a name=n3></a>four</p><div id=last></div>", {}, &o)
	defer html_out_destroy(&o)
	testing.expect_value(t, md, "## Intro\n\none two\n\nthree four\n")
	p2 := strings.index(md, "one")
	p3 := strings.index(md, "three")
	testing.expect_value(t, int(o.anchors["intro"]), 0)
	testing.expect_value(t, int(o.anchors["mid"]), p2)
	testing.expect_value(t, int(o.anchors["n3"]), p3)
	testing.expect_value(t, int(o.anchors["last"]), len(md))
}

// 14. A million nested elements: no crash, a fixed stack. Sabotage: no depth cap.
@(test)
html_conv_deep_nesting :: proc(t: ^testing.T) {
	src := strings.concatenate({strings.repeat("<div>", 1_000_000, context.temp_allocator), "x", strings.repeat("<ul><li>", 200_000, context.temp_allocator)})
	defer delete(src)
	o: Html_Out
	md := conv(src, {}, &o)
	defer html_out_destroy(&o)
	testing.expect(t, strings.has_prefix(md, "x\n"), "text is kept")
	lines := strings.split(md, "\n", context.temp_allocator)
	worst := 0
	for l in lines {worst = max(worst, len(l) - len(strings.trim_left(l, " -")))}
	testing.expectf(t, worst <= 2 * HTML_MAX_NEST, "list indentation stops at level 8 (%d)", worst)
}

// 15. Unmatched end tags and implied closes are O(1). Sabotage: a linear stack
// scan in open_in_scope. Input A is the spec's (`</x>` is unknown, so it is a
// block break); input B uses a KNOWN element that is never open, which is the
// case a stack scan would pay for.
//
// What O(1) means is what is asserted: 511 open elements cost no more than 1 open
// element on the same token stream (within 2x + 2 ms). Never a limit in
// milliseconds: input A takes 19 ms alone on a fast core and 75 ms on a slow one,
// with nothing wrong. The two readings alternate, so a busy machine slows both.
@(test)
html_conv_unmatched_end_tags :: proc(t: ^testing.T) {
	tail := [2]string {
		strings.concatenate({strings.repeat("</x>", 64 * 1024, context.temp_allocator), strings.repeat("<dd>", 64 * 1024, context.temp_allocator)}, context.temp_allocator),
		strings.repeat("</section>", 64 * 1024, context.temp_allocator),
	}
	names := [2]string{"A", "B"}
	once :: proc(src: string) -> f64 {
		start := time.tick_now()
		o: Html_Out
		conv(src, {}, &o)
		html_out_destroy(&o)
		return time.duration_milliseconds(time.tick_since(start))
	}
	for tl, k in tail {
		deep_src := strings.concatenate({strings.repeat("<div>", 511, context.temp_allocator), tl}, context.temp_allocator)
		shallow_src := strings.concatenate({strings.repeat("<div>", 1, context.temp_allocator), strings.repeat(" ", 510 * 5, context.temp_allocator), tl}, context.temp_allocator)
		deep, shallow := max(f64), max(f64)
		for _ in 0 ..< 5 {
			deep = min(deep, once(deep_src))
			shallow = min(shallow, once(shallow_src))
		}
		fmt.printf("unmatched end tags, input %s: %.1f ms with 511 open, %.1f ms with 1 open\n", names[k], deep, shallow)
		testing.expectf(t, deep < 2 * shallow + 2, "input %s: 511 open elements cost %.1f ms against %.1f ms for 1: not O(1)", names[k], deep, shallow)
	}
}

// 16 (converter half). A 10 MB word and a 10 MB title= stay bounded.
@(test)
html_conv_huge :: proc(t: ^testing.T) {
	word := strings.repeat("w", 10 * 1024 * 1024)
	defer delete(word)
	src := strings.concatenate({"<p title=\"", word, "\">", word, "</p>"})
	defer delete(src)
	o: Html_Out
	conv(src, {}, &o)
	defer html_out_destroy(&o)
	testing.expect_value(t, longest_bad_line(&o), 0)
	testing.expect(t, len(o.md) < len(word) + len(word) / 100, "the word is written once, split into lines")
}

// 17. Aggregate string cap. Sabotage: no aggregate cap.
@(test)
html_conv_str_cap :: proc(t: ^testing.T) {
	href := strings.repeat("h", 8000, context.temp_allocator)
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	for i in 0 ..< 2500 {
		strings.write_string(&b, "<a href='")
		strings.write_string(&b, href)
		strings.write_string(&b, "'>L</a> ")
	}
	o: Html_Out
	md := conv(strings.to_string(b), {}, &o)
	defer html_out_destroy(&o)
	testing.expectf(t, o.str_bytes <= HTML_STR_CAP, "str_bytes %d", o.str_bytes)
	testing.expectf(t, len(o.res) < 2500 && len(o.res) > 2000, "later links are text (%d resources)", len(o.res))
	testing.expect(t, strings.has_suffix(strings.trim_space(md), " L"), "the last link is plain text")
	// The count cap: 100,001 short links.
	b2 := strings.builder_make()
	defer strings.builder_destroy(&b2)
	for i in 0 ..< HTML_MAX_RES + 1 {strings.write_string(&b2, "<a href=a>L</a> ")}
	o2: Html_Out
	conv(strings.to_string(b2), {}, &o2)
	testing.expect_value(t, len(o2.res), HTML_MAX_RES)
	html_out_destroy(&o2)
}

// 18 (converter half). Malformed input converts without loss of what is there.
@(test)
html_conv_malformed :: proc(t: ^testing.T) {
	expect_md(t, "a<!-- never closed <b>x", "a\n")
	expect_md(t, "a <b>b</b> < c <3 </> d", "a **b** \\< c \\<3 d\n")
	expect_md(t, "x<a href=\"y>never", "x\n")
	expect_md(t, "<p>t<b", "t\n")
	expect_md(t, "<o:p>word</o:p> <my-widget>w</my-widget>", "word\n\nw\n")
}

// 19. The source map. Sabotage: a table's row pairs at </table>.
@(test)
html_conv_smap :: proc(t: ^testing.T) {
	src := "<title>T</title><h1>a</h1><p>b</p><table><tr><td>r1<tr><td>r2<tr><td>r3</table><ul><li>c<li>d</ul><pre>e\nf</pre><p>" + "long " + "</p>"
	big := strings.concatenate({src, "<p>", strings.repeat("word ", 2000, context.temp_allocator), "</p><p>end</p>"}, context.temp_allocator)
	o: Html_Out
	md := conv(big, {}, &o)
	defer html_out_destroy(&o)
	testing.expect(t, len(o.smap) > 0 && o.smap[0].md == 0, "smap covers 0")
	for i in 1 ..< len(o.smap) {
		testing.expectf(t, o.smap[i].md > o.smap[i - 1].md && o.smap[i].src >= o.smap[i - 1].src, "smap non-decreasing at %d: %v %v", i, o.smap[i - 1], o.smap[i])
	}
	// Each table row's pair carries that row's own source offset.
	r1 := strings.index(md, "| r1 |")
	r2 := strings.index(md, "| r2 |")
	r3 := strings.index(md, "| r3 |")
	testing.expectf(t, html_md_to_src(&o, r2) == strings.index(big, "<tr><td>r2"), "row r2 maps to its <tr> (%d)", html_md_to_src(&o, r2))
	testing.expectf(t, html_md_to_src(&o, r3) == strings.index(big, "<tr><td>r3"), "row r3 maps to its <tr> (%d)", html_md_to_src(&o, r3))
	_ = r1
	// Every pair round-trips to its own block.
	for m in o.smap {
		back := html_src_to_md(&o, html_md_to_src(&o, int(m.md)))
		testing.expectf(t, back == int(m.md), "round trip of md %d -> src %d -> md %d", m.md, html_md_to_src(&o, int(m.md)), back)
	}
	// Inside a long paragraph there are soft-break pairs, at least 256 apart.
	testing.expect(t, len(o.smap) > 12, "soft-break pairs inside a long paragraph")
}

// 19b. A block's pair is at its tag's `<`, not at its first text: the block
// opens lazily, and a line that starts with the tag must map to that block.
// Sabotage: mark the pair at the text (c.src).
@(test)
html_conv_smap_block_tag :: proc(t: ^testing.T) {
	src := "<p>one</p>\n<h2><b>Two</b></h2>\n<ul>\n<li>three</li></ul>\n<pre>four</pre>\n<div>x</div>after"
	o: Html_Out
	md := conv(src, {}, &o)
	defer html_out_destroy(&o)
	pair_of :: proc(o: ^Html_Out, md: int) -> int {
		for m in o.smap {if int(m.md) == md {return int(m.src)}}
		return -1
	}
	cases := [][2]string{{"## ", "<h2>"}, {"- three", "<li>"}, {"```", "<pre>"}, {"x\n", "<div>"}}
	for k in cases {
		b := strings.index(md, k[0])
		want := strings.index(src, k[1])
		testing.expectf(t, b >= 0 && pair_of(&o, b) == want, "block %q: pair at %d, want %d", k[0], pair_of(&o, b), want)
		testing.expectf(t, html_src_to_md(&o, want) == b, "the tag's `<` (%d) maps to block %q", want, k[0])
	}
	// Text after a block's end tag is not that block's: its pair is at the text.
	a := strings.index(md, "after")
	testing.expectf(t, pair_of(&o, a) == strings.index(src, "after"), "text after </div>: pair at %d", pair_of(&o, a))
}

// 20. The title. Sabotage: always emit it.
@(test)
html_conv_title :: proc(t: ^testing.T) {
	expect_md(t, "<title>Doc  One</title><h1>Doc One</h1><p>x</p>", "# Doc One\n\nx\n")
	expect_md(t, "<title>Doc</title><p>x</p>", "# Doc\n\nx\n")
	expect_md(t, "<title>A#1</title><h2>A#1</h2>", "## A\\#1\n")
	expect_md(t, "<title>T</title><body><svg><title>no</title></svg><p>x", "# T\n\nx\n")
	o: Html_Out
	conv("<html><head><title>Hi</title></head><body><p id=a>x</p></body>", {}, &o)
	defer html_out_destroy(&o)
	testing.expect_value(t, o.title, "Hi")
	testing.expect_value(t, int(o.anchors["a"]), len("# Hi\n\n"))
}

// 21. Line rules and front matter. Sabotage: hr as `---`.
@(test)
html_conv_line_rules :: proc(t: ^testing.T) {
	expect_md(t, "<hr><p>a</p><hr>", "***\n\na\n\n***\n")
	testing.expect(t, !strings.has_prefix(conv("---<hr>"), "---"))
	testing.expect(t, !strings.has_prefix(conv("<p>---</p>"), "---"))
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "<ul><li><blockquote><p>")
	for i in 0 ..< 3000 {
		strings.write_string(&b, "<b>bold</b> <a href=x>link text</a> <code>code ` x</code> word&amp; ")
	}
	strings.write_string(&b, strings.repeat("z", 9000, context.temp_allocator))
	strings.write_string(&b, "</blockquote></ul><h3>")
	strings.write_string(&b, strings.repeat("hh ", 800, context.temp_allocator))
	strings.write_string(&b, "</h3><table><tr><td>")
	strings.write_string(&b, strings.repeat("c ", 2500, context.temp_allocator))
	strings.write_string(&b, "</table>")
	o: Html_Out
	conv(strings.to_string(b), {}, &o)
	defer html_out_destroy(&o)
	testing.expectf(t, longest_bad_line(&o) == 0, "a line over the cap: %d bytes", longest_bad_line(&o))
}

// 22. Caps: truncated, and the notice is the last block. Sabotage: ignore the cap.
@(test)
html_conv_caps :: proc(t: ^testing.T) {
	src := strings.repeat("<p>paragraph text here</p>", 10_000, context.temp_allocator)
	o: Html_Out
	md := conv(src, {src_cap = 64 * 1024}, &o)
	testing.expect_value(t, o.truncated, Html_Trunc.Source_Cap)
	testing.expect(t, strings.has_suffix(md, "Switch to Write to see all of it\\.\n"), "the notice is last")
	html_out_destroy(&o)
	o2: Html_Out
	md2 := conv(src, {out_cap = 32 * 1024}, &o2)
	testing.expect_value(t, o2.truncated, Html_Trunc.Output_Cap)
	testing.expect(t, len(md2) < 34 * 1024 && strings.has_suffix(md2, "all of it\\.\n"), "output stops at the cap, notice last")
	html_out_destroy(&o2)
	o3: Html_Out
	md3 := conv(src, {src_cap = 64 * 1024, partial = true}, &o3)
	testing.expect(t, o3.truncated == .None && strings.has_suffix(md3, "Reading the rest of the file…\n"), "the first-open prefix says it is reading")
	html_out_destroy(&o3)
}

// 23. Cancel: false within one block. Sabotage: never poll.
@(test)
html_conv_cancel :: proc(t: ^testing.T) {
	State :: struct {
		reads:  int,
		cancel: bool,
	}
	st: State
	rd :: proc(data: rawptr, pos: int, dst: []u8) -> int {
		s := (^State)(data)
		s.reads += 1
		s.cancel = true // canceled as soon as the first block is read
		pat := "<p>a b c</p>";for i in 0 ..< len(dst) {dst[i] = pat[(pos + i) % 12]}
		return len(dst)
	}
	src := Html_Reader_Source{data = &st, read = rd, length = 10 * 1024 * 1024}
	o: Html_Out
	ok := html_to_md(src, {}, &st.cancel, &o)
	html_out_destroy(&o)
	testing.expect(t, !ok, "a canceled conversion returns false")
	testing.expectf(t, st.reads <= 2, "it stops within one block (%d reads)", st.reads)
	// A refused read: truncated = .Read_Fault, still a result.
	rd2 :: proc(data: rawptr, pos: int, dst: []u8) -> int {
		if pos > 0 {return 0}
		pat := "<p>a b c</p>";for i in 0 ..< len(dst) {dst[i] = pat[i % 12]}
		return len(dst)
	}
	o2: Html_Out
	ok2 := html_to_md({read = rd2, length = 200_000}, {}, nil, &o2)
	testing.expect(t, ok2 && o2.truncated == .Read_Fault, "a refused read ends as .Read_Fault")
	html_out_destroy(&o2)
}

// 24. A page built by scripts.
@(test)
html_conv_scripted :: proc(t: ^testing.T) {
	o: Html_Out
	md := conv("<html><head><title>App</title><script src=a.js></script></head><body><div id=root></div><script>render()</script></body>", {}, &o)
	testing.expect(t, o.scripted_empty, "scripted_empty")
	testing.expect_value(t, md, "This page is built by scripts\\, which Newtpad does not run\\. Switch to Write to see its source\\.\n")
	html_out_destroy(&o)
	expect_md(t, "<html><body></body></html>", "This file has no text to show\\.\n")
}

// A page packed into a script: its fallback text
// shows under one notice at the top. Sabotage: never set script_packed (the
// positive rows fail); drop the text limit (the article row fails); count the
// <noscript> text as the page's whole text (the comments row fails).
@(test)
html_conv_packed :: proc(t: ^testing.T) {
	big := strings.repeat("var a=1;", 4096, context.temp_allocator) // 32 KB
	Case :: struct {
		name, src: string,
		packed:    bool,
	}
	words := strings.repeat("word ", 400, context.temp_allocator) // 1,600 non-space bytes
	cases := []Case {
		{"a bundled page: fallback text and a 32 KB script", strings.concatenate({"<title>Bundled Page</title><div>This page requires JavaScript to display.</div><div>Unpacking...</div><script>", big, "</script>"}, context.temp_allocator), true},
		{"an unclosed 32 KB script to the end of the file", strings.concatenate({"<p>Loading</p><script>", big}, context.temp_allocator), true},
		{"a <noscript> fallback and external scripts", "<noscript>You need to enable JavaScript to run this app.</noscript><div id=root></div><script src=main.js></script>", true},
		// 128 KB is 80 times its text: only the text limit keeps this page clear.
		{"an article with a 128 KB script", strings.concatenate({"<p>", words, "</p><script>", big, big, big, big, "</script>"}, context.temp_allocator), false},
		{"a short page with a small script", "<p>Hello there, this is a short page.</p><script>track()</script>", false},
		{"a page whose <noscript> is a small part of its text", "<p>A real article with enough words in it to be the page.</p><noscript>Enable scripts</noscript><script src=c.js></script>", false},
		{"a short page with no script", strings.concatenate({"<p>Unpacking...</p><style>", big, "</style>"}, context.temp_allocator), false},
	}
	for c in cases {
		o: Html_Out
		md := conv(c.src, {}, &o)
		testing.expectf(t, o.script_packed == c.packed, "%s: script_packed %v, want %v", c.name, o.script_packed, c.packed)
		has := strings.has_prefix(md, "This page keeps its text inside scripts")
		testing.expectf(t, has == c.packed && strings.count(md, "keeps its text") == (1 if c.packed else 0), "%s: the notice is the first block exactly when packed (got %q)", c.name, md[:min(len(md), 80)])
		html_out_destroy(&o)
	}
	// The notice is on top, the title under it, then the page; the map starts at 0
	// and names the title's line too.
	o: Html_Out
	md := conv(cases[0].src, {}, &o)
	defer html_out_destroy(&o)
	nl := strings.index(md, "\n\n")
	testing.expectf(t, nl > 0 && strings.has_prefix(md[nl + 2:], "# Bundled Page\n\nThis page requires JavaScript"), "notice, then the title, then the fallback (got %q)", md)
	testing.expectf(t, len(o.smap) >= 2 && o.smap[0] == {0, 0} && int(o.smap[1].md) == nl + 2, "the map: {0,0}, then the title's line (got %v)", o.smap[:min(3, len(o.smap))])
	when HTML_INTENT {
		testing.expectf(t, len(o.intent) >= 3 && o.intent[0].kind == .Notice && o.intent[1].kind == .Heading, "the intent stream: the notice, then the title (got %v, %v)", o.intent[0].kind, o.intent[1].kind)
	}
}

// The intent stream (HTML_INTENT): per block a kind, per run text and style,
// from the HTML events. The fuzz mode (T4) compares it against the preview.
@(test)
html_conv_intent :: proc(t: ^testing.T) {
	when HTML_INTENT {
		o: Html_Out
		conv("<h2>T</h2><p>a <b>b</b> <a href=x>l</a></p><pre>c</pre>", {}, &o)
		defer html_out_destroy(&o)
		testing.expect_value(t, len(o.intent), 3)
		if len(o.intent) == 3 {
			testing.expect(t, o.intent[0].kind == .Heading && o.intent[0].level == 2)
			testing.expect(t, o.intent[1].kind == .Para && o.intent[2].kind == .Fence)
			p := o.intent[1]
			got := strings.builder_make(context.temp_allocator)
			for r in o.intent_runs[p.run_lo:p.run_hi] {
				strings.write_string(&got, string(o.intent_text[r.lo:r.hi]))
				strings.write_string(&got, "|")
			}
			testing.expect_value(t, strings.to_string(got), "a |b| |l|")
			testing.expect(t, .Bold in o.intent_runs[p.run_lo + 1].style && .Link in o.intent_runs[p.run_lo + 3].style)
		}
	}
}

// The packed tag-name table (html_tag_name): each name is its Html_Tag member
// lowercased, the names are sorted (html_tag_of binary-searches them), and each
// finds its own tag. Sabotage: swap two offsets in HTML_TAG_OFFS.
@(test)
html_tag_names_packed :: proc(t: ^testing.T) {
	for i in 1 ..< len(Html_Tag) {
		tag := Html_Tag(i)
		n := html_tag_name(tag)
		want := strings.to_lower(fmt.tprint(tag), context.temp_allocator)
		testing.expectf(t, n == want, "tag %v is named %q", tag, n)
		if i > 1 {testing.expectf(t, html_tag_name(Html_Tag(i - 1)) < n, "tag names not sorted at %s", n)}
		testing.expectf(t, html_tag_of(n) == tag, "html_tag_of(%q) = %v", n, html_tag_of(n))
	}
	testing.expect_value(t, html_tag_name(.Unknown), "")
	testing.expect_value(t, html_tag_of("nosuchtag"), Html_Tag.Unknown)
}

// Found by htmlfuzztest. Each case was run against the converter
// before its fix and failed there.
@(test)
html_conv_fuzz_regressions :: proc(t: ^testing.T) {
	// A code span of three or more backticks first on a line opened a fence.
	expect_md(t, "<p><code>a``</code></p>", "\t``` a`` ```\n")
	// ...and right after a list marker the tab moves the item's content column:
	// the marker gets a line of its own.
	expect_md(t, "<ul><li><code>a``</code> b</li></ul>", "- \n  \t``` a`` ``` b\n")
	// An item whose first block is not a paragraph: `- ## h` and `- ***` are text.
	expect_md(t, "<ul><li><h2>h</h2>x</li></ul>", "- \n  ## h\n\n  x\n")
	expect_md(t, "<ul><li><hr>x</li></ul>", "- \n  ***\n\n  x\n")
	// A link label holding a code span: both shared one buffer, and the code
	// flush overwrote the label being written.
	// The same link also split the paragraph in two at the code span.
	expect_md(t, "<code>x<a href=y>lab</a></code>", "`x`[lab](nwt:0)\n")
	// Two markers on one line (`- - ` is a rule), a quote after a task box.
	expect_md(t, "<ul><li><ul><li></li></ul></li></ul>", "- \n  - \n")
	expect_md(t, "<ul><li><input type=checkbox><blockquote>q</blockquote></li></ul>", "- [ ] \n  > q\n")
	// One task box per item, and only before its text.
	expect_md(t, "<ul><li><input type=checkbox><input type=checkbox checked>a</li></ul>", "- [ ] a\n")
	// A quoted item's indent stays on its blank line.
	expect_md(t, "<blockquote><ul><li><p>a</p><p>b</p></li></ul></blockquote>", "> - a\n>   \n>   b\n")
	// A data table inside a list item or a quote is lifted: written as a pipe table
	// after the outermost item or quote closes. Sabotage: `lift`
	// false in table_finish (the cells come back as blocks under the item).
	expect_md(t, "<blockquote><table><tr><th>a</th><th>b</th></tr></table></blockquote>", "| a | b |\n| --- | --- |\n")
	expect_md(t, "<ul><li>Item one<table><tr><th>a</th><th>b</th></tr><tr><td>1</td><td>2</td></tr></table></li><li>two</li></ul>", "- Item one\n\n| a | b |\n| --- | --- |\n| 1 | 2 |\n\n- two\n")
	expect_md(t, "<ul><li>a<ul><li>b<table id=t><tr><td>x</td></tr></table>c</li></ul>d</li></ul><p>after</p>", "- a\n\n  - b\n\n    c\n\n  d\n\n| x |\n| --- |\n\nafter\n")
	{
		o: Html_Out
		md := conv("<ol><li>a<table id=tb><tr><td>x</td></tr></table></li></ol>", {}, &o)
		defer html_out_destroy(&o)
		at, ok := o.anchors["tb"]
		testing.expectf(t, ok && strings.has_prefix(md[at:], "| x |"), "a lifted table's id names the lifted table (%v at %d in %q)", ok, at, md)
	}
	// A verbatim `\|` in a cell kept the row from splitting only with one more `\`.
	expect_md(t, "<table><tr><th><code>a\\|b</code></th><th>c</th></tr></table>", "| `a\\\\\\|b` | c |\n| --- | --- |\n")
	// An ordered marker has at most nine digits.
	expect_md(t, "<ol start=999999999><li>a<li>b</ol>", "999999999. a\n\n999999999. b\n")
	// Two code spans in a heading get a space, not a merged backtick run.
	expect_md(t, "<h2><code>a</code><code>b</code></h2>", "## `a` `b`\n")
}

// html_data_url_bytes (T5): the worker's decode of a `data:` image payload.
// Sabotage: drop the whitespace skip -> the wrapped payload fails.
@(test)
html_data_url_decode :: proc(t: ^testing.T) {
	Case :: struct {
		url:  string,
		want: string,
		ok:   bool,
	}
	cases := []Case {
		{"data:image/png;base64,SGVsbG8=", "Hello", true},
		{"data:image/png;base64,SGVsbG8", "Hello", true},
		{"data:image/png;base64,SGVs\n bG8h", "Hello!", true}, // whitespace in the payload is skipped
		{"DATA:image/gif;BASE64,AAEC", "\x00\x01\x02", true},
		{"data:image/png;base64,SGVsbG8===", "", false},
		{"data:image/png;base64,SG=Vs", "", false},
		{"data:image/png;base64,S", "", false},
		{"data:image/png;base64,SG?s", "", false},
		{"data:image/svg+xml,%3Csvg%3E", "<svg>", true},
		{"data:image/png;base64", "", false},
		{"https://e.com/x.png", "", false},
	}
	for c in cases {
		b, ok := html_data_url_bytes(c.url)
		defer delete(b)
		testing.expectf(t, ok == c.ok && (!ok || string(b) == c.want), "%q -> %q %v (want %q %v)", c.url, string(b), ok, c.want, c.ok)
	}
}

// Found by htmlfuzztest once its generator put more into table cells (T5): a
// numeric reference to a C0 control (`&#2;`) reached the cell buffer as 0x02,
// the converter's own raw-pipe marker, and was written as `\|`. A reference to a
// C0 control is U+FFFD, as a raw C0 byte is. Sabotage: drop that case in html_ref.
@(test)
html_conv_c0_reference :: proc(t: ^testing.T) {
	md := conv("<table><tr><th>&#2;a</th><th>&#x3;b&#4;</th></tr></table><p>&#1;c&#9;d</p>")
	bad := false
	for b in transmute([]u8)md {if b >= 1 && b <= 4 {bad = true}}
	testing.expectf(t, !bad && !strings.contains(md, "\\|"), "a C0 reference leaked: %q", md)
	testing.expectf(t, strings.contains(md, "�a") && strings.contains(md, "�c"), "a C0 reference is U+FFFD: %q", md)
}

// An item that starts inside a block of the open item does not close that block (item_closes),
// so the end of the block still ends the line. Sabotage: leave `item_closes` out.
@(test)
html_conv_item_in_block :: proc(t: ^testing.T) {
	for b in ([]string{"section", "form", "article", "blockquote", "details"}) {
		one := conv(strings.concatenate({"<ul><li>a<", b, "><li>q</", b, "><span>after</span></ul>"}, context.temp_allocator))
		testing.expectf(t, !strings.contains(one, "qafter") && strings.contains(one, "after"), "<li> in <%s>: %q", b, one)
		two := conv(strings.concatenate({"<dl><dd>a<", b, "><dd>q</", b, "><span>after</span></dl>"}, context.temp_allocator))
		testing.expectf(t, !strings.contains(two, "qafter") && strings.contains(two, "after"), "<dd> in <%s>: %q", b, two)
	}
	// ...and an ordinary list with no end tags is what it was.
	md := conv("<ul><li>a<li><div>b<li><p>c</ul>")
	testing.expectf(t, strings.contains(md, "- a") && strings.contains(md, "- b") && strings.contains(md, "- c") && !strings.contains(md, "- - "), "items with no end: %q", md)
}

// A block in a table, but in no cell, is ignored but for this: its words do not run into the
// next ones. An end tag with no start changes nothing, as in a browser.
@(test)
html_conv_block_outside_cells :: proc(t: ^testing.T) {
	for b in ([]string{"pre", "summary", "h2", "section"}) {
		md := conv(strings.concatenate({"<table><tr><", b, ">one</", b, "><a>two</a></tr></table>"}, context.temp_allocator))
		testing.expectf(t, strings.contains(md, "one two"), "<%s> in a row: %q", b, md)
	}
	md := conv("<table><tr><td>a</section>b</td></tr></table>")
	testing.expectf(t, strings.contains(md, "ab"), "an end with no start: %q", md)
}
