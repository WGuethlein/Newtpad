#+build-project-name !product
package base

import "core:testing"

@(private = "file")
xml_ok :: proc(t: ^testing.T, src: string, indent: int, want: string, label: string) {
	out, err, at := xml_format(transmute([]u8)src, indent, context.temp_allocator)
	if err != .None {
		testing.expectf(t, false, "%s: refused with %v at %d", label, err, at)
		return
	}
	testing.expectf(t, string(out) == want, "%s:\n got %q\nwant %q", label, string(out), want)
}

@(test)
test_xml_format_structure :: proc(t: ^testing.T) {
	xml_ok(t, `<a><b/></a>`, 2, "<a>\n  <b/>\n</a>\n", "a structural element is laid out")
	xml_ok(t, `<a><b><c/></b></a>`, 2, "<a>\n  <b>\n    <c/>\n  </b>\n</a>\n", "nesting indents")
	xml_ok(t, `<a><b/><c/></a>`, 4, "<a>\n    <b/>\n    <c/>\n</a>\n", "four-space indent")
	xml_ok(t, `<?xml version="1.0"?><a><b/></a>`, 2, "<?xml version=\"1.0\"?>\n<a>\n  <b/>\n</a>\n", "a declaration gets its own line")
	xml_ok(t, `<a><!-- note --><b/></a>`, 2, "<a>\n  <!-- note -->\n  <b/>\n</a>\n", "a comment is laid out like a child")
}

@(test)
test_xml_format_never_touches_text :: proc(t: ^testing.T) {
	// THE RULE THIS FILE EXISTS FOR. Re-indenting text changes what the document
	// says, so an element containing any is copied byte for byte.
	xml_ok(t, `<a><n>Ada Lovelace</n></a>`, 2, "<a>\n  <n>Ada Lovelace</n>\n</a>\n", "a text element stays on one line")
	// Mixed content, the case that cannot be decided from the bytes: the whole
	// subtree is verbatim, spaces and all.
	xml_ok(t, `<a><p>Hello <b>world</b>!</p></a>`, 2, "<a>\n  <p>Hello <b>world</b>!</p>\n</a>\n", "mixed content is verbatim, as a whole subtree")
	// Text DEEPER DOWN does not freeze its ancestors, and it must not: laying out
	// `<a>` inserts whitespace into `<a>`'s content only, and `<c>`'s text is
	// inside `<c>`, which is protected by the same question asked about it. An
	// earlier version answered for the whole subtree and one `<name>Ada</name>`
	// anywhere made the whole document verbatim -- safe and useless.
	xml_ok(t, `<a><b><c>text</c></b></a>`, 2, "<a>\n  <b>\n    <c>text</c>\n  </b>\n</a>\n", "text deep down does not freeze its ancestors")
	// CDATA is text by definition.
	xml_ok(t, `<a><b><![CDATA[ raw  stuff ]]></b></a>`, 2, "<a>\n  <b><![CDATA[ raw  stuff ]]></b>\n</a>\n", "CDATA is text")
	// A '>' inside an attribute must not cut the tag in half.
	xml_ok(t, `<a><b c="x>y"/></a>`, 2, "<a>\n  <b c=\"x>y\"/>\n</a>\n", "a '>' inside an attribute value is not the tag's end")
}

@(test)
test_xml_format_idempotent :: proc(t: ^testing.T) {
	// Pressing it twice is the same as once -- including for the verbatim
	// branch, which is where a naive implementation drifts (the laid-out newlines
	// become "text" on the second pass and freeze the element).
	src := `<r><a><b/></a><n>Ada</n><p>Hi <b>x</b>!</p></r>`
	once, e1, _ := xml_format(transmute([]u8)src, 2, context.temp_allocator)
	testing.expect(t, e1 == .None)
	twice, e2, _ := xml_format(once, 2, context.temp_allocator)
	testing.expect(t, e2 == .None)
	testing.expectf(t, string(once) == string(twice), "idempotent:\n once %q\ntwice %q", string(once), string(twice))
}

