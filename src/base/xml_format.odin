// Layer: base — reformatting minified XML into readable XML.
//
// THIS ONE IS DIFFERENT FROM THE OTHER TWO, and the difference is the whole
// design. json_format and css_format can insert whitespace anywhere, because
// whitespace is never significant in either language. **In XML it can be**:
// `<name>Ada Lovelace</name>` and a re-indented version of it are not the same
// document, and no attribute in the file has to say so.
//
// So the rule here is narrower and it is the only one that cannot corrupt content:
//
//   * an element whose content is ONLY other elements, comments and whitespace is
//     laid out -- each child on its own line, indented;
//   * an element containing ANY non-whitespace text is copied BYTE FOR BYTE, from
//     its `<` to the `>` of its closing tag, and nothing inside it is touched.
//
// That second rule covers mixed content (`<p>Hello <b>world</b>!</p>`) as a whole
// subtree rather than trying to decide which of its spaces matter, because that
// decision cannot be made from the bytes.
//
// The alternative -- reflow everything and honor `xml:space="preserve"` -- was
// considered and rejected with the owner: almost no real document sets that attribute,
// so it amounts to rewriting significant whitespace in most files and calling it
// formatting. A hardcoded list of "text-ish" element names (pre, textarea) works
// for HTML and guesses wrong on every other vocabulary, where the elements that
// matter have names nobody here has heard of.
//
// The cost is honest and worth stating: a minified document that is mostly text
// comes back barely changed. A minified document that is mostly STRUCTURE -- which
// is what people are staring at when they ask for this -- becomes readable.
package base

XML_MAX_DEPTH :: 256

Xml_Error :: enum {
	None,
	Unterminated, // a tag, comment or CDATA that never closes
	Unbalanced, // a close tag that does not match the open one
	Too_Deep,
	Truncated, // ended with elements still open
	Empty,
	Stray_Text, // non-whitespace text outside the root element
	Changes_Meaning, // the result would not re-parse to the same document (xml_same)
	Output_Too_Large, // the result would pass the limit (format_mem.odin)
	No_Memory,
}

// One token of XML, as far as this formatter cares.
@(private = "file")
Xml_Kind :: enum {
	Open, // <a ...>
	Close, // </a>
	Self, // <a ... />
	Decl, // <?xml ...?>  <!DOCTYPE ...>
	Comment, // <!-- ... -->
	Cdata, // <![CDATA[ ... ]]>
	Text,
}

