// Layer: base -- reformatting HTML.
//
// NOT THE XML FORMATTER WITH ONE MORE RULE, which this was until 2026-12-24. HTML is written in
// other ways: <br> and <meta> have no end tag, a script is text, a quote counts only at the
// start of a value. The XML reader took <meta> for an element that is never closed, and refused
// nearly every page that people have.
//
// WHAT IT MUST NEVER DO is change what the page shows. In HTML a line break is a space, and
// between two INLINE elements a space shows:
//
//     <div><span>a</span><span>b</span></div>
//
// With the two on their own lines, "ab" becomes "a b". So:
//
//   - a new line goes only where at least one side is a block, a hidden element (<script>,
//     <meta>, a comment) at such a place, or the edge of a block;
//   - all from one inline element to the next stays as it was, byte for byte;
//   - an element with text of its own stays as it was, with all that is in it. So do <pre>,
//     <textarea>, <script>, <style>, <p>, and each element that is inline;
//   - a name that is not known counts as inline (<my-button>), as in a browser;
//   - HTML allows <li>, <p>, <td> and some others without an end tag. Where one ends is not
//     guessed: the element around it stays as it was;
//   - where the page is not built as it is written, it refuses: any other element with no end
//     tag, text around <body>, a tag that closes nothing.
//
// The style sheet is not known here. A page that makes <li> inline gets the spaces between
// them that every formatter puts there. A style attribute is looked at.
//
// The cost: a page of prose comes back close to unchanged, and a page of structure -- the
// minified <div>s that people stare at -- becomes readable.
package base

// The inline elements, for the HTML READER (html_reader.odin): what an element it does not know
// is. The formatter asks the other way round, for the blocks (HTML_BLOCKS).
//
// From the HTML Living Standard's rendering section. `img`, `input`, `button`,
// `select` and `textarea` are here because they are replaced/inline-level and a
// line break beside them renders exactly as it does beside a `<span>`.
@(private = "file")
HTML_INLINE := [?]string {
	"a",
	"abbr",
	"b",
	"bdi",
	"bdo",
	"br",
	"button",
	"cite",
	"code",
	"data",
	"datalist",
	"dfn",
	"em",
	"i",
	"img",
	"input",
	"kbd",
	"label",
	"map",
	"mark",
	"meter",
	"noscript",
	"object",
	"output",
	"picture",
	"pre",
	"progress",
	"q",
	"rp",
	"rt",
	"ruby",
	"s",
	"samp",
	"select",
	"slot",
	"small",
	"span",
	"strong",
	"sub",
	"sup",
	"svg",
	"template",
	"textarea",
	"time",
	"u",
	"var",
	"video",
	"wbr",
}

// Case-insensitive over ASCII: `<SPAN>` and `<span>` are the same element, and a
// hand-written or legacy page may use either. Compared without allocating -- this
// runs once per token on a file that can be megabytes.
html_is_inline :: proc(name: string) -> bool {
	if len(name) == 0 || len(name) > 16 {return false} // no inline name is longer
	for cand in HTML_INLINE {
		if len(cand) != len(name) {continue}
		same := true
		for i in 0 ..< len(name) {
			c := name[i]
			if c >= 'A' && c <= 'Z' {c += 32}
			if c != cand[i] {
				same = false
				break
			}
		}
		if same {return true}
	}
	return false
}

// --- the formatter ------------------------------------------------------------------

@(private = "file")
Html_Class :: enum u8 {
	Inline, // spaces beside it can show. Also every name that is not known here: a browser draws those inline
	Block, // starts and ends a line of its own
	Hidden, // draws nothing: a comment, <script>, <meta>
}

// The elements that a browser lays out as blocks, with no style sheet. The parts of a page and
// of a table count only where a browser takes them (html_class).
@(private = "file", rodata)
HTML_BLOCKS := [?]string {
	"address", "article", "aside", "blockquote", "center", "dd", "details", "dialog", "dir", "div", "dl", "dt",
	"fieldset", "figcaption", "figure", "footer", "form", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hgroup",
	"hr", "legend", "li", "listing", "main", "menu", "nav", "ol", "p", "pre", "search", "section", "summary",
	"table", "ul", "xmp",
}

// Blocks whose own spaces show, or that a block inside would end (<p>).
@(private = "file", rodata)
HTML_KEEP := [?]string{"p", "pre", "listing", "summary"}

