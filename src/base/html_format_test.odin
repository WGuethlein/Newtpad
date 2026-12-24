#+build-project-name !product
package base

import "core:math/rand"
import "core:strings"
import "core:testing"

@(private = "file")
hf_ok :: proc(t: ^testing.T, src, want, label: string, loc := #caller_location) {
	out, err, at := html_format(transmute([]u8)src, 2, context.temp_allocator)
	if err != .None {
		testing.expectf(t, false, "%s: refused with %v at %d", label, err, at, loc = loc)
		return
	}
	testing.expectf(t, string(out) == want, "%s:\n got %q\nwant %q", label, string(out), want, loc = loc)
	again, err2, _ := html_format(out, 2, context.temp_allocator)
	testing.expectf(t, err2 == .None && string(again) == string(out), "%s: a second time changes it (%v)\n %q", label, err2, string(again), loc = loc)
}

@(private = "file")
hf_shown :: proc(src: string) -> string {
	b := transmute([]u8)src
	o: Html_Out
	html_to_md(html_source_bytes(&b), {}, nil, &o)
	defer html_out_destroy(&o)
	return strings.clone(string(o.md[:]), context.temp_allocator)
}

@(test)
html_format_void :: proc(t: ^testing.T) {
	hf_ok(t, `<div><hr><div>a</div></div>`, "<div>\n  <hr>\n  <div>a</div>\n</div>\n", "<hr> has no end tag")
	hf_ok(t, `<head><meta charset=utf-8><link rel="x" href=a/><META name=b><title>A <b> c</title></head>`, "<head>\n  <meta charset=utf-8>\n  <link rel=\"x\" href=a/>\n  <META name=b>\n  <title>A <b> c</title>\n</head>\n", "a head, and a title is text")
	hf_ok(t, `<table><colgroup><col><col></colgroup><tr><td>1</td><td>2</td></tr></table>`, "<table>\n  <colgroup>\n    <col>\n    <col>\n  </colgroup>\n  <tr>\n    <td>1</td>\n    <td>2</td>\n  </tr>\n</table>\n", "a table")
	hf_ok(t, `<DIV><Hr><p>x</P></div>`, "<DIV>\n  <Hr>\n  <p>x</P>\n</div>\n", "capital and small letters are one name")
}

@(test)
html_format_inline :: proc(t: ^testing.T) {
	hf_ok(t, `<div><span>a</span><span>b</span></div>`, "<div><span>a</span><span>b</span></div>\n", "no space comes between two inline elements")
	hf_ok(t, `<div><img src=a><br><img src=b></div>`, "<div><img src=a><br><img src=b></div>\n", "...and none around <br> and <img>")
	hf_ok(t, `<div><a>1</a><a>2</a> <a>3</a><div>x</div><a>4</a> <!-- c --><a>5</a></div>`, "<div><a>1</a><a>2</a> <a>3</a>\n  <div>x</div>\n  <a>4</a> <!-- c --><a>5</a></div>\n", "between blocks a row of inline elements stays as it was")
	hf_ok(t, `<div><a>1</a><script>x</script><a>2</a><div>x</div></div>`, "<div><a>1</a><script>x</script><a>2</a>\n  <div>x</div>\n</div>\n", "a script between two of them draws nothing: no space there")
	hf_ok(t, `<div><my-a>1</my-a><my-a>2</my-a><div>x</div></div>`, "<div><my-a>1</my-a><my-a>2</my-a>\n  <div>x</div>\n</div>\n", "an unknown name is inline")
	hf_ok(t, `<ul><li style="display:inline">1</li><li style='DISPLAY: Inline-Block'>2</li><li>3</li></ul>`, "<ul><li style=\"display:inline\">1</li><li style='DISPLAY: Inline-Block'>2</li>\n  <li>3</li>\n</ul>\n", "a style attribute makes a block inline")
	hf_ok(t, `<div><div style="white-space: pre"><div>a</div>  <div>b</div></div></div>`, "<div>\n  <div style=\"white-space: pre\"><div>a</div>  <div>b</div></div>\n</div>\n", "...or makes its spaces show")
	hf_ok(t, `<div><tr><td>a</td><td>b</td></tr><div>x</div></div>`, "<div><tr><td>a</td><td>b</td></tr>\n  <div>x</div>\n</div>\n", "cells outside a table are no blocks")
	hf_ok(t, `<div><form><i>a</i><form><i>b</i></form><div>x</div></form></div>`, "<div>\n  <form><i>a</i><form><i>b</i></form>\n    <div>x</div>\n  </form>\n</div>\n", "a form in a form is no block")
}