// The token starting at `i`, or ok=false if it is unterminated. `end` is one past
// it. `name` is the element name for Open/Close/Self and empty otherwise.
@(private = "file")
xml_token :: proc(src: []u8, i: int) -> (kind: Xml_Kind, end: int, name: string, ok: bool) {
	if i >= len(src) {return .Text, i, "", false}
	if src[i] != '<' {
		j := i
		for j < len(src) && src[j] != '<' {j += 1}
		return .Text, j, "", true
	}
	// <!-- comment -->
	if has_at(src, i, "<!--") {
		j := i + 4
		for j + 2 < len(src) && !(src[j] == '-' && src[j + 1] == '-' && src[j + 2] == '>') {j += 1}
		if j + 2 >= len(src) {return .Comment, i, "", false}
		return .Comment, j + 3, "", true
	}
	// <![CDATA[ ... ]]>  -- its contents are text by definition and never touched.
	if has_at(src, i, "<![CDATA[") {
		j := i + 9
		for j + 2 < len(src) && !(src[j] == ']' && src[j + 1] == ']' && src[j + 2] == '>') {j += 1}
		if j + 2 >= len(src) {return .Cdata, i, "", false}
		return .Cdata, j + 3, "", true
	}
	// A processing instruction ends at `?>`, not at the first `>` (05-03):
	// `<?php echo "a>b"; ?>` was cut at `a>` and the rest dropped as text.
	if i + 1 < len(src) && src[i + 1] == '?' {
		j := i + 2
		for j + 1 < len(src) && !(src[j] == '?' && src[j + 1] == '>') {j += 1}
		if j + 1 >= len(src) {return .Decl, i, "", false}
		return .Decl, j + 2, "", true
	}
	// `<!DOCTYPE ...>` and friends end at the first `>` OUTSIDE quotes and
	// outside an internal subset `[...]` (05-03: an Illustrator SVG's
	// `<!DOCTYPE svg ... [ <!ENTITY ...> ]>` lost its `]>`).
	if i + 1 < len(src) && src[i + 1] == '!' {
		j := i + 2
		brk := 0
		for j < len(src) {
			c := src[j]
			if c == '"' || c == '\'' {
				j += 1
				for j < len(src) && src[j] != c {j += 1}
				if j >= len(src) {break}
			} else if c == '[' {
				brk += 1
			} else if c == ']' && brk > 0 {
				brk -= 1
			} else if c == '>' && brk == 0 {
				break
			}
			j += 1
		}
		if j >= len(src) {return .Decl, i, "", false}
		return .Decl, j + 1, "", true
	}
	closing := i + 1 < len(src) && src[i + 1] == '/'
	// Scan to the '>', skipping quoted attribute values -- an attribute may
	// contain a '>' and a tag that stopped at it would cut the element in half.
	j := i + 1
	for j < len(src) && src[j] != '>' {
		if src[j] == '"' || src[j] == '\'' {
			q := src[j]
			j += 1
			for j < len(src) && src[j] != q {j += 1}
		}
		j += 1
	}
	if j >= len(src) {return .Open, i, "", false}
	self := j > i && src[j - 1] == '/'
	ns := i + 2 if closing else i + 1
	ne := ns
	for ne < len(src) && ne < j && !is_xml_name_end(src[ne]) {ne += 1}
	nm := string(src[ns:ne])
	if closing {return .Close, j + 1, nm, true}
	if self {return .Self, j + 1, nm, true}
	return .Open, j + 1, nm, true
}

@(private = "file")
has_at :: proc(src: []u8, i: int, s: string) -> bool {
	if i + len(s) > len(src) {return false}
	return string(src[i:i + len(s)]) == s
}

@(private = "file")
is_xml_name_end :: proc(b: u8) -> bool {
	return b == ' ' || b == '\t' || b == '\r' || b == '\n' || b == '>' || b == '/'
}

@(private = "file")
is_ws_only :: proc(s: string) -> bool {
	for i in 0 ..< len(s) {
		switch s[i] {
		case ' ', '\t', '\r', '\n':
		case:
			return false
		}
	}
	return true
}