@(private = "file", rodata)
HTML_HIDDEN := [?]string{"base", "link", "meta", "script", "style", "template", "title"}

@(private = "file", rodata)
HTML_VOID := [?]string {
	"area", "base", "basefont", "bgsound", "br", "col", "embed", "frame", "hr", "img", "input", "keygen", "link",
	"meta", "param", "source", "track", "wbr",
}

// The elements that need no end tag: the end of the element around them is theirs too.
@(private = "file", rodata)
HTML_OPTIONAL := [?]string {
	"caption", "colgroup", "dd", "dt", "li", "optgroup", "option", "p", "rp", "rt", "tbody", "td", "tfoot", "th", "thead",
	"tr",
}

// The elements whose content is text up to their own end tag, whatever is in it.
@(private = "file", rodata)
HTML_RAW := [?]string{"iframe", "noembed", "noframes", "plaintext", "script", "style", "textarea", "title", "xmp"}

@(private = "file")
Html_Item_Kind :: enum u8 {
	Space, // only spaces and line breaks
	Text,
	Note, // a comment, <!DOCTYPE>, an end tag that a browser ignores
	Leaf, // an element with no elements in it: <br>, and <script> to its end tag
	Open,
	Close,
}

@(private = "file")
Html_Item :: struct {
	kind:   Html_Item_Kind,
	end:    int,
	name:   string,
	inline: bool, // its style attribute says so
	keep:   bool, // its style attribute says that spaces show
}

@(private = "file")
html_ws :: #force_inline proc(c: u8) -> bool {return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f'}

@(private = "file")
html_letter :: #force_inline proc(c: u8) -> bool {return c | 32 >= 'a' && c | 32 <= 'z'}

// `lower` is in small letters.
@(private = "file")
html_is :: proc(name, lower: string) -> bool {
	if len(name) != len(lower) {return false}
	for i in 0 ..< len(name) {
		c := name[i]
		if c >= 'A' && c <= 'Z' {c += 32}
		if c != lower[i] {return false}
	}
	return true
}

@(private = "file")
html_in :: proc(name: string, list: []string) -> bool {
	for l in list {if html_is(name, l) {return true}}
	return false
}

@(private = "file")
html_has :: proc(s, lower: string) -> bool {
	for i in 0 ..= len(s) - len(lower) {if html_is(s[i:i + len(lower)], lower) {return true}}
	return false
}

@(private = "file")
html_find :: proc(src: []u8, from: int, s: string) -> int {
	for i := from; i + len(s) <= len(src); i += 1 {
		if src[i] == s[0] && string(src[i:i + len(s)]) == s {return i}
	}
	return -1
}

// The tag at `i`, from its name to its `>`, as a browser reads it: a quote counts only at the
// start of a value, and a `/` only right before the `>` and not in a value.
@(private = "file")
html_tag :: proc(src: []u8, i: int) -> (t: Html_Item, self: bool, ok: bool) {
	j := i
	for j < len(src) && !html_ws(src[j]) && src[j] != '/' && src[j] != '>' {j += 1}
	t.name = string(src[i:j])
	for {
		self = false
		for j < len(src) && (html_ws(src[j]) || src[j] == '/') {
			self = src[j] == '/'
			j += 1
		}
		if j >= len(src) {return}
		if src[j] == '>' {
			t.end = j + 1
			return t, self, true
		}
		at := j
		j += 1 // a `=` here is part of the name
		for j < len(src) && !html_ws(src[j]) && src[j] != '/' && src[j] != '>' && src[j] != '=' {j += 1}
		attr := string(src[at:j])
		k := j
		for k < len(src) && html_ws(src[k]) {k += 1}
		if k >= len(src) || src[k] != '=' {continue}
		j = k + 1
		for j < len(src) && html_ws(src[j]) {j += 1}
		if j >= len(src) {return}
		at = j
		if q := src[j]; q == '"' || q == '\'' {
			at += 1
			for j += 1; j < len(src) && src[j] != q; j += 1 {}
			if j >= len(src) {return}
			j += 1
		} else {
			for j < len(src) && !html_ws(src[j]) && src[j] != '>' {j += 1}
		}
		if html_is(attr, "style") {
			css := string(src[at:j])
			t.inline = html_has(css, "display") && (html_has(css, "inline") || html_has(css, "contents"))
			t.keep = html_has(css, "white-space")
		}
	}
}