@(test)
html_format_kept :: proc(t: ^testing.T) {
	hf_ok(t, "<div><pre>\n  a\n   <b>b</b></pre><textarea>\n </div> <p>\n</textarea><hr></div>", "<div>\n  <pre>\n  a\n   <b>b</b></pre>\n  <textarea>\n </div> <p>\n</textarea>\n  <hr>\n</div>\n", "pre and textarea")
	hf_ok(t, "<div><script>if (a</b/.test(x) && \"</div>\")\n  go()\n</script><style>a > b { }</style></div>", "<div>\n  <script>if (a</b/.test(x) && \"</div>\")\n  go()\n</script>\n  <style>a > b { }</style>\n</div>\n", "script and style are text")
	hf_ok(t, "<div><script><!--\nw('<script></script>')\n--></script><hr></div>", "<div>\n  <script><!--\nw('<script></script>')\n--></script>\n  <hr>\n</div>\n", "a script in a script's comment")
	hf_ok(t, `<div><ul><li>a<li>b</ul><hr><p>c<div>d</div></div>`, "<div><ul><li>a<li>b</ul><hr><p>c<div>d</div></div>\n", "a <p> with no end tag: the element around it")
	hf_ok(t, `<div><ul><li><hr><li>b</ul><table><tr><td>1<td>2</tr></table></div>`, "<div>\n  <ul><li><hr><li>b</ul>\n  <table>\n    <tr><td>1<td>2</tr>\n  </table>\n</div>\n", "...and the ones beside that are laid out")
	hf_ok(t, `<div>one <div>two</div></div>`, "<div>one <div>two</div></div>\n", "an element with text of its own")
	hf_ok(t, `<div><svg viewBox="0 0 1 1"><title>t</title><path d="M0"/><g><use href="#a"/></g></svg><hr></div>`, "<div><svg viewBox=\"0 0 1 1\"><title>t</title><path d=\"M0\"/><g><use href=\"#a\"/></g></svg>\n  <hr>\n</div>\n", "a picture in the page")
	hf_ok(t, `<div><a title=it's href=x/>q</a><a b'c>r</a><hr></div>`, "<div><a title=it's href=x/>q</a><a b'c>r</a>\n  <hr>\n</div>\n", "a quote inside a name or a value")
	hf_ok(t, `<div><!--> a <div>b</div><!-- c --!><hr></div>`, `<div><!--> a <div>b</div><!-- c --!><hr></div>`+"\n", "the two short comments")
}

@(test)
html_format_refuses :: proc(t: ^testing.T) {
	bad :: proc(t: ^testing.T, src: string, want: Xml_Error, want_at: int, loc := #caller_location) {
		out, err, at := html_format(transmute([]u8)src, 2, context.temp_allocator)
		testing.expectf(t, err == want && at == want_at && out == nil, "%q: %v at %d, want %v at %d", src, err, at, want, want_at, loc = loc)
	}
	bad(t, `<ul><li><i>a</ul>`, .Not_Closed, 8)
	bad(t, `<p>a`, .Not_Closed, 0)
	bad(t, `<div><i><p>a</i>b</div>`, .Not_Closed, 8)
	bad(t, `<div/><hr>`, .Not_Closed, 0)
	bad(t, `<div></span></div>`, .Unbalanced, 5)
	bad(t, `<b><i>x</b></i>`, .Not_Closed, 3)
	bad(t, `<div><script>x</div>`, .Unterminated, 5)
	bad(t, `<div a="x></div>`, .Unterminated, 0)
	bad(t, `hello <b>x</b>`, .Stray_Text, 0)
	bad(t, `<html><head><i>a</i></head><body><i>b</i></body></html>`, .Changes_Meaning, 12)
	bad(t, `<html><body><i>a</i></body></html><i>b</i>`, .Changes_Meaning, 34)
	bad(t, `<?php echo 1 > 0 ?><div></div>`, .Stray_Text, 0)
	bad(t, " \n ", .Empty, 0)
}