// Does the element opening at `i` have non-whitespace text in its OWN content --
// the level directly inside it -- and where does it end?
//
// IMMEDIATE LEVEL, not the whole subtree, and the distinction is the difference
// between a safe rule and a useless one. Laying an element out inserts whitespace
// **into that element's content and nowhere else**. So the only text that can be
// corrupted by laying out `<a>` is text that is directly inside `<a>`; text three
// levels down is inside some descendant, and that descendant is protected by this
// same question being asked about it in turn.
//
// A first version asked about the whole subtree and was over-conservative to the
// point of doing nothing: one `<name>Ada</name>` anywhere made the entire document
// verbatim, which is every real document.
//
// `<p>Hello <b>x</b>!</p>` is the case that matters: the text and the `<b>` are
// siblings, so laying the `<p>` out would move "Hello" onto its own line and
// change what the document says. That is caught here, at `<p>`, and the whole
// subtree goes out verbatim.
// `has_text` is really "must go out verbatim". In HTML mode it also becomes true
// when an element directly inside this one is INLINE, because laying this element
// out would insert a line break beside that child and HTML renders it as a space.
// See html_format.odin for why the two cases share one answer.
@(private = "file")
xml_elem_extent :: proc(src: []u8, i: int, html := false) -> (end: int, has_text: bool, err: Xml_Error) {
	kind, e, name, tok_ok := xml_token(src, i)
	if !tok_ok {return i, false, .Unterminated}
	if kind != .Open {return e, false, .None}
	// An element that is ITSELF inline (or is `pre`/`textarea`) is verbatim
	// whatever it contains -- the break would land beside it, or inside something
	// whose own whitespace is significant.
	if html && html_is_inline(name) {has_text = true}
	depth := 1
	p := e
	// Has the element any child MARKUP? One with none -- `<a></a>`, `<sep> </sep>`
	// -- has nothing to lay out, and laying it out anyway put a newline and an
	// indent into its value (05-07: an empty config value became "\n  ").
	has_child := false
	for p < len(src) {
		k, ne, nm, k_ok := xml_token(src, p)
		if !k_ok {return p, has_text, .Unterminated}
		#partial switch k {
		case .Open:
			if html && depth == 1 && html_is_inline(nm) {has_text = true}
			if depth == 1 {has_child = true}
			depth += 1
		case .Self:
			// A self-closing inline child (`<br/>`, `<img/>`) is just as much a
			// break site as a paired one; the .Open case above never sees it.
			if html && depth == 1 && html_is_inline(nm) {has_text = true}
			if depth == 1 {has_child = true}
		case .Comment, .Decl:
			if depth == 1 {has_child = true}
		case .Close:
			depth -= 1
			if depth == 0 {
				if nm != name {return ne, has_text, .Unbalanced}
				return ne, has_text || !has_child, .None
			}
		case .Text:
			if depth == 1 && !is_ws_only(string(src[p:ne])) {has_text = true}
		case .Cdata:
			if depth == 1 {has_text = true} // CDATA is text by definition
		}
		p = ne
	}
	return p, has_text, .Truncated // ran out with the element still open
}

@(optimization_mode = "favor_size")
xml_format :: proc(src: []u8, indent: int, allocator := context.allocator, max_out := FORMAT_OUT_MAX) -> (out: []u8, err: Xml_Error, at: int) {
	return xml_format_impl(src, indent, false, allocator, max_out)
}