// Past `</name>`, for an element whose content is text. A script can hold a whole script in
// `<!-- -->`, and that one's end tag is not its own.
@(private = "file")
html_raw_end :: proc(src: []u8, from: int, name: string) -> (end: int, ok: bool) {
	tag_at :: proc(src: []u8, i: int, name: string) -> bool {
		e := i + len(name)
		return e < len(src) && html_is(string(src[i:e]), name) && (html_ws(src[e]) || src[e] == '/' || src[e] == '>')
	}
	script := html_is(name, "script")
	lower: [16]u8
	for i in 0 ..< len(name) {lower[i] = name[i] | 32}
	nm := string(lower[:len(name)])
	comment, inner := false, false
	for i := from; i < len(src); i += 1 {
		if script && comment && src[i] == '-' && html_find(src[:min(len(src), i + 3)], i, "-->") == i {comment, inner = false, false}
		if src[i] != '<' {continue}
		rest := string(src[i:min(len(src), i + 4)])
		if script && rest == "<!--" {comment = true}
		if comment && !inner && tag_at(src, i + 1, nm) {inner = true}
		if len(rest) < 2 || rest[1] != '/' || !tag_at(src, i + 2, nm) {continue}
		if inner {
			inner = false
			continue
		}
		t, _, closed := html_tag(src, i + 2)
		return t.end, closed
	}
	return
}

// What stands at `i`. `drawn`: in an <svg> or <math>, where `/>` ends an element and a
// script is an element like the others. `xml`: `/>` ends every element.
@(private = "file")
html_item :: proc(src: []u8, i: int, drawn, xml: bool) -> (t: Html_Item, ok: bool) {
	starts :: proc(src: []u8, i: int) -> bool { // is this `<` the start of something?
		if i + 1 >= len(src) {return false}
		c := src[i + 1]
		return html_letter(c) || c == '!' || c == '?' || c == '/' && i + 2 < len(src) && src[i + 2] != '>'
	}
	upto :: proc(src: []u8, from: int, s: string) -> (t: Html_Item, ok: bool) {
		k := html_find(src, from, s)
		return {kind = .Note, end = k + len(s)}, k >= 0
	}
	if src[i] != '<' || !starts(src, i) {
		t.kind = .Space
		j := i
		for ; j < len(src) && (src[j] != '<' || !starts(src, j)); j += 1 {
			if !html_ws(src[j]) {t.kind = .Text}
		}
		t.end = j
		return t, true
	}
	rest := string(src[i:])
	switch src[i + 1] {
	case '!':
		if len(rest) >= 9 && drawn && rest[:9] == "<![CDATA[" {return upto(src, i + 9, "]]>")}
		if len(rest) < 4 || rest[:4] != "<!--" {return upto(src, i, ">")}
		if len(rest) > 4 && rest[4] == '>' {return {kind = .Note, end = i + 5}, true}
		if len(rest) > 5 && rest[4:6] == "->" {return {kind = .Note, end = i + 6}, true}
		t, ok = upto(src, i + 4, "-->")
		if k := html_find(src[:t.end if ok else len(src)], i + 4, "--!>"); k >= 0 {return {kind = .Note, end = k + 4}, true}
		return
	case '?':
		if len(rest) > 5 && rest[:5] == "<?xml" && html_ws(rest[5]) {return upto(src, i, "?>")}
		// A program that a server runs. What it writes can be text.
		t, ok = upto(src, i, "?>")
		if !ok {t, ok = upto(src, i, ">")}
		t.kind = .Text
		return
	case '/':
		if !html_letter(src[i + 2]) {return upto(src, i, ">")}
		t, _, ok = html_tag(src, i + 2)
		t.kind = .Close
		if html_in(t.name, HTML_VOID[:]) && !html_is(t.name, "br") {t.kind = .Note}
		return
	}
	self: bool
	t, self = html_tag(src, i + 1) or_return
	t.kind = .Open
	switch {
	case html_in(t.name, HTML_VOID[:]) || self && (drawn || xml):
		t.kind = .Leaf
	case !drawn && html_in(t.name, HTML_RAW[:]):
		t.kind = .Leaf
		t.end, ok = html_raw_end(src, t.end, t.name)
		return
	}
	return t, true
}

// The places that decide what an element in them is.
@(private = "file")
Html_Place :: enum u8 {
	Other,
	Root,
	Html,
	Head,
	Table,
	Rows, // tbody, thead, tfoot
	Row,
	Columns,
}