// Audit 2026-12-09, 05-03 / 05-07 and the carried top-level-text item. Each
// output is also re-parsed against its input by xml_same (the formatter's own
// backstop), so a pass here is "formatted AND the same document".
@(test)
test_xml_format_audit_inputs :: proc(t: ^testing.T) {
	svg := "<?xml version=\"1.0\"?><!DOCTYPE svg PUBLIC \"-//W3C//DTD SVG 1.1//EN\" \"http://www.w3.org/Graphics/SVG/1.1/DTD/svg11.dtd\" [ <!ENTITY ns_svg \"http://www.w3.org/2000/svg\"> ]><svg><g/></svg>"
	xml_ok(t, svg, 2, "<?xml version=\"1.0\"?>\n<!DOCTYPE svg PUBLIC \"-//W3C//DTD SVG 1.1//EN\" \"http://www.w3.org/Graphics/SVG/1.1/DTD/svg11.dtd\" [ <!ENTITY ns_svg \"http://www.w3.org/2000/svg\"> ]>\n<svg>\n  <g/>\n</svg>\n", "05-03: a DOCTYPE internal subset keeps its ]>")
	xml_ok(t, `<r><?php echo "a>b"; ?><x/></r>`, 2, "<r>\n  <?php echo \"a>b\"; ?>\n  <x/>\n</r>\n", "05-03: a PI ends at ?>, not at the first >")
	xml_ok(t, `<r><a></a><b/></r>`, 2, "<r>\n  <a></a>\n  <b/>\n</r>\n", "05-07: an empty element stays empty")
	xml_ok(t, `<r><sep> </sep><b/></r>`, 2, "<r>\n  <sep> </sep>\n  <b/>\n</r>\n", "05-07: a whitespace-only value is a value")
	xml_ok(t, `<r><a x="1>2" y='<'/><b>t</b></r>`, 2, "<r>\n  <a x=\"1>2\" y='<'/>\n  <b>t</b>\n</r>\n", "attributes holding > and < are not tag ends")
	xml_ok(t, `<r><c><![CDATA[ a ]]> b <![CDATA[<x>]]></c></r>`, 2, "<r>\n  <c><![CDATA[ a ]]> b <![CDATA[<x>]]></c>\n</r>\n", "CDATA holding markup is text")
	xml_ok(t, `<r><p>Hi <b>x</b> there</p><q/></r>`, 2, "<r>\n  <p>Hi <b>x</b> there</p>\n  <q/>\n</r>\n", "mixed content is verbatim")
	xml_ok(t, `<r><!-- a > b --><s/></r>`, 2, "<r>\n  <!-- a > b -->\n  <s/>\n</r>\n", "a comment holding > is one comment")
	out, err, _ := xml_format(transmute([]u8)string("hello <b>x</b>"), 2, context.temp_allocator)
	testing.expectf(t, err == .Stray_Text && out == nil, "text outside the root is refused, not dropped (got %v, %q)", err, string(out))
}

// The backstop itself, independently of the formatter.
@(test)
test_xml_same :: proc(t: ^testing.T) {
	same :: proc(t: ^testing.T, a, b: string, want: bool, label: string) {
		got := xml_same(transmute([]u8)a, transmute([]u8)b)
		testing.expectf(t, got == want, "%s: xml_same(%q, %q) = %v, want %v", label, a, b, got, want)
	}
	same(t, "<a><b/></a>", "<a>\n  <b/>\n</a>\n", true, "indentation between markup is not content")
	same(t, "<a></a>", "<a>\n</a>", false, "an empty value is not whitespace to add")
	same(t, "<a> </a>", "<a>\n  </a>", false, "a whitespace value is content")
	same(t, "<!DOCTYPE x [ <!ENTITY e \"v\"> ]><x/>", "<!DOCTYPE x [ <!ENTITY e \"v\">\n<x/>", false, "a lost ]> is a different document")
	same(t, "<?php echo \"a>b\"; ?><x/>", "<?php echo \"a>\n<x/>", false, "a cut PI is a different document")
	same(t, "t<a/>", "<a/>", false, "text outside the root is content")
	same(t, "<a>x <b/></a>", "<a>x<b/></a>", false, "a space beside text is content")
}

@(test)
test_xml_format_refuses :: proc(t: ^testing.T) {
	bad :: proc(t: ^testing.T, src: string, want: Xml_Error, label: string) {
		out, err, _ := xml_format(transmute([]u8)src, 2, context.temp_allocator)
		testing.expectf(t, err == want, "%s: got %v, want %v", label, err, want)
		testing.expectf(t, out == nil, "%s: produced no partial output", label)
	}
	bad(t, `<a><b/>`, .Truncated, "an unclosed element")
	bad(t, `<a></b>`, .Unbalanced, "a mismatched closing tag")
	bad(t, `</a>`, .Unbalanced, "a closing tag with nothing open")
	bad(t, `<a`, .Unterminated, "an unterminated tag")
	bad(t, `<!-- oops`, .Unterminated, "an unterminated comment")
	bad(t, ``, .Empty, "empty input, which must not rewrite the file to nothing")
}