// The shared body. `html` adds the inline rule and changes nothing else -- one
// formatter with one extra predicate, rather than a second copy of the tokenizer
// that would drift from this one.
xml_format_impl :: proc(src: []u8, indent: int, html: bool, allocator := context.allocator, max_out := FORMAT_OUT_MAX) -> (out: []u8, err: Xml_Error, at: int) {
	mem := Format_Mem{inner = allocator}
	buf := make([dynamic]u8, 0, len(src) + len(src) / 3 + 64, format_mem_allocator(&mem))
	depth := 0
	wrote := false

	nl_pad :: proc(buf: ^[dynamic]u8, wrote: ^bool, depth, indent: int) {
		if wrote^ {append(buf, '\n')}
		for _ in 0 ..< depth * indent {append(buf, ' ')}
		wrote^ = true
	}

	i := 0
	for i < len(src) {
		// The limit and a failed allocation, before every token (format_mem.odin).
		if s := format_stop(&mem, len(buf), max_out); s != .None {
			delete(buf)
			return nil, .Output_Too_Large if s == .Too_Large else .No_Memory, i
		}
		kind, e, name, ok := xml_token(src, i)
		if !ok {
			delete(buf)
			return nil, .Unterminated, i
		}
		switch kind {
		case .Text:
			// Text between elements at a laid-out level is whitespace by
			// construction -- an element with real text was copied whole by the
			// .Open branch and never reaches here -- so it is dropped, which is
			// exactly the indentation this procedure is replacing.
			//
			// EXCEPT outside the root, where nothing copied it whole: `hello
			// <b>x</b>` lost "hello". Refuse rather than drop it.
			if depth == 0 && !is_ws_only(string(src[i:e])) {
				delete(buf)
				return nil, .Stray_Text, i
			}
			i = e
			continue
		case .Decl, .Comment, .Cdata:
			nl_pad(&buf, &wrote, depth, indent)
			append(&buf, ..src[i:e])
			i = e
			continue
		case .Self:
			nl_pad(&buf, &wrote, depth, indent)
			append(&buf, ..src[i:e])
			i = e
			continue
		case .Close:
			if depth == 0 {
				delete(buf)
				return nil, .Unbalanced, i
			}
			depth -= 1
			nl_pad(&buf, &wrote, depth, indent)
			append(&buf, ..src[i:e])
			i = e
			continue
		case .Open:
			if depth >= XML_MAX_DEPTH {
				delete(buf)
				return nil, .Too_Deep, i
			}
			ee, has_text, eerr := xml_elem_extent(src, i, html)
			if eerr != .None {
				// The reason comes FROM the scan rather than being guessed from how
				// far it got -- an unclosed element and a mismatched close tag are
				// different mistakes and the reader is told which.
				delete(buf)
				return nil, eerr, i
			}
			if has_text {
				// VERBATIM, the whole subtree. This is the rule the file exists for.
				nl_pad(&buf, &wrote, depth, indent)
				append(&buf, ..src[i:ee])
				i = ee
				continue
			}
			nl_pad(&buf, &wrote, depth, indent)
			append(&buf, ..src[i:e])
			depth += 1
			i = e
			continue
		}
	}
	if depth != 0 {
		delete(buf)
		return nil, .Truncated, len(src)
	}
	if len(buf) == 0 {
		delete(buf)
		return nil, .Empty, 0
	}
	append(&buf, '\n')
	if s := format_stop(&mem, len(buf), max_out); s != .None {
		delete(buf)
		return nil, .Output_Too_Large if s == .Too_Large else .No_Memory, 0
	}
	// THE BACKSTOP: re-parse the output and the input independently and refuse
	// unless they are the same document (xml_same). 05-03 shipped because nothing
	// checked; every rule above can be wrong and this is what stops it reaching
	// the user's file.
	if same, ok := xml_same(src, buf[:]); !same {
		delete(buf)
		return nil, .Changes_Meaning if ok else .No_Memory, 0
	}
	return buf[:], .None, 0
}

// --- the round-trip check -------------------------------------------------
//
// xml_same parses both texts into events -- start tag, end tag, comment, PI or
// declaration, CDATA, text -- with its own scanner (not xml_token), and compares
// them. Markup is compared byte for byte: the formatter never edits inside a tag.
// Text is compared byte for byte too, with ONE license: a whitespace-only text
// node may differ (or vanish) when its parent also holds markup, which is the
// indentation the formatter exists to change. Whitespace that is an element's
// whole value (`<a> </a>`, `<a></a>`) and any text outside the root are content.
//
// It does not know HTML: in HTML mode whitespace between two INLINE elements
// renders, and this check would let it change. html_format's inline rule is
// what stops that; this is the backstop for everything else.

@(private = "file")
Xml_Ev :: struct {
	kind:   u8, // 'S' start, 'Z' self-closing, 'E' end, 'C' comment, 'P' PI/decl, 'D' CDATA, 'T' text
	text:   string,
	parent: int, // index of the enclosing 'S' event, -1 at document level
}

