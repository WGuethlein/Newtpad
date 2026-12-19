// Layer: base -- the HTML reader's document generator, for the program's
// `htmlfuzztest` mode (HTML reader spec §8.4). Pure: it only writes HTML.
//
// Grammar-aware, like lang_fuzz.odin: every tag of §3.3, attributes the converter
// reads (and quoting forms it must survive), every character-reference form,
// comments, doctypes and stray `<`, and text drawn from a pool that holds every
// base.md_escapable byte plus the Obsidian constructs the shadow must keep as
// text (`%%`, `==`, `#tag`, `[[`, `$$` ...). Tags are opened and closed from a
// stack of its own, with a share of misnested and unmatched closes and documents
// left unclosed. html_fuzz_mutate damages a given document (a fixture).
//
// Uses context.random_generator: a seeded generator gives the same documents.
package base

import "core:math/rand"
import "core:strings"

@(private = "file")
FZ_BLOCK := []string{"p", "h1", "h2", "h3", "h4", "h5", "h6", "ul", "ol", "menu", "li", "li", "li", "blockquote", "pre", "div", "section", "article", "main", "header", "footer", "nav", "aside", "figure", "figcaption", "details", "summary", "center", "fieldset", "legend", "hgroup", "search", "body", "html", "form", "address", "dl", "dt", "dd", "table", "caption", "thead", "tbody", "tfoot", "tr", "td", "th", "td", "xmp", "listing"}
@(private = "file")
FZ_INLINE := []string{"b", "strong", "i", "em", "cite", "dfn", "var", "s", "strike", "del", "u", "ins", "mark", "sub", "sup", "kbd", "code", "tt", "samp", "a", "a", "a", "q", "span", "font", "abbr", "small", "big", "time", "label", "data", "bdi", "bdo", "ruby", "rb", "rt", "rp", "output", "button", "meter", "progress", "noscript", "object", "picture", "x-widget", "o:p", "foo"}
@(private = "file")
FZ_VOID := []string{"br", "br", "hr", "img", "img", "input", "wbr"}
@(private = "file")
FZ_DROP := []string{"script", "style", "template", "iframe", "noembed", "noframes", "textarea", "svg", "math", "canvas", "video", "audio", "select", "option", "head", "title"}
@(private = "file")
FZ_TEXT := []string{
	"word", "two words", "Some text here", "é", "中文", "😀", "x", "a", "end.",
	"%%", "%%G%%", "%%comment", "==", "==mark==", "#tag", "#", "##", "[[wiki]]", "[[", "]]", "![[e]]", "$$", "$x$", "$$\n", "[^1]", "[^n]: d",
	"---", "***", "___", "1.", "2)", "- item", "* item", "+ item", "> q", "```", "~~~", "[!note]", "**b**", "_i_", "__u__", "~~s~~",
	"a|b", "|", "\\|", "<", ">", "<b>", "&", "</p>", "http://example.com/x", "https://a.b/c?d=e", "www.x.com", "a@b.co",
	"\\", "\\\\", "`", "``", "`x`", "[a](b)", "![a](b)", "(x)", "{y}", "-", "+", ".", "!", "~", "\"", "'", ",", ":", ";", "=", "?", "@", "^", "_", "*", "[", "]",
	"  ", " ", "\n", "\n\n", "\t", "\u00a0", "\u200b",
}
@(private = "file")
FZ_REFS := []string{"&amp;", "&lt;", "&gt;", "&quot;", "&#39;", "&apos;", "&#65;", "&#x41;", "&#x1F600;", "&nbsp;", "&copy", "&copy;", "&notanentity;", "&#0;", "&#xD800;", "&#x110000;", "&#128;", "&#150;", "&amp", "&", "&#", "&#x;", "&eacute;", "&hellip;", "&#123456789;", "&lt", "&gt=", "&#x2014;"}
@(private = "file")
FZ_JUNK := []string{"<!-- c -->", "<!---->", "<!DOCTYPE html>", "<?xml x?>", "</>", "< a", "<3", "<!x>", "<![CDATA[ c ]]>", "</ p>", "<p", "a<b", "<a<b>", "</br>", "<br/>", "<p/>", "</3>"}
@(private = "file")
FZ_HREF := []string{"https://example.com/p", "http://x.y/", "mailto:a@b.co", "//host/p", "rel/path.html", "rel%20sp.md", "#sec", "#", "#a b", "javascript:alert(1)", "file:///C:/x.txt", "file://host/x", "../up.html", "data:text/html,x", "", "https://e.com/a)b", "x]y"}
@(private = "file")
FZ_SRC := []string{"pic.png", "https://e.com/i.png", "//h/i.png", "data:image/png;base64,iVBORw0KGgo=", "data:image/gif;base64,R0lGODlhAQABAAAAACw=", "file://host/x.png", "%2F%2Fhost/x.png", "\\\\?\\C:\\x.png", "\\\\.\\pipe\\x", "", "http://e.com/i.png", "a b.png"}
@(private = "file")
FZ_ALT := []string{"alt text", "]", "|", "a]b|c", "", "[x]", "*s*", "  pad  ", "#h", "line\nbreak", "é"}
@(private = "file")
FZ_CLASS := []string{"language-js", "lang-py", "x language-go y", "language-mermaid", "plain", "language-a`b"}