// Pages like the ones that people save. Each must be formatted, and show the same.
@(test)
html_format_pages :: proc(t: ^testing.T) {
	pages := []struct {
		src:  string,
		want: []string, // lines that must be there
	} {
		{
			"<!DOCTYPE html><html lang=en><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width, initial-scale=1\"><title>News & more</title><link rel=\"stylesheet\" href=\"/a.css?x=1&amp;y=2\"><script async src=\"/t.js\"></script><script>window.d=window.d||[];function g(){d.push(arguments)}if(1<2&&3>2){g('</div>')}</script><style>body{margin:0}a>b{color:red}</style><noscript><style>.x{display:none}</style></noscript></head><body class=home><!-- tag --><noscript><iframe src=\"https://example.com/ns.html\" height=0></iframe></noscript><a class=skip href=\"#m\">Skip</a><header><nav><ul><li><a href=\"/\">Home</a></li><li><a href=\"/n\">News</a><ul><li>One</li></ul></li></ul></nav></header><main id=m><h1>Title</h1><p>Text with <em>words</em> and<br>a break.</p><img src=\"a.png\" alt=\"A > B\"><img src=b.png><form action=/s><label>Name<input name=n></label><input type=submit disabled><select><option>1<option selected>2</select></form></main><footer><p>&copy; 2026</p></footer><script src=/z.js defer></script></body></html>",
			{"  <head>", "    <meta charset=\"utf-8\">", "  <body class=home>", "    <!-- tag -->", "    <header>", "          <li><a href=\"/\">Home</a></li>", "      <img src=\"a.png\" alt=\"A > B\"><img src=b.png>", "    <script src=/z.js defer></script>"},
		},
		{
			"<html>\r\n<body bgcolor=\"#ffffff\">\r\n<center><table width=600 cellpadding=0><tbody><tr><td><img src=\"l.gif\" width=1><br></td><td align=center><font size=2>Dear <b>you</b>,</font></td></tr><tr><td colspan=2><hr></td></tr></tbody></table></center>\r\n</body></html>\r\n",
			{"      <table width=600 cellpadding=0>", "            <td><img src=\"l.gif\" width=1><br></td>", "              <hr>"},
		},
		{
			"<?xml version=\"1.0\" encoding=\"utf-8\"?><!DOCTYPE html><html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>T</title><meta charset=\"utf-8\"/></head><body><div id=\"a\"/><section><h2>C</h2><p>t</p></section></body></html>",
			{"    <title>T</title>", "    <div id=\"a\"/>", "      <h2>C</h2>"},
		},
	}
	for p, k in pages {
		out, err, at := html_format(transmute([]u8)p.src, 2, context.temp_allocator)
		testing.expectf(t, err == .None, "page %d: %v at %d: %q", k, err, at, p.src[at:min(at + 40, len(p.src))])
		lines := strings.split_lines(string(out), context.temp_allocator)
		for w in p.want {
			found := false
			for l in lines {found |= l == w}
			testing.expectf(t, found, "page %d has no line %q in\n%s", k, w, string(out))
		}
		testing.expectf(t, hf_shown(p.src) == hf_shown(string(out)), "page %d shows something else", k)
	}
}