@(private = "file")
xml_events :: proc(src: []u8, evs: ^[dynamic]Xml_Ev) -> bool {
	stack := make([dynamic]int, evs.allocator)
	find :: proc(src: []u8, from: int, s: string) -> int {
		for j := from; j + len(s) <= len(src); j += 1 {
			if string(src[j:j + len(s)]) == s {return j}
		}
		return -1
	}
	i := 0
	for i < len(src) {
		par := stack[len(stack) - 1] if len(stack) > 0 else -1
		if src[i] != '<' {
			j := i
			for j < len(src) && src[j] != '<' {j += 1}
			append(evs, Xml_Ev{'T', string(src[i:j]), par})
			i = j
			continue
		}
		rest := string(src[i:])
		kind: u8
		end := -1
		switch {
		case len(rest) >= 4 && rest[:4] == "<!--":
			if k := find(src, i + 4, "-->"); k >= 0 {end, kind = k + 3, 'C'}
		case len(rest) >= 9 && rest[:9] == "<![CDATA[":
			if k := find(src, i + 9, "]]>"); k >= 0 {end, kind = k + 3, 'D'}
		case len(rest) >= 2 && rest[:2] == "<?":
			if k := find(src, i + 2, "?>"); k >= 0 {end, kind = k + 2, 'P'}
		case:
			// A tag, or `<!...>` with an internal subset: the first `>` outside
			// quotes and brackets.
			brk := 0
			j := i + 1
			for j < len(src) {
				c := src[j]
				if c == '"' || c == '\'' {
					k := j + 1
					for k < len(src) && src[k] != c {k += 1}
					if k >= len(src) {return false}
					j = k
				} else if c == '[' && rest[1] == '!' {
					brk += 1
				} else if c == ']' && brk > 0 {
					brk -= 1
				} else if c == '>' && brk == 0 {
					end = j + 1
					break
				}
				j += 1
			}
			if end < 0 {return false}
			switch {
			case rest[1] == '!':
				kind = 'P'
			case rest[1] == '/':
				kind = 'E'
			case src[end - 2] == '/':
				kind = 'Z'
			case:
				kind = 'S'
			}
		}
		if end < 0 {return false}
		// An end tag belongs to its element's parent, not to the element: it
		// must not count as markup INSIDE `<a></a>`.
		if kind == 'E' && len(stack) > 0 {
			pop(&stack)
			par = stack[len(stack) - 1] if len(stack) > 0 else -1
		}
		// `parent` indexes this list, so a list that ran out of memory is no answer.
		if n, _ := append(evs, Xml_Ev{kind, string(src[i:end]), par}); n != 1 {return false}
		if kind == 'S' {append(&stack, len(evs) - 1)}
		i = end
	}
	return true
}

@(private = "file")
xml_canon :: proc(src: []u8, sb: ^[dynamic]u8, mem: ^Format_Mem) -> bool {
	evs := make([dynamic]Xml_Ev, format_mem_allocator(mem))
	if !xml_events(src, &evs) || mem.failed {return false}
	// Which parents hold markup (index len(evs) stands for the document).
	marked := make([]bool, len(evs) + 1, format_mem_allocator(mem))
	if mem.failed {return false}
	for e in evs {
		if e.kind != 'T' {marked[e.parent if e.parent >= 0 else len(evs)] = true}
	}
	for e in evs {
		if e.kind == 'T' && is_ws_only(e.text) && marked[e.parent if e.parent >= 0 else len(evs)] {continue}
		append(sb, e.kind)
		append(sb, ..transmute([]u8)e.text)
		append(sb, 0)
	}
	return true
}

// Are `a` and `b` the same XML document, up to indentation between markup?
// `ok` is false when memory ran out, and then they are never "the same" (css_same).
xml_same :: proc(a, b: []u8) -> (same: bool, ok: bool) #optional_ok {
	mem := Format_Mem{inner = context.temp_allocator}
	ca := make([dynamic]u8, format_mem_allocator(&mem))
	cb := make([dynamic]u8, format_mem_allocator(&mem))
	same = xml_canon(a, &ca, &mem) && xml_canon(b, &cb, &mem) && string(ca[:]) == string(cb[:])
	return same && !mem.failed, !mem.failed
}

xml_error_text :: proc(e: Xml_Error) -> string {
	switch e {
	case .None:
		return ""
	case .Unterminated:
		return "this tag or comment does not end"
	case .Unbalanced:
		return "this closing tag does not match the open one"
	case .Too_Deep:
		return "there are too many tags inside each other"
	case .Truncated:
		return "the text ends too soon"
	case .Empty:
		return "there is no text to format"
	case .Stray_Text:
		return "text cannot stand outside the outermost tag"
	case .Changes_Meaning:
		return "formatting would change what it means"
	case .Output_Too_Large:
		return "the result is too large"
	case .No_Memory:
		return "not enough memory"
	}
	return "invalid XML"
}