// An open element, while the page is read and while it is written.
@(private = "file")
Html_Frame :: struct {
	name:              string,
	at, el:            int, // its `<`, and its place in the list of elements
	place:             Html_Place,
	drawn, forms:    bool, // in an <svg>; in a <form>
	inline:            bool,
	keep, text, parts: bool, // reading: copied as it is; has text of its own; has a child that is not inline
	seen, done:        bool, // reading the outermost level: something that shows; the page's own element, closed
	last, inline_to:   int, // writing: where the last child ends in the source, and the last inline one, or -1
	inline_out:        int, // ...and that one in the output
	glued:             bool, // the last child was inline
}

@(private = "file")
html_class :: proc(f: ^Html_Frame, t: Html_Item) -> Html_Class {
	if t.kind == .Note || html_in(t.name, HTML_HIDDEN[:]) {return .Hidden}
	n := t.name
	block := false
	switch {
	case f.drawn || t.inline:
	case html_is(n, "noscript"):
		if f.place == .Head {return .Hidden}
	case html_is(n, "html"):
		block = f.place == .Root
	case html_is(n, "head"), html_is(n, "body"):
		block = f.place == .Root || f.place == .Html
	case html_is(n, "caption"), html_is(n, "colgroup"), html_is(n, "tbody"), html_is(n, "thead"), html_is(n, "tfoot"):
		block = f.place == .Table
	case html_is(n, "col"):
		block = f.place == .Table || f.place == .Columns
	case html_is(n, "tr"):
		block = f.place == .Table || f.place == .Rows
	case html_is(n, "td"), html_is(n, "th"):
		block = f.place == .Row
	case html_is(n, "form"):
		block = !f.forms // a browser ignores a form in a form
	case:
		block = html_in(n, HTML_BLOCKS[:])
	}
	return .Block if block else .Inline
}

@(private = "file")
html_frame :: proc(f: ^Html_Frame, t: Html_Item, class: Html_Class, at, el: int) -> (c: Html_Frame) {
	c = {name = t.name, at = at, el = el, forms = f.forms || html_is(t.name, "form"), last = t.end, inline_to = -1}
	c.inline = class == .Inline
	c.keep = class != .Block || t.keep || html_in(t.name, HTML_KEEP[:])
	switch {
	case html_is(t.name, "svg"), html_is(t.name, "math"):
		c.drawn = true
	case f.drawn:
		c.drawn = !html_is(t.name, "foreignobject") && !html_is(t.name, "desc") && !html_is(t.name, "title")
	case class != .Block:
	case html_is(t.name, "html"):
		c.place = .Html
	case html_is(t.name, "head"):
		c.place = .Head
	case html_is(t.name, "table"):
		c.place = .Table
	case html_is(t.name, "tbody"), html_is(t.name, "thead"), html_is(t.name, "tfoot"):
		c.place = .Rows
	case html_is(t.name, "tr"):
		c.place = .Row
	case html_is(t.name, "colgroup"):
		c.place = .Columns
	}
	return
}

// One element that has an end tag, in the order of the text.
@(private = "file")
Html_El :: struct {
	end:    int, // past its end tag
	inside: int, // how many are in it
	keep:   bool, // copied as it is
}