// Random pages: what is formatted shows the same in the reader, and a second time changes nothing.
@(test)
html_format_random :: proc(t: ^testing.T) {
	BLOCK := []string{"div", "ul", "li", "section", "table", "tbody", "tr", "td", "form", "h2", "p", "pre", "details", "summary", "blockquote", "noscript"}
	INLINE := []string{"span", "a", "b", "my-x", "button", "select", "svg", "em"}
	LEAF := []string{"<br>", "<img src=a>", "<hr>", "<input>", "<meta name=x>", "<!-- c -->", "<script>a</b</script>", "<textarea> x </textarea>", "<style>a>b</style>", "<wbr>"}
	node :: proc(sb: ^strings.Builder, depth: int, block, inline, leaf: []string) {
		pick :: proc(a: []string) -> string {return a[rand.int_max(len(a))]}
		for _ in 0 ..< 1 + rand.int_max(4) {
			if rand.int_max(4) == 0 {strings.write_string(sb, pick([]string{" ", "\n  ", "\t"}))}
			r := rand.int_max(10)
			switch {
			case r < 2 && depth > 1:
				strings.write_string(sb, pick([]string{"word", "a b", "<p>", "<li>q", " c", "d ", "&nbsp;", "x&lt;y"}))
			case r < 5:
				strings.write_string(sb, pick(leaf))
			case depth < 7:
				n := pick(block) if rand.int_max(3) != 0 else pick(inline)
				strings.write_string(sb, "<")
				strings.write_string(sb, n)
				strings.write_string(sb, ">")
				node(sb, depth + 1, block, inline, leaf)
				strings.write_string(sb, "</")
				strings.write_string(sb, n)
				strings.write_string(sb, ">")
			}
		}
	}
	done, changed := 0, 0
	for k in 0 ..< 6000 {
		sb := strings.builder_make(context.temp_allocator)
		if k % 3 == 0 {html_fuzz_doc(&sb)} else {node(&sb, 0, BLOCK, INLINE, LEAF)}
		src := strings.to_string(sb)
		out, err, _ := html_format(transmute([]u8)src, 2, context.temp_allocator)
		testing.expectf(t, k % 3 == 0 || err != .Changes_Meaning, "the check at the end had to stop %q", src)
		if err != .None {continue}
		done += 1
		if strings.count(string(out), "\n") > 3 {changed += 1}
		if a, b := hf_shown(src), hf_shown(string(out)); a != b {
			testing.expectf(t, false, "shows something else:\n src %q\n out %q\n was %q\n now %q", src, string(out), a, b)
			return
		}
		again, _, _ := html_format(out, 2, context.temp_allocator)
		if string(again) != string(out) {
			testing.expectf(t, false, "a second time changes it:\n src %q\n once %q\n twice %q", src, string(out), string(again))
			return
		}
		if k % 100 == 99 {free_all(context.temp_allocator)}
	}
	testing.expectf(t, done > 2000 && changed > 500, "most are formatted (%d, %d with more than 3 lines)", done, changed)
}

// The check at the end, on its own.
@(test)
html_format_same :: proc(t: ^testing.T) {
	same :: proc(t: ^testing.T, a, b: string, want: bool, loc := #caller_location) {
		testing.expectf(t, html_same(transmute([]u8)a, transmute([]u8)b) == want, "html_same(%q, %q) is not %v", a, b, want, loc = loc)
	}
	same(t, "<div><i>a</i><i>b</i></div>", "<div><i>a</i> <i>b</i></div>", false)
	same(t, "<div><i>a</i> <i>b</i></div>", "<div><i>a</i>\n   <i>b</i></div>", true)
	same(t, "<div><p>a</p><p>b</p></div>", "<div>\n<p>a</p>\n<p>b</p></div>", true)
	same(t, "<pre>a b</pre>", "<pre>a  b</pre>", false)
	same(t, "<p>a</p>", "<p>b</p>", false)
	same(t, "<p>a</p>", "<p>a</p><p></p>", false)
	same(t, "<p>a b</p>", "<p>ab</p>", false)
}