@(private = "file")
fz_pick :: proc(a: []string) -> string {return a[rand.int_max(len(a))]}

@(private = "file")
fz_attr :: proc(sb: ^strings.Builder, name, value: string) {
	strings.write_byte(sb, ' ')
	strings.write_string(sb, name)
	if len(value) == 0 && rand.int_max(3) == 0 {return}
	strings.write_byte(sb, '=')
	q: u8 = '"'
	switch rand.int_max(4) {
	case 0:
		q = '\''
	case 1:
		plain := len(value) > 0
		for b in transmute([]u8)value {if b == ' ' || b == '"' || b == '\'' || b == '>' || b == '\n' || b == '=' || b == '`' {plain = false}}
		if plain {q = 0}
	}
	if q != 0 {strings.write_byte(sb, q)}
	for b in transmute([]u8)value {
		if b == q {strings.write_string(sb, "&quot;" if q == '"' else "&#39;")} else {strings.write_byte(sb, b)}
	}
	if q != 0 {strings.write_byte(sb, q)}
}

@(private = "file")
fz_text :: proc(sb: ^strings.Builder) {
	for _ in 0 ..< 1 + rand.int_max(4) {
		switch rand.int_max(10) {
		case 0:
			// every escapable byte, the one table the converter shares with the preview
			for b in 0 ..< 128 {if md_escapable(u8(b)) && rand.int_max(3) == 0 {strings.write_byte(sb, u8(b))}}
		case 1:
			strings.write_string(sb, fz_pick(FZ_REFS))
		case:
			strings.write_string(sb, fz_pick(FZ_TEXT))
		}
		if rand.int_max(2) == 0 {strings.write_byte(sb, ' ')}
	}
}

@(private = "file")
fz_open :: proc(sb: ^strings.Builder, tag: string) {
	strings.write_byte(sb, '<')
	// Tag names are ASCII case-insensitive.
	if rand.int_max(8) == 0 {strings.write_string(sb, strings.to_upper(tag, context.temp_allocator))} else {strings.write_string(sb, tag)}
	switch tag {
	case "a":
		if rand.int_max(6) != 0 {fz_attr(sb, "href", fz_pick(FZ_HREF))}
		if rand.int_max(6) == 0 {fz_attr(sb, "name", "n")}
	case "img":
		if rand.int_max(5) != 0 {fz_attr(sb, "src", fz_pick(FZ_SRC))} else if rand.int_max(2) == 0 {fz_attr(sb, "srcset", "a.png 1x, b.png 2x")}
		if rand.int_max(4) != 0 {fz_attr(sb, "alt", fz_pick(FZ_ALT))}
		if rand.int_max(3) == 0 {fz_attr(sb, "width", fz_pick([]string{"1", "600", "x", "40px"}))}
		if rand.int_max(4) == 0 {fz_attr(sb, "height", fz_pick([]string{"1", "300", "-2"}))}
	case "pre", "code":
		if rand.int_max(3) == 0 {fz_attr(sb, "class", fz_pick(FZ_CLASS))}
	case "ol":
		if rand.int_max(3) == 0 {fz_attr(sb, "start", fz_pick([]string{"3", "-1", "x", "0", "99999999999"}))}
	case "td", "th":
		if rand.int_max(3) == 0 {fz_attr(sb, "align", fz_pick([]string{"left", "center", "RIGHT", "middle", "justify"}))}
	case "input":
		fz_attr(sb, "type", fz_pick([]string{"checkbox", "text", "CHECKBOX"}))
		if rand.int_max(2) == 0 {fz_attr(sb, "checked", "")}
	}
	if rand.int_max(8) == 0 {fz_attr(sb, "id", fz_pick([]string{"sec", "a", "x y", "é"}))}
	if rand.int_max(12) == 0 {fz_attr(sb, "title", "t\"x")}
	if rand.int_max(16) == 0 {fz_attr(sb, "onclick", "a>b")}
	if rand.int_max(16) == 0 {strings.write_string(sb, " /")}
	strings.write_byte(sb, '>')
}