// Look at the whole page before a byte of it is written: where each element ends, and which
// of them can be laid out.
@(private = "file")
html_look :: proc(src: []u8, els: ^[dynamic]Html_El, xml: bool, mem: ^Format_Mem) -> (err: Xml_Error, at: int) {
	stack := make([dynamic]Html_Frame, els.allocator)
	defer delete(stack)
	append(&stack, Html_Frame{el = -1, place = .Root})
	any := false
	for i := 0; i < len(src); {
		if mem.failed {return .No_Memory, i}
		f := &stack[len(stack) - 1]
		t, ok := html_item(src, i, f.drawn, xml)
		if !ok {return .Unterminated, i}
		any |= t.kind != .Space
		switch t.kind {
		case .Space, .Note:
		case .Text:
			// Outside every element there is nothing to copy whole. In <head> and around <body>
			// a browser moves it into the page.
			if f.place == .Root {return .Stray_Text, i}
			if f.place == .Html || f.place == .Head {return .Changes_Meaning, i}
			f.text = true
		case .Leaf, .Open:
			class := html_class(f, t)
			if class != .Hidden {
				page := html_is(t.name, "html") || html_is(t.name, "head") || html_is(t.name, "body")
				#partial switch f.place {
				case .Head:
					return .Changes_Meaning, i
				case .Html:
					if !page || f.done {return .Changes_Meaning, i}
				case .Root:
					if f.done || page && f.seen {return .Changes_Meaning, i}
					f.seen |= !html_is(t.name, "head")
				}
				f.parts |= class == .Block
			} else {
				f.parts = true
			}
			if t.kind == .Open {
				if len(stack) > XML_MAX_DEPTH {return .Too_Deep, i}
				append(els, Html_El{})
				append(&stack, html_frame(f, t, class, i, len(els) - 1))
			}
		case .Close:
			if !html_same_name(f.name, t.name) {
				k := len(stack) - 1
				for k > 0 && !html_same_name(stack[k].name, t.name) {k -= 1}
				if k == 0 {return .Unbalanced, i}
				// An inline element that ends around an open <p> goes on inside it.
				free := !stack[k].inline || html_is(t.name, "select")
				for len(stack) - 1 > k {
					f = &stack[len(stack) - 1]
					if !free || !html_in(f.name, HTML_OPTIONAL[:]) {return .Not_Closed, f.at}
					els[f.el] = {end = i, inside = len(els) - 1 - f.el, keep = true}
					pop(&stack)
				}
				f = &stack[k]
				f.keep = true
			}
			els[f.el] = {end = t.end, inside = len(els) - 1 - f.el, keep = f.keep || f.text || !f.parts}
			last := pop(&stack)
			if html_is(last.name, "html") || html_is(last.name, "body") {stack[len(stack) - 1].done = true}
		}
		i = t.end
	}
	if mem.failed {return .No_Memory, len(src)}
	if len(stack) > 1 {return .Not_Closed, stack[len(stack) - 1].at}
	return .None if any else .Empty, 0
}

@(private = "file")
html_same_name :: proc(a, b: string) -> bool {
	if len(a) != len(b) || a == "" {return false}
	for i in 0 ..< len(a) {
		x, y := a[i], b[i]
		if x >= 'A' && x <= 'Z' {x += 32}
		if y >= 'A' && y <= 'Z' {y += 32}
		if x != y {return false}
	}
	return true
}

// Reformat HTML. Same contract as xml_format: the same errors, the same `at`, and the caller
// owns `out`.
@(optimization_mode = "favor_size")
html_format :: proc(src: []u8, indent: int, allocator := context.allocator, max_out := FORMAT_OUT_MAX) -> (out: []u8, err: Xml_Error, at: int) {
	mem := Format_Mem{inner = allocator}
	head := 0
	for head < len(src) && html_ws(src[head]) {head += 1}
	xml := len(src) - head > 5 && string(src[head:head + 5]) == "<?xml"
	els := make([dynamic]Html_El, format_mem_allocator(&mem))
	defer delete(els)
	if err, at = html_look(src, &els, xml, &mem); err != .None {return}

	buf := make([dynamic]u8, 0, len(src) + len(src) / 3 + 64, format_mem_allocator(&mem))
	stack := make([dynamic]Html_Frame, format_mem_allocator(&mem))
	defer delete(stack)
	append(&stack, Html_Frame{el = -1, place = .Root, inline_to = -1})
	line :: proc(buf: ^[dynamic]u8, n: int) {
		if len(buf) > 0 {append(buf, '\n')}
		for _ in 0 ..< n {append(buf, ' ')}
	}
	el := 0
	for i := 0; i < len(src); {
		if s := format_stop(&mem, len(buf), max_out); s != .None {
			delete(buf)
			return nil, .Output_Too_Large if s == .Too_Large else .No_Memory, i
		}
		level := (len(stack) - 1) * indent
		f := &stack[len(stack) - 1]
		t, _ := html_item(src, i, false, xml)
		switch t.kind {
		case .Space, .Text: // no text: html_look
			i = t.end
			continue
		case .Close:
			if !(f.glued && f.last == i) {line(&buf, level - indent)}
			append(&buf, ..src[i:t.end])
			pop(&stack)
			i = t.end
			continue
		case .Note, .Leaf, .Open:
		}
		class := html_class(f, t)
		end := t.end
		opens := false
		if t.kind == .Open {
			opens = !els[el].keep
			if !opens {
				end = els[el].end
				el += els[el].inside
			}
			el += 1
		}
		if class == .Inline && f.inline_to >= 0 {
			// Beside another inline element: all from there to here is as it was.
			resize(&buf, f.inline_out)
			append(&buf, ..src[f.inline_to:end])
		} else {
			// With no space after the start tag of its parent it gets none.
			if !(class == .Inline && f.el >= 0 && f.last == i && !f.seen) {line(&buf, level)}
			append(&buf, ..src[i:end])
		}
		f.seen, f.glued, f.last = true, class == .Inline, end
		switch class {
		case .Inline:
			f.inline_to, f.inline_out = end, len(buf)
		case .Block:
			f.inline_to = -1
		case .Hidden:
		}
		if opens {append(&stack, html_frame(f, t, class, i, 0))}
		i = end
	}
	append(&buf, '\n')
	if s := format_stop(&mem, len(buf), max_out); s != .None {
		delete(buf)
		return nil, .Output_Too_Large if s == .Too_Large else .No_Memory, 0
	}
	// THE BACKSTOP (xml_format has the same): read both texts again, with the reader's own
	// tokenizer, and refuse unless they show the same.
	context.allocator = allocator
	if same, ok := html_same(src, buf[:]); !same {
		delete(buf)
		return nil, .Changes_Meaning if ok else .No_Memory, 0
	}
	return buf[:], .None, 0
}

// Do both texts show the same in a browser with no style sheet? They may differ in spaces
// only, and only in spaces that do not show.
html_same :: proc(a, b: []u8) -> (same: bool, ok: bool) #optional_ok {
	i, j := 0, 0
	for {
		for i < len(a) && html_ws(a[i]) {i += 1}
		for j < len(b) && html_ws(b[j]) {j += 1}
		if i == len(a) || j == len(b) {break}
		if a[i] != b[j] {return false, true}
		i += 1
		j += 1
	}
	if i < len(a) || j < len(b) {return false, true}
	mem := Format_Mem{inner = context.allocator}
	context.allocator = format_mem_allocator(&mem)
	x := html_shown(a, &mem)
	y := html_shown(b, &mem)
	return x == y && !mem.failed, !mem.failed
}

// What shows, as a number: the text with each run of spaces as one, none at the edge of a
// block, and the tags between.
@(private = "file")
html_shown :: proc(src: []u8, mem: ^Format_Mem) -> (sum: [2]u64) {
	sum = {0xcbf29ce484222325, 0x9e3779b97f4a7c15}
	put :: #force_inline proc(sum: ^[2]u64, c: u8) {
		sum[0] = (sum[0] ~ u64(c)) * 0x100000001b3
		sum[1] = (sum[1] + u64(c) + 1) * 0xff51afd7ed558ccd
		sum[1] ~= sum[1] >> 29
	}
	tz := new(Html_Tokenizer)
	if tz == nil {return}
	defer {
		html_tokenizer_destroy(tz)
		free(tz)
	}
	b := src
	html_tokenizer_init(tz, html_source_bytes(&b), len(src), nil)
	space, edge, title := false, true, false
	pre := 0
	for !mem.failed && html_next(tz) {
		tok := &tz.tok
		if tok.kind == .Text {
			for c in transmute([]u8)tok.text {
				if title { // not in the page
					put(&sum, c)
					continue
				}
				if pre == 0 && html_ws(c) {
					space = true
					continue
				}
				if space && !edge {put(&sum, ' ')}
				space, edge = false, false
				put(&sum, c)
			}
			continue
		}
		name := tok.name
		title = name == "title" && tok.kind == .Start
		if !html_in(name, HTML_HIDDEN[:]) {
			block := html_in(name, HTML_BLOCKS[:])
			for n in ([]string{"html", "head", "body", "caption", "colgroup", "col", "tbody", "thead", "tfoot", "tr", "td", "th"}) {block |= name == n}
			if !block && space && !edge {put(&sum, ' ')}
			if !block && html_in(name, HTML_VOID[:]) {edge = name == "br"}
			space = false
			if block {edge = true}
		}
		if name == "pre" || name == "listing" || name == "xmp" {pre = max(pre + (1 if tok.kind == .Start else -1), 0)}
		put(&sum, 1 if tok.kind == .Start else 2)
		for c in transmute([]u8)name {put(&sum, c)}
	}
	return
}