// A small table whose cells hold a code span or a link label with a `|` in it:
// raw in the shadow, those must still not split the row (the converter writes
// them `\|` in a data table). Random tags rarely meet in this shape on their own.
@(private = "file")
fz_pipe_table :: proc(sb: ^strings.Builder) {
	PIPES := []string{"a|b", "|", "x||y", "| lead", "trail |"}
	strings.write_string(sb, "<table><tr>")
	for _ in 0 ..< 1 + rand.int_max(3) {
		strings.write_string(sb, "<th>" if rand.int_max(3) == 0 else "<td>")
		switch rand.int_max(3) {
		case 0:
			strings.write_string(sb, "<code>")
			strings.write_string(sb, fz_pick(PIPES))
			strings.write_string(sb, "</code>")
		case 1:
			strings.write_string(sb, "<a href=\"")
			strings.write_string(sb, fz_pick(FZ_HREF))
			strings.write_string(sb, "\">")
			strings.write_string(sb, fz_pick(PIPES))
			strings.write_string(sb, "</a>")
		case:
			fz_text(sb)
		}
	}
	if rand.int_max(2) == 0 {strings.write_string(sb, "<tr><td>c|d<td><code>e|f</code>")}
	strings.write_string(sb, "</table>")
}

// One random document into sb.
html_fuzz_doc :: proc(sb: ^strings.Builder) {
	stack: [64]string
	n := 0
	steps := 1 + rand.int_max(60)
	if rand.int_max(6) == 0 {strings.write_string(sb, "<!DOCTYPE html><html><head><title>Fuzz <b>T</b></title></head><body>")}
	for _ in 0 ..< steps {
		switch r := rand.int_max(100); {
		case r < 38:
			fz_text(sb)
		case r < 62:
			tag := fz_pick(FZ_BLOCK) if rand.int_max(2) == 0 else fz_pick(FZ_INLINE)
			fz_open(sb, tag)
			if n < len(stack) {stack[n] = tag;n += 1}
		case r < 82:
			if n == 0 {
				strings.write_string(sb, "</")
				strings.write_string(sb, fz_pick(FZ_INLINE) if rand.int_max(2) == 0 else fz_pick(FZ_BLOCK))
				strings.write_byte(sb, '>')
				continue
			}
			k := n - 1
			if rand.int_max(5) == 0 {k = rand.int_max(n)} // misnested: close one below the top
			strings.write_string(sb, "</")
			strings.write_string(sb, stack[k])
			strings.write_byte(sb, '>')
			copy(stack[k:], stack[k + 1:n])
			n -= 1
		case r < 89:
			fz_open(sb, fz_pick(FZ_VOID))
		case r < 92:
			strings.write_string(sb, fz_pick(FZ_JUNK))
		case r < 95:
			fz_pipe_table(sb)
		case:
			tag := fz_pick(FZ_DROP)
			fz_open(sb, tag)
			strings.write_string(sb, "dropped < content </p> \"</")
			strings.write_string(sb, tag)
			strings.write_string(sb, "x\" ")
			if rand.int_max(8) != 0 {
				strings.write_string(sb, "</")
				strings.write_string(sb, tag)
				strings.write_byte(sb, '>')
			}
		}
	}
	if rand.int_max(4) != 0 {
		for n > 0 {
			n -= 1
			strings.write_string(sb, "</")
			strings.write_string(sb, stack[n])
			strings.write_byte(sb, '>')
		}
	}
}

// `doc` damaged by one to four edits: a cut, a random snippet put in, a span
// doubled, or the tail dropped. Edits land on any byte (a UTF-8 sequence may break).
html_fuzz_mutate :: proc(sb: ^strings.Builder, doc: string) {
	cur := strings.clone(doc, context.temp_allocator)
	for _ in 0 ..< 1 + rand.int_max(4) {
		if len(cur) == 0 {break}
		a := rand.int_max(len(cur) + 1)
		b := min(len(cur), a + rand.int_max(24))
		tmp := strings.builder_make(context.temp_allocator)
		switch rand.int_max(4) {
		case 0:
			strings.write_string(&tmp, cur[:a])
			strings.write_string(&tmp, cur[b:])
		case 1:
			strings.write_string(&tmp, cur[:a])
			snip := strings.builder_make(context.temp_allocator)
			if rand.int_max(2) == 0 {fz_text(&snip)} else {fz_open(&snip, fz_pick(FZ_INLINE) if rand.int_max(2) == 0 else fz_pick(FZ_BLOCK))}
			strings.write_string(&tmp, strings.to_string(snip))
			strings.write_string(&tmp, cur[a:])
		case 2:
			strings.write_string(&tmp, cur[:b])
			strings.write_string(&tmp, cur[a:])
		case 3:
			strings.write_string(&tmp, cur[:max(a, 1)])
		}
		cur = strings.to_string(tmp)
	}
	strings.write_string(sb, cur)
}
