// Layer: base -- the HTML reader's converter: HTML in, a Markdown text (the
// "shadow") plus side tables out. Pure: no platform, no
// program. The Markdown preview then lays the shadow out as it would any note.
//
// ONE PASS, NO TREE, NO RECURSION. Tokens come from html_tokenize.odin (which
// streams the source in 64 KB blocks); this file keeps only:
//
//   - the open elements, an explicit stack capped at HTML_MAX_DEPTH. "Is a <p>,
//     <li>, <dt>, heading open?" is O(1): `top[tag]` is the stack index (+1) of
//     the innermost open element of that tag, and every entry remembers the one
//     below it. That is the spec's `open_count` with the position kept as well,
//     so an unmatched end tag is one array read, never a stack walk (review #10).
//   - the inline state: counters for bold, italic ... code (saturating at 64),
//     and the open link. Formatting tags never go on the stack, so misnesting
//     resolves the way the adoption agency does for a reader.
//   - an EMITTER (Html_Em) per output level: the top level writes the project notes, and
//     each open table (up to 4 deep) has its own, writing its cell buffer.
//   - per table, one cell buffer and a cell index (no allocation per cell), so a
//     table can be written as a GFM pipe table or, when a cell holds a block, as
//     ordinary blocks -- decided at </table>.
//
// WRITING MARKDOWN THE PREVIEW READS BACK EXACTLY. Every text byte that
// base.md_escapable names is written with a backslash; link labels are raw and
// split at `]`; destinations are `nwt:N` tokens into out.res; formatting is
// toggles that always close before a line ends; no line exceeds HTML_MD_LINE
// except fence bodies and data-table rows.
//
// Private markers in cell buffers (the tokenizer turns every source C0 byte
// into U+FFFD, so these never come from the document):
//   0x02  a raw `|` inside a link label or code span (data table: `\|`; layout: `|`)
//   0x03 X 0x04 Y  an image in a cell (data table: X, its alt in italics; layout: Y)
package base

import "core:unicode/utf8"

// The intent stream is test-only: it costs code the release never runs.
HTML_INTENT :: #config(NEWTPAD_TESTS, true)

HTML_MAX_DEPTH :: 512
HTML_MAX_NEST :: 8 // MD_MAX_NEST: lists and quotes render this deep at most
HTML_MAX_TABLES :: 4
HTML_MAX_COLS :: 32 // MD_TABLE_MAX_COLS
HTML_ROW_CAP :: 6000
HTML_MD_LINE :: 2000
HTML_MD_HEADING :: 1000
HTML_MD_LABEL :: 1000
HTML_MD_CODE :: 600 // with its fence of k+1 backticks a span stays under HTML_MD_LINE
HTML_MD_PARA :: 64 * 1024
HTML_INLINE_SAT :: 64
HTML_MAX_ANCHORS :: 100_000
HTML_MAX_RES :: 100_000
HTML_STR_CAP :: 16 * 1024 * 1024
HTML_DATA_CAP :: 32 * 1024 * 1024
// A refused `data:` image's url says which refusal it was: "data:" is not an
// image, HTML_DATA_LARGE is over a cap (8 MB in one src, the tokenizer's cut,
// HTML_DATA_OVER; or HTML_DATA_CAP for the page). The placeholder reads them.
HTML_DATA_LARGE :: "data:large"
HTML_DATA_OVER :: "data:\x01"
HTML_SRC_CAP :: 256 * 1024 * 1024
HTML_OUT_CAP :: 64 * 1024 * 1024
HTML_SMAP_GAP :: 256
HTML_SMAP_MAX :: 262_144 // 2 MB of pairs; past it, only pairs HTML_SMAP_GAP*16 apart

HTML_NOTICE_CAP :: "The rest of this file is not shown here. It is larger than the reader shows. Switch to Write to see all of it."
HTML_NOTICE_PARTIAL :: "Reading the rest of the file…"
HTML_NOTICE_SCRIPTED :: "This page is built by scripts, which Newtpad does not run. Switch to Write to see its source."
HTML_NOTICE_EMPTY :: "This file has no text to show."
HTML_NOTICE_PACKED :: "This page keeps its text inside scripts. Newtpad does not run scripts, so it shows only the page's fallback text."

// A page PACKED into a script: a bundler or a
// "save as one file" tool that writes the page into a script and a loader that
// unpacks it, so a reader with scripts off shows only the fallback ("This page
// requires JavaScript", "Unpacking..."). The shadow then starts with
// HTML_NOTICE_PACKED. It is decided at the end, from counts, never from names
// (SingleFile, for one, writes plain HTML and needs no notice):
//   - the page has a <script>, and at most HTML_PACKED_TEXT bytes of text that
//     are not white space; and
//   - either its scripts hold at least HTML_PACKED_SCRIPT source bytes and 32 times
//     its text (the page is in the script), or at least half of its text is
//     inside <noscript> (the page is the fallback: "You need to enable JavaScript").
// A page with no text at all keeps HTML_NOTICE_SCRIPTED instead.
HTML_PACKED_TEXT :: 1024
HTML_PACKED_SCRIPT :: 16 * 1024

Html_Trunc :: enum u8 {
	None,
	Source_Cap,
	Output_Cap,
	Read_Fault,
}

Html_Res_Kind :: enum u8 {
	Link_Url,
	Link_Path,
	Image_Local,
	Image_Remote,
	Image_Data,
	Image_Refused,
}

Html_Map :: struct {
	src, md: u32,
}

// One link target or image source, named from the shadow as `nwt:N`. An
// Image_Refused keeps its url so the placeholder can say why: a `data:` url with
// no payload is "too large", `http://` is "not secure", the rest are local or UNC.
Html_Res :: struct {
	kind:  Html_Res_Kind,
	url:   string,
	// An Image_Remote's URL as the page wrote it (still percent-encoded): what
	// the fetch asks for. `url` is the decoded form the rules classified;
	// fetching that would send `%2F` as `/` and `%3F` as `?`.
	fetch: string,
	host:  string,
	alt:  string,
	w, h: u16,
	hash: u64,
}

Html_Fence :: struct {
	start, end: u32, // [start, end) in the shadow: opener line to the end of the closer
	info:       string,
}

Html_Intent_Kind :: enum u8 {
	Para,
	Heading,
	Fence,
	Image,
	Rule,
	Table,
	Notice,
}

// Per block, from the HTML events -- not from the Markdown written.
Html_Intent_Block :: struct {
	kind:              Html_Intent_Kind,
	level:             u8, // heading level
	depth:             u8, // list items enclosing it
	quote:             u8, // blockquotes enclosing it
	run_lo, run_hi:    u32, // into intent_runs
	cell:              i32, // while its table is open: the cell it was born in (-1 none)
}

Html_Sty :: enum u8 {
	Bold,
	Ital,
	Strike,
	Under,
	Mark,
	Sub,
	Sup,
	Kbd,
	Code,
	Link,
}
Html_Stys :: bit_set[Html_Sty;u16]

Html_Intent_Run :: struct {
	lo, hi: u32, // its text: intent_text[lo:hi]
	style:  Html_Stys,
}

Html_Out :: struct {
	md:             [dynamic]u8, // the shadow Markdown, UTF-8, LF only
	smap:           [dynamic]Html_Map, // non-decreasing in both fields; smap[0].md == 0
	anchors:        map[string]u32, // id -> shadow offset of its block
	res:            [dynamic]Html_Res, // index = N in `nwt:N`
	fences:         [dynamic]Html_Fence,
	title:          string,
	str_bytes:      int, // resource + anchor strings, against HTML_STR_CAP
	data_bytes:     int, // data: payloads, against HTML_DATA_CAP
	scripted_empty: bool,
	script_packed:  bool, // the shadow starts with HTML_NOTICE_PACKED
	truncated:      Html_Trunc,
	owner:          rawptr, // the real tab; set by the view, never here
	// Test builds only (HTML_INTENT): the oracle the fuzz mode compares against.
	intent:         [dynamic]Html_Intent_Block,
	intent_runs:    [dynamic]Html_Intent_Run,
	intent_text:    [dynamic]u8,
}

// Zero fields take the defaults. `partial` is the first-open prefix: a
// source longer than src_cap ends with "Reading the rest of the file…" and is
// not marked truncated.
Html_Limits :: struct {
	src_cap: int,
	out_cap: int,
	partial: bool,
}

@(optimization_mode = "favor_size")
html_out_destroy :: proc(o: ^Html_Out) {
	dyn_free(&o.md)
	dyn_free(&o.smap)
	for k in o.anchors {str_free(k)}
	delete(o.anchors, loc = HTML_LOC)
	for r in o.res {
		str_free(r.url)
		str_free(r.host)
		str_free(r.alt)
	}
	dyn_free(&o.res)
	for f in o.fences {str_free(f.info)}
	dyn_free(&o.fences)
	str_free(o.title)
	when HTML_INTENT {
		dyn_free(&o.intent)
		dyn_free(&o.intent_runs)
		dyn_free(&o.intent_text)
	}
	o^ = {}
}

// The source offset of the block holding shadow offset `md`.
@(optimization_mode = "favor_size")
html_md_to_src :: proc(o: ^Html_Out, md: int) -> int {
	lo, hi := 0, len(o.smap)
	for lo < hi {
		mid := (lo + hi) / 2
		if int(o.smap[mid].md) <= md {lo = mid + 1} else {hi = mid}
	}
	return 0 if lo == 0 else int(o.smap[lo - 1].src)
}

// The shadow offset of the block holding source offset `src`: the last pair at
// or before it, and among pairs with that same src the FIRST, so a block's own
// pair round-trips to itself.
@(optimization_mode = "favor_size")
html_src_to_md :: proc(o: ^Html_Out, src: int) -> int {
	lo, hi := 0, len(o.smap)
	for lo < hi {
		mid := (lo + hi) / 2
		if int(o.smap[mid].src) <= src {lo = mid + 1} else {hi = mid}
	}
	if lo == 0 {return 0}
	k := lo - 1
	for k > 0 && o.smap[k - 1].src == o.smap[k].src {k -= 1}
	return int(o.smap[k].md)
}

// --- tags -----------------------------------------------------------------------

// Alphabetical, so a binary search over the names gives the tag directly.
Html_Tag :: enum u8 {
	Unknown,
	A,
	Abbr,
	Address,
	Applet,
	Area,
	Article,
	Aside,
	Audio,
	B,
	Base,
	Basefont,
	Bdi,
	Bdo,
	Bgsound,
	Big,
	Blockquote,
	Body,
	Br,
	Button,
	Canvas,
	Caption,
	Center,
	Cite,
	Code,
	Col,
	Colgroup,
	Data,
	Datalist,
	Dd,
	Del,
	Details,
	Dfn,
	Dialog,
	Div,
	Dl,
	Dt,
	Em,
	Embed,
	Fieldset,
	Figcaption,
	Figure,
	Font,
	Footer,
	Form,
	Frame,
	Frameset,
	H1,
	H2,
	H3,
	H4,
	H5,
	H6,
	Head,
	Header,
	Hgroup,
	Hr,
	Html,
	I,
	Iframe,
	Img,
	Input,
	Ins,
	Kbd,
	Keygen,
	Label,
	Legend,
	Li,
	Link,
	Listing,
	Main,
	Mark,
	Math,
	Menu,
	Meta,
	Meter,
	Nav,
	Noembed,
	Noframes,
	Noscript,
	Object,
	Ol,
	Optgroup,
	Option,
	Output,
	P,
	Param,
	Picture,
	Plaintext,
	Pre,
	Progress,
	Q,
	Rb,
	Rp,
	Rt,
	Ruby,
	S,
	Samp,
	Script,
	Search,
	Section,
	Select,
	Small,
	Source,
	Span,
	Strike,
	Strong,
	Style,
	Sub,
	Summary,
	Sup,
	Svg,
	Table,
	Tbody,
	Td,
	Template,
	Textarea,
	Tfoot,
	Th,
	Thead,
	Time,
	Title,
	Tr,
	Track,
	Tt,
	U,
	Ul,
	Var,
	Video,
	Wbr,
	Xmp,
}

// The tag names, packed for size as the entity names are: every name back to
// back (generated from Html_Tag: each member lowercased) and where each starts.
@(rodata, private = "file")
HTML_TAG_TEXT := "aabbraddressappletareaarticleasideaudiobbasebasefontbdibdobgsoundbigblockquotebodybrbutt" +
	"oncanvascaptioncentercitecodecolcolgroupdatadatalistdddeldetailsdfndialogdivdldtemembedf" +
	"ieldsetfigcaptionfigurefontfooterformframeframeseth1h2h3h4h5h6headheaderhgrouphrhtmliifr" +
	"ameimginputinskbdkeygenlabellegendlilinklistingmainmarkmathmenumetameternavnoembednofram" +
	"esnoscriptobjectoloptgroupoptionoutputpparampictureplaintextpreprogressqrbrprtrubyssamps" +
	"criptsearchsectionselectsmallsourcespanstrikestrongstylesubsummarysupsvgtabletbodytdtemp" +
	"latetextareatfootththeadtimetitletrtrackttuulvarvideowbrxmp"

@(rodata, private = "file")
HTML_TAG_OFFS := [len(Html_Tag) + 1]u16 {
	0, 0, 1, 5, 12, 18, 22, 29, 34, 39, 40, 44, 52, 55, 58, 65, 68, 78, 82, 84, 90, 96, 103, 109, 113,
	117, 120, 128, 132, 140, 142, 145, 152, 155, 161, 164, 166, 168, 170, 175, 183, 193, 199, 203,
	209, 213, 218, 226, 228, 230, 232, 234, 236, 238, 242, 248, 254, 256, 260, 261, 267, 270, 275,
	278, 281, 287, 292, 298, 300, 304, 311, 315, 319, 323, 327, 331, 336, 339, 346, 354, 362, 368,
	370, 378, 384, 390, 391, 396, 403, 412, 415, 423, 424, 426, 428, 430, 434, 435, 439, 445, 451,
	458, 464, 469, 475, 479, 485, 491, 496, 499, 506, 509, 512, 517, 522, 524, 532, 540, 545, 547,
	552, 556, 561, 563, 568, 570, 571, 573, 576, 581, 584, 587,
}

// The lowercase name of a tag ("" for Unknown).
@(private)
html_tag_name :: #force_inline proc(t: Html_Tag) -> string {
	return HTML_TAG_TEXT[HTML_TAG_OFFS[int(t)]:HTML_TAG_OFFS[int(t) + 1]]
}

@(optimization_mode = "favor_size")
html_tag_of :: proc(name: string) -> Html_Tag {
	lo, hi := 1, len(Html_Tag)
	for lo < hi {
		mid := (lo + hi) / 2
		cand := html_tag_name(Html_Tag(mid))
		if cand == name {return Html_Tag(mid)}
		if cand < name {lo = mid + 1} else {hi = mid}
	}
	return .Unknown
}

@(private = "file")
Html_Class :: enum u8 {
	Inline, // transparent: the tag is ignored, its text flows
	Format, // an inline counter
	Block, // flushes the paragraph; goes on the stack
	Void, // ignored, never on the stack
	Drop, // the element and its content are skipped
	Raw, // its content is handled by the tokenizer (script, title, ...)
	Special, // handled by name (br, hr, img, input, a, q, tables, lists, ...)
}

@(private = "file")
@(optimization_mode = "favor_size")
tag_class :: proc(t: Html_Tag) -> Html_Class {
	#partial switch t {
	case .B, .Strong, .I, .Em, .Cite, .Dfn, .Var, .S, .Strike, .Del, .U, .Ins, .Mark, .Sub, .Sup, .Kbd, .Code, .Tt, .Samp:
		return .Format
	case .Span, .Font, .Abbr, .Small, .Big, .Time, .Label, .Data, .Bdi, .Bdo, .Ruby, .Rb, .Rt, .Rp, .Output, .Button, .Meter, .Progress, .Noscript, .Object, .Picture:
		return .Inline
	case .Area, .Base, .Basefont, .Bgsound, .Col, .Embed, .Frame, .Keygen, .Link, .Meta, .Param, .Source, .Track, .Wbr:
		return .Void
	case .Template, .Svg, .Math, .Canvas, .Video, .Audio, .Applet, .Frameset, .Dialog, .Select, .Datalist, .Option, .Optgroup, .Colgroup:
		return .Drop
	case .Script, .Style, .Iframe, .Noembed, .Noframes, .Textarea, .Title:
		return .Raw
	case .Br, .Hr, .Img, .Input, .A, .Q, .Table, .Caption, .Tr, .Td, .Th, .Thead, .Tbody, .Tfoot, .Ul, .Ol, .Menu, .Li, .Dl, .Dt, .Dd, .Blockquote, .Pre, .Xmp, .Listing, .Plaintext, .P, .H1, .H2, .H3, .H4, .H5, .H6:
		return .Special
	}
	return .Block
}

// Tags whose presence in a table cell makes the table a layout table.
@(private = "file")
@(optimization_mode = "favor_size")
tag_is_cell_block :: proc(t: Html_Tag) -> bool {
	#partial switch t {
	case .P, .H1, .H2, .H3, .H4, .H5, .H6, .Ul, .Ol, .Menu, .Li, .Dl, .Dt, .Dd, .Blockquote, .Pre, .Xmp, .Listing, .Plaintext, .Hr, .Table:
		return true
	}
	return false
}

// --- the converter's state ---------------------------------------------------------

@(private = "file")
Html_Open :: struct {
	tag:       Html_Tag,
	cont:      bool, // pushed a container onto the emitter
	bold:      bool, // a <dt>: added one to the bold counter
	implied:   bool, // an implied list for a stray <li>
	prev:      i32, // top[tag] before this entry (+1 encoding)
	prev_list: i32, // list_top before this entry (lists only)
	num:       i32, // a list's next item number
	ordered:   bool,
}

@(private = "file")
Html_Inl :: struct {
	bold, ital, strike, under, mark, sub, sup, kbd, code, q: u8,
	link:                                                     i32, // -1 none, >= 0 res index, -2 fragment
	frag:                                                     string, // the fragment of a -2 link (owned by conv.frags)
	fallback:                                                 string, // label for an image-only link
	link_wrote:                                               bool, // some piece of this link was written
}

@(private = "file")
Html_Cont :: struct {
	quote:  bool,
	first:  bool, // an item whose marker is not written yet
	fresh:  bool, // opened since the emitter's last block
	width:  u8, // an item's continuation indent
	mlen:   u8,
	marker: [16]u8,
}

@(private = "file")
Html_Blk :: enum u8 {
	None,
	Para,
	Heading,
	Raw,
}

@(private = "file")
Html_Em :: struct {
	buf:          ^[dynamic]u8,
	link_end:     int, // len(buf) just after a link was written (two links that touch)
	tbl:          ^Html_Table, // nil at the top level
	cont:         [HTML_MAX_NEST]Html_Cont,
	ncont:        int,
	base_depth:   int, // containers of the levels around this one (for the cap)
	blk:          Html_Blk,
	pend_heading: int, // an open <hN>: the next block is a heading of this level
	blk_start:    int,
	blk_len:      int,
	line_start:   int,
	line_open:    bool,
	line_content: bool,
	has_blocks:   bool,
	space:        bool, // a collapsed space is pending
	w:            Html_Stys, // toggles open in the shadow
	last_code:    bool, // the last piece was a code span (two would merge)
	label_space:  bool, // a space came before the open label's first byte
	marker_line:  bool, // the open line holds a list item's marker
	after_br:     bool, // the last piece was <br>: a following space is dropped
	label:        [dynamic]u8,
	code:         [dynamic]u8,
}

@(private = "file")
Html_Cell_Flag :: enum u8 {
	Th,
	Caption,
	Foster,
}

@(private = "file")
Html_Cell :: struct {
	start, len: u32,
	row:        i32, // -1: caption or fostered content
	src:        u32,
	flags:      bit_set[Html_Cell_Flag],
	align:      u8, // 0 none, 1 left, 2 center, 3 right
}

@(private = "file")
Html_Row :: struct {
	src:   u32,
	first: u32, // index of its first cell (its cells lie in cells[first:], in order)
	count: u32,
	head:  bool,
	all_th: bool,
}

@(private = "file")
Html_Mark_Kind :: enum u8 {
	Pair,
	Anchor,
	Fence,
}

@(private = "file")
Html_Mark :: struct {
	kind:     Html_Mark_Kind,
	off, end: u32,
	src:      u32,
	s:        string,
}

@(private = "file")
Html_Table :: struct {
	loose:      int, // blocks begun outside every cell and not ended: ignored, but for the gap at their end
	buf:        [dynamic]u8,
	cells:      [dynamic]Html_Cell,
	rows:       [dynamic]Html_Row,
	marks:      [dynamic]Html_Mark,
	em:         Html_Em,
	saved:      Html_Inl,
	in_cell:    bool,
	row_open:   bool,
	in_thead:   bool,
	has_block:  bool,
	src:        int,
	stack_base: int, // +1 index of the <table> entry
	intent_lo:  int, // test builds: len(out.intent) at <table>
}

// One lifted table: its pipe rows in lift_buf[lo:hi], its ids in lift_ids[ids_lo:ids_hi].
@(private = "file")
Html_Lift :: struct {
	lo, hi, ids_lo, ids_hi: int,
	intent:                 Html_Intent_Block, // test builds: its Table block
}

@(private = "file")
Html_Conv :: struct {
	out:         ^Html_Out,
	lim:         Html_Limits,
	tz:          Html_Tokenizer,
	stack:       [HTML_MAX_DEPTH]Html_Open,
	depth:       int,
	overflow:    int,
	top:         [256]i32, // +1 index of the innermost open element of each tag (by u8: no bounds check)
	list_top:    i32,
	inl:         Html_Inl,
	em:          Html_Em, // the top level
	tables:      [HTML_MAX_TABLES]Html_Table,
	tdepth:      int,
	flat:        int, // tables past HTML_MAX_TABLES, flattened to text
	drop_tag:    Html_Tag,
	drop_nest:   int,
	pre:         bool,
	pre_buf:     [dynamic]u8,
	pre_info:    [32]u8,
	pre_ilen:    int,
	in_title:    bool,
	title:       [dynamic]u8,
	title_done:  bool,
	saw_script:  bool,
	// A page packed into a script: what the decision
	// at the end reads. Bytes, not elements, so one 2 MB bundle counts as such.
	script_at:   int, // +1: the source offset of the open <script>'s `<` (0 none)
	script_len:  int, // source bytes inside <script> elements, tags included
	noscript:    int, // open <noscript> elements
	ns_text:     int, // non-space text bytes inside <noscript>
	text_len:    int, // non-space text bytes of the page (the title not counted)
	// Data tables inside a list item or a quote, written after the outermost one
	// closes (table_finish, lift_flush): their rows, the ids their cells held.
	lifts:       [dynamic]Html_Lift,
	lift_buf:    [dynamic]u8,
	lift_ids:    [dynamic]string,
	first:       int, // 0 none yet, 1 the first top-level block is open, 2 past it
	first_head:  bool,
	first_text:  [dynamic]u8,
	pending:     [dynamic]string, // ids waiting for the next block
	frags:       [dynamic]string, // fragment strings of `#id` links
	scratch:     [dynamic]u8,
	scratch2:    [dynamic]u8,
	scratch3:    [dynamic]u8, // a URL's lowercased host
	flushbuf:    [dynamic]u8, // a link label being written
	flushcode:   [dynamic]u8, // a code span being written (its own: a label's flush can flush a code span)
	skip_text:   bool, // inside a <title> that is not the page title
	pre_any:     bool, // some text reached this <pre> (for the first-LF rule)
	src:         int, // the current token's source offset
	blk_src:     int, // +1: the `<` of the block tag whose block has not opened yet (0 none)
	stopped:     bool,
	// intent stream bookkeeping (test builds)
	intent_open: bool,
	quote_depth: int,
	item_depth:  int,
}

// --- small helpers ---------------------------------------------------------------

@(private = "file")
is_space :: #force_inline proc(c: u8) -> bool {return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f'}

@(private = "file")
put :: #force_inline proc(b: ^[dynamic]u8, s: string) {buf_str(b, s)}

@(private = "file")
@(optimization_mode = "favor_size")
put_esc :: proc(b: ^[dynamic]u8, s: string) {
	// Runs between escapes go in whole: one call per run, not one per byte.
	i := 0
	for j in 0 ..< len(s) {
		if md_escapable(s[j]) {
			buf_str(b, s[i:j])
			buf_byte(b, '\\')
			i = j
		}
	}
	buf_str(b, s[i:])
}

@(private = "file")
@(optimization_mode = "favor_size")
esc_len :: proc(s: string) -> int {
	n := len(s)
	for c in transmute([]u8)s {if md_escapable(c) {n += 1}}
	return n
}

@(private = "file")
@(optimization_mode = "favor_size")
itoa :: proc(dst: []u8, v: int) -> int {
	d: [20]u8
	i := len(d)
	v := max(v, 0)
	for {
		i -= 1
		d[i] = u8('0' + v % 10)
		v /= 10
		if v == 0 {break}
	}
	return copy(dst, d[i:])
}

@(private = "file")
@(optimization_mode = "favor_size")
put_int :: proc(b: ^[dynamic]u8, v: int) {
	d: [20]u8
	buf_str(b, string(d[:itoa(d[:], v)]))
}

// The longest prefix of s no longer than n bytes that ends on a UTF-8 boundary.
@(private = "file")
@(optimization_mode = "favor_size")
utf8_cut :: proc(s: string, n: int) -> int {
	if n >= len(s) {return len(s)}
	k := n
	for k > 0 && s[k] & 0xC0 == 0x80 {k -= 1}
	return k
}

@(private = "file")
@(optimization_mode = "favor_size")
fnv64 :: proc(h: u64, s: string) -> u64 {
	h := h
	for c in transmute([]u8)s {
		h ~= u64(c)
		h *= 0x100000001b3
	}
	return h
}

@(private = "file")
@(optimization_mode = "favor_size")
clone :: proc(c: ^Html_Conv, s: string) -> string {
	if len(s) == 0 {return ""}
	b := make([]u8, len(s), loc = HTML_LOC)
	copy(b, s)
	return string(b)
}

@(private = "file")
@(optimization_mode = "favor_size")
want_style :: proc(c: ^Html_Conv) -> (w: Html_Stys) {
	i := &c.inl
	if i.bold > 0 {w += {.Bold}}
	if i.ital > 0 {w += {.Ital}}
	if i.strike > 0 {w += {.Strike}}
	if i.under > 0 {w += {.Under}}
	if i.mark > 0 {w += {.Mark}}
	if i.sub > 0 {w += {.Sub}}
	if i.sup > 0 {w += {.Sup}}
	if i.kbd > 0 {w += {.Kbd}}
	return
}

@(rodata, private = "file")
STY_OPEN := [Html_Sty]string {
	.Bold   = "**",
	.Ital   = "*",
	.Strike = "~~",
	.Under  = "<u>",
	.Mark   = "<mark>",
	.Sub    = "<sub>",
	.Sup    = "<sup>",
	.Kbd    = "<kbd>",
	.Code   = "",
	.Link   = "",
}
@(rodata, private = "file")
STY_CLOSE := [Html_Sty]string {
	.Bold   = "**",
	.Ital   = "*",
	.Strike = "~~",
	.Under  = "</u>",
	.Mark   = "</mark>",
	.Sub    = "</sub>",
	.Sup    = "</sup>",
	.Kbd    = "</kbd>",
	.Code   = "",
	.Link   = "",
}

// --- the emitter: lines, prefixes, blocks ----------------------------------------------

@(private = "file")
em_line_len :: #force_inline proc(em: ^Html_Em) -> int {return len(em.buf) - em.line_start}

@(private = "file")
@(optimization_mode = "favor_size")
em_open_line :: proc(em: ^Html_Em) {
	em.line_start = len(em.buf)
	em.marker_line = false
	for k in 0 ..< em.ncont {
		ct := &em.cont[k]
		// Two markers on one line (`- - ` is a rule to the preview), or a quote
		// after an item's marker (`- [ ] > q` is text, and `1. > q` draws the
		// quote with no `1.`): the line ends at the first marker and the rest go
		// on the next.
		if em.marker_line && (ct.first || ct.quote) {
			buf_byte(em.buf, '\n')
			em_open_line(em)
			return
		}
		switch {
		case ct.quote:
			put(em.buf, "> ")
		case ct.first:
			buf_str(em.buf, string(ct.marker[:ct.mlen]))
			ct.first = false
			em.marker_line = true
		case:
			for _ in 0 ..< ct.width {buf_byte(em.buf, ' ')}
		}
	}
	em.line_open = true
	em.line_content = false
}

@(private = "file")
@(optimization_mode = "favor_size")
em_end_line :: proc(em: ^Html_Em) {
	if em.line_open {
		buf_byte(em.buf, '\n')
		em.line_open = false
	}
}

// A blank line between two blocks: the prefixes of the containers both blocks
// share (not those opened since), trailing spaces trimmed.
@(private = "file")
@(optimization_mode = "favor_size")
em_sep_line :: proc(em: ^Html_Em) {
	// An item's indent after a quote's `>` stays: the preview ends a quoted
	// item at a bare `>` line (`> - a` / `>` / `>   b` draws b outside the item).
	keep := len(em.buf)
	quoted := false
	for k in 0 ..< em.ncont {
		ct := &em.cont[k]
		if ct.fresh {break}
		if ct.quote {
			put(em.buf, "> ")
			quoted = true
		} else {
			for _ in 0 ..< ct.width {buf_byte(em.buf, ' ')}
			if quoted {keep = len(em.buf)}
		}
	}
	n := len(em.buf)
	for n > keep && em.buf[n - 1] == ' ' {n -= 1}
	resize(em.buf, n, loc = HTML_LOC)
	buf_byte(em.buf, '\n')
}

@(private = "file")
@(optimization_mode = "favor_size")
em_begin_block :: proc(c: ^Html_Conv, em: ^Html_Em, kind: Html_Blk, level := 0, inline_ok := false) {
	em_end_block(c, em)
	if em.has_blocks {em_sep_line(em)}
	for k in 0 ..< em.ncont {em.cont[k].fresh = false}
	// The preview reads only a paragraph on a list item's marker line: `- ## h`,
	// `- ***` and `- ```` are text there (a fence even opens on the wrong line).
	// Any other first block of an item goes on the line after a marker line of
	// its own, as an item's later blocks do.
	if kind != .Para && !inline_ok {
		for k in 0 ..< em.ncont {
			if em.cont[k].first {
				em_open_line(em)
				em_end_line(em)
				break
			}
		}
	}
	em_open_line(em)
	em.blk_start = em.line_start
	em.blk = kind
	em.after_br = false
	em.blk_len = 0
	em.has_blocks = true
	em.w = {}
	em.space = false
	em.last_code = false
	if kind == .Heading {
		for _ in 0 ..< level {buf_byte(em.buf, '#')}
		buf_byte(em.buf, ' ')
	}
	// A block opens lazily, at its first content, so the pair takes the source
	// offset of its tag's `<` when one is waiting (commit keeps pairs monotonic).
	src := c.src
	if c.blk_src > 0 {c.src, c.blk_src = c.blk_src - 1, 0}
	mark(c, em, .Pair, em.blk_start, 0, "")
	c.src = src
	for id in c.pending {mark(c, em, .Anchor, em.blk_start, 0, id)}
	clear(&c.pending)
	if em == &c.em {
		if c.first == 0 {
			c.first = 1
			c.first_head = kind == .Heading
		} else if c.first == 1 {c.first = 2}
	}
	when HTML_INTENT {
		ik := Html_Intent_Kind.Para
		#partial switch kind {
		case .Heading:
			ik = .Heading
		case .Raw:
			ik = .Rule // refined by the caller (intent_kind)
		}
		cell := i32(len(em.tbl.cells)) - 1 if em.tbl != nil else -1
		append(&c.out.intent, Html_Intent_Block{kind = ik, level = u8(min(level, 255)), depth = u8(min(c.item_depth, 255)), quote = u8(min(c.quote_depth, 255)), run_lo = u32(len(c.out.intent_runs)), run_hi = u32(len(c.out.intent_runs)), cell = cell}, loc = HTML_LOC)
	}
}

when HTML_INTENT {
	@(private = "file")
	intent_kind :: proc(c: ^Html_Conv, k: Html_Intent_Kind) {
		if n := len(c.out.intent); n > 0 {c.out.intent[n - 1].kind = k}
	}
	// Append text to the newest block's runs, merging with the last run when the
	// style is the same and the text is contiguous.
	@(private = "file")
	intent_run :: proc(c: ^Html_Conv, s: string, st: Html_Stys) {
		o := c.out
		n := len(o.intent)
		if n == 0 || len(s) == 0 {return}
		b := &o.intent[n - 1]
		lo := u32(len(o.intent_text))
		append(&o.intent_text, s, loc = HTML_LOC)
		hi := u32(len(o.intent_text))
		if b.run_hi > b.run_lo && int(b.run_hi) == len(o.intent_runs) {
			last := &o.intent_runs[b.run_hi - 1]
			if last.style == st && last.hi == lo {
				last.hi = hi
				return
			}
		}
		if int(b.run_hi) != len(o.intent_runs) {
			// another block recorded runs since (a table cell): start this block's
			// runs afresh at the end, so a block's runs stay contiguous
			b.run_lo = u32(len(o.intent_runs))
			b.run_hi = b.run_lo
		}
		append(&o.intent_runs, Html_Intent_Run{lo = lo, hi = hi, style = st}, loc = HTML_LOC)
		b.run_hi += 1
	}
	// </table>: the blocks born in the table's cells, put in the order the table
	// is WRITTEN -- caption and fostered content first; then a layout table's
	// cells as their own blocks, or ONE Table block holding a data table's cell
	// runs row by row, the header row first, an image as its italic alt.
	@(private = "file")
	intent_table :: proc(c: ^Html_Conv, t: ^Html_Table, nborn: int, layout: bool, head: int) {
		o := c.out
		born := make([]Html_Intent_Block, nborn)
		defer delete(born)
		copy(born, o.intent[t.intent_lo:])
		resize(&o.intent, t.intent_lo)
		pcell := i32(len(c.tables[c.tdepth - 1].cells)) - 1 if c.tdepth > 0 else -1
		// Cells are born in order, so born[first[ci]:first[ci + 1]] is cell ci's.
		first := make([]int, len(t.cells) + 1)
		defer delete(first)
		k := 0
		for ci in 0 ..= len(t.cells) {
			for k < nborn && int(born[k].cell) < ci {k += 1}
			first[ci] = k
		}
		for j in 0 ..< first[0] {append(&o.intent, born[j])} // none expected
		for pass in 0 ..< 2 {
			for cl, ci in t.cells {
				if (cl.row < 0) != (pass == 0) {continue}
				if pass == 1 && !layout {break}
				for j in first[ci] ..< first[ci + 1] {
					b := born[j]
					b.cell = pcell
					append(&o.intent, b)
				}
			}
		}
		if layout || head < 0 {return}
		blk := Html_Intent_Block{kind = .Table, depth = u8(min(c.item_depth, 255)), quote = u8(min(c.quote_depth, 255)), cell = pcell, run_lo = u32(len(o.intent_runs))}
		for ri := -1; ri < len(t.rows); ri += 1 {
			r := head if ri < 0 else ri
			if ri >= 0 && (ri == head || t.rows[ri].count == 0) {continue}
			left := int(t.rows[r].count)
			for ci := int(t.rows[r].first); ci < len(t.cells) && left > 0; ci += 1 {
				if int(t.cells[ci].row) != r {continue}
				left -= 1
				for j in first[ci] ..< first[ci + 1] {
					b := born[j]
					for x in b.run_lo ..< b.run_hi {
						run := o.intent_runs[x]
						if b.kind == .Image {run.style = {.Ital}}
						// A verbatim `\|` in a cell reads `\\|` (write_row keeps the
						// row from splitting there).
						if run.style & {.Code, .Link} != {} {
							bs, need := 0, false
							for i in run.lo ..< run.hi {
								ch := o.intent_text[i]
								if ch == '|' && bs % 2 == 1 {need = true}
								bs = bs + 1 if ch == '\\' else 0
							}
							if need {
								lo := u32(len(o.intent_text))
								bs = 0
								for i in run.lo ..< run.hi {
									ch := o.intent_text[i]
									if ch == '|' && bs % 2 == 1 {append(&o.intent_text, '\\')}
									append(&o.intent_text, ch)
									bs = bs + 1 if ch == '\\' else 0
								}
								run.lo, run.hi = lo, u32(len(o.intent_text))
							}
						}
						append(&o.intent_runs, run)
					}
				}
			}
		}
		blk.run_hi = u32(len(o.intent_runs))
		append(&o.intent, blk)
	}
}

@(private = "file")
@(optimization_mode = "favor_size")
em_end_block :: #force_no_inline proc(c: ^Html_Conv, em: ^Html_Em) {
	// A label or code span can be pending with no block begun yet (a link
	// whose first text is inside a heading): flushing it begins the block.
	if len(em.label) > 0 {em_flush_label(c, em)}
	if len(em.code) > 0 {em_flush_code(c, em)}
	if em.blk == .None {return}
	em_close(em, {})
	em_end_line(em)
	em.blk = .None
	em.space = false
}

@(private = "file")
@(optimization_mode = "favor_size")
em_close :: proc(em: ^Html_Em, want: Html_Stys) {
	for i in 0 ..< len(Html_Sty) {s := Html_Sty(i);if s in em.w && s not_in want {put(em.buf, STY_CLOSE[s]);em.w -= {s}}}
}

@(private = "file")
@(optimization_mode = "favor_size")
em_open :: proc(em: ^Html_Em, want: Html_Stys) {
	for i in 0 ..< len(Html_Sty) {s := Html_Sty(i);if s in want && s not_in em.w {put(em.buf, STY_OPEN[s]);em.w += {s}}}
}

@(private = "file")
@(optimization_mode = "favor_size")
em_soft_break :: proc(c: ^Html_Conv, em: ^Html_Em) {
	em_close(em, {})
	em_end_line(em)
	em_open_line(em)
	if em != &c.em || len(c.out.smap) == 0 || em.line_start - int(c.out.smap[len(c.out.smap) - 1].md) >= HTML_SMAP_GAP {
		mark(c, em, .Pair, em.line_start, 0, "")
	}
}

@(private = "file")
Html_Piece :: enum u8 {
	Text,
	Link,
	Code,
	Raw,
}

// The one place inline content reaches the shadow: block start, length rules,
// the pending space, toggles, then the piece.
@(private = "file")
@(optimization_mode = "favor_size")
em_piece :: proc(c: ^Html_Conv, em: ^Html_Em, kind: Html_Piece, s: string) {
	if em.blk == .None || em.blk == .Raw {
		if em.pend_heading > 0 {em_begin_block(c, em, .Heading, em.pend_heading)} else {em_begin_block(c, em, .Para)}
	}
	n := len(s) + 4
	switch kind {
	case .Text:
		n = esc_len(s)
	case .Link:
		n = len(s) + 32
	case .Code:
		n = len(s) + 8
	case .Raw:
	}
	limit := HTML_MD_HEADING if em.blk == .Heading else HTML_MD_PARA
	if em.blk_len + n > limit && em.blk_len > 0 {
		em_end_block(c, em)
		em_begin_block(c, em, .Para)
	}
	want := want_style(c)
	space := em.space && em.line_content && !em.after_br
	em.space = false
	em.after_br = kind == .Raw
	// A soft break draws as a space. At a pending space it costs nothing, so it
	// comes early; with none (a word longer than the line, two code spans that
	// would merge) the reader sees a space the source did not have.
	if em.blk != .Heading && em.line_content && (em_line_len(em) + n + (448 if space else 48) > HTML_MD_LINE || (kind == .Code && em.last_code && !space)) {
		when HTML_INTENT {intent_run(c, " ", {})}
		em_soft_break(c, em)
		space = false
	} else if kind == .Code && em.last_code && !space {
		space = true // a heading has one line: two code spans that would merge get a space
	}
	at_start := !em.line_content
	n0 := len(em.buf)
	em_close(em, want)
	if space {buf_byte(em.buf, ' ')}
	space_st := em.w
	em_open(em, want)
	at_start = at_start && len(em.buf) == n0
	st := want
	switch kind {
	case .Text:
		put_esc(em.buf, s)
	case .Raw:
		put(em.buf, s)
	case .Link:
		buf_byte(em.buf, '[')
		put_raw_pipe(em, s)
		if c.inl.link >= 0 {
			// A link to a URL is written `nwt://N`: the preview gives a destination
			// with `://` Obsidian's external-link icon (md_url_external), as it does
			// a Markdown link to a URL. A path stays `nwt:N`, with none.
			put(em.buf, "](nwt://" if c.out.res[c.inl.link].kind == .Link_Url else "](nwt:")
			put_int(em.buf, int(c.inl.link))
		} else {
			put(em.buf, "](#")
			put(em.buf, c.inl.frag)
		}
		buf_byte(em.buf, ')')
		em.link_end = len(em.buf)
		c.inl.link_wrote = true
		st += {.Link}
	case .Code:
		k := 0
		for i := 0; i < len(s); {
			r := 0
			for i + r < len(s) && s[i + r] == '`' {r += 1}
			k = max(k, r)
			i += max(r, 1)
		}
		k += 1
		pad := s[0] == '`' || s[len(s) - 1] == '`'
		// Three backticks first on a line open a fence in the preview; a tab
		// before them does not count as indent there, and is not drawn. Not
		// after a list marker, where a tab moves the item's content column:
		// there the marker gets a line of its own first.
		if at_start && k >= 3 && em.blk != .Heading {
			if em.marker_line {
				em_end_line(em)
				em_open_line(em)
			}
			buf_byte(em.buf, '\t')
		}
		for _ in 0 ..< k {buf_byte(em.buf, '`')}
		if pad {buf_byte(em.buf, ' ')}
		put_raw_pipe(em, s)
		if pad {buf_byte(em.buf, ' ')}
		for _ in 0 ..< k {buf_byte(em.buf, '`')}
		st += {.Code}
	}
	em.last_code = kind == .Code
	em.line_content = true
	em.blk_len += n
	if em == &c.em && c.first == 1 && len(c.first_text) < 1100 {
		if space && len(c.first_text) > 0 {buf_byte(&c.first_text, ' ')}
		buf_str(&c.first_text, s)
	}
	when HTML_INTENT {
		if space {intent_run(c, " ", space_st)}
		if kind == .Raw {intent_run(c, "\n", want)} else {intent_run(c, s, st)}
	}
}

// A link label or code span, verbatim; in a cell buffer each `|` becomes the
// 0x02 marker (data table: `\|`; layout: `|`).
@(private = "file")
@(optimization_mode = "favor_size")
put_raw_pipe :: proc(em: ^Html_Em, s: string) {
	start := len(em.buf)
	buf_str(em.buf, s)
	if em.tbl != nil {for &b in em.buf[start:] {if b == '|' {b = 0x02}}}
}

// The label and code buffers are moved out BEFORE em_piece runs: em_piece can
// end the block (a length cap), and ending a block flushes these buffers.
@(private = "file")
@(optimization_mode = "favor_size")
em_flush_label :: proc(c: ^Html_Conv, em: ^Html_Em) {
	if len(em.label) == 0 {return}
	// Both pending: a link inside a code span (a code span inside a label is
	// label text), so the code came first. Flushed here, in the same block; else
	// the label's em_piece begins a block, ending the one the code would begin.
	clear(&c.flushbuf)
	buf_str(&c.flushbuf, string(em.label[:]))
	clear(&em.label)
	if len(em.code) > 0 {em_flush_code(c, em)}
	if em.label_space {em.space = true}
	em.label_space = false
	em_piece(c, em, .Link, string(c.flushbuf[:]))
}

@(private = "file")
@(optimization_mode = "favor_size")
em_flush_code :: proc(c: ^Html_Conv, em: ^Html_Em) {
	if len(em.code) == 0 {return}
	clear(&c.flushcode)
	buf_str(&c.flushcode, string(em.code[:]))
	clear(&em.code)
	em_piece(c, em, .Code, string(c.flushcode[:]))
}

// One word of collapsed text (no whitespace in it), routed to the open link's
// label, the open code span, or the paragraph.
@(private = "file")
@(optimization_mode = "favor_size")
em_word :: proc(c: ^Html_Conv, em: ^Html_Em, w: string) {
	w := w
	switch {
	case c.inl.link != -1:
		if em.space {
			if len(em.label) > 0 {buf_byte(&em.label, ' ')} else {em.label_space = true}
			em.space = false
		}
		for len(w) > 0 {
			rb := -1
			for i in 0 ..< len(w) {if w[i] == ']' {rb = i;break}}
			part := w if rb < 0 else w[:rb]
			for len(part) > 0 {
				room := HTML_MD_LABEL - len(em.label)
				k := utf8_cut(part, room)
				buf_str(&em.label, part[:k])
				part = part[k:]
				if len(part) > 0 || len(em.label) >= HTML_MD_LABEL {em_flush_label(c, em)}
			}
			if rb < 0 {break}
			// `]` ends the label: [a](nwt:N)\][b](nwt:N)
			em_flush_label(c, em)
			em_piece(c, em, .Text, "]")
			w = w[rb + 1:]
		}
	case c.inl.code > 0:
		if em.space && len(em.code) > 0 {
			buf_byte(&em.code, ' ')
			em.space = false
		}
		for len(w) > 0 {
			k := utf8_cut(w, HTML_MD_CODE - len(em.code))
			buf_str(&em.code, w[:k])
			w = w[k:]
			if len(w) > 0 || len(em.code) >= HTML_MD_CODE {em_flush_code(c, em)}
		}
	case:
		for len(w) > 0 {
			k := utf8_cut(w, 450 if em.blk == .Heading || em.pend_heading > 0 else 900)
			if k == 0 {k = len(w)}
			em_piece(c, em, .Text, w[:k])
			w = w[k:]
		}
	}
}

// Collapsed text: whitespace runs become one pending space. Each word's source
// offset is the token's plus its index in the chunk (exact unless a reference
// or a CRLF came before it in the chunk), so soft-break pairs stay distinct.
@(private = "file")
@(optimization_mode = "favor_size")
em_text :: #force_no_inline proc(c: ^Html_Conv, em: ^Html_Em, s: string) {
	tok_src := c.src
	defer c.src = tok_src
	i := 0
	for i < len(s) {
		c.src = tok_src + i
		if is_space(s[i]) {
			em.space = true
			i += 1
			continue
		}
		j := i
		for j < len(s) && !is_space(s[j]) {j += 1}
		em_word(c, em, s[i:j])
		i = j
	}
}

@(private = "file")
@(optimization_mode = "favor_size")
em_push_cont :: proc(em: ^Html_Em, quote: bool, marker: string, width: int) -> bool {
	if em.ncont + em.base_depth >= HTML_MAX_NEST {return false}
	ct := &em.cont[em.ncont]
	ct^ = {quote = quote, first = !quote, fresh = true, width = u8(width), mlen = u8(len(marker))}
	copy(ct.marker[:], marker)
	em.ncont += 1
	return true
}

@(private = "file")
@(optimization_mode = "favor_size")
em_pop_cont :: proc(c: ^Html_Conv, em: ^Html_Em) {
	em_end_block(c, em)
	if em.ncont == 0 {return}
	if ct := &em.cont[em.ncont - 1]; ct.first {
		// An empty item still shows its marker.
		em_begin_block(c, em, .Raw, 0, true)
		when HTML_INTENT {intent_kind(c, .Para)}
		em.line_content = true
		em_end_block(c, em)
	}
	em.ncont -= 1
}

// --- marks: source map pairs, anchors, fences ------------------------------------------

@(private = "file")
@(optimization_mode = "favor_size")
mark :: proc(c: ^Html_Conv, em: ^Html_Em, kind: Html_Mark_Kind, off, end: int, s: string) {
	if em.tbl != nil {
		append(&em.tbl.marks, Html_Mark{kind = kind, off = u32(off), end = u32(end), src = u32(c.src), s = s}, loc = HTML_LOC)
		return
	}
	commit(c, kind, off, end, c.src, s)
}

@(private = "file")
@(optimization_mode = "favor_size")
commit :: proc(c: ^Html_Conv, kind: Html_Mark_Kind, off, end, src: int, s: string) {
	o := c.out
	switch kind {
	case .Pair:
		src := src
		if n := len(o.smap); n > 0 {
			last := o.smap[n - 1]
			if int(last.md) >= off {return}
			if n >= HTML_SMAP_MAX && off - int(last.md) < HTML_SMAP_GAP * 16 {return}
			src = max(src, int(last.src))
		}
		append(&o.smap, Html_Map{src = u32(src), md = u32(off)}, loc = HTML_LOC)
	case .Anchor:
		if _, dup := o.anchors[s]; dup || len(o.anchors) >= HTML_MAX_ANCHORS {
			o.str_bytes -= len(s)
			str_free(s)
			return
		}
		o.anchors[s] = u32(off)
	case .Fence:
		append(&o.fences, Html_Fence{start = u32(off), end = u32(end), info = s}, loc = HTML_LOC)
	}
}

// An `id` or `a name`: the block holding the element. `inline` elements belong
// to the block already open; a block element's id names the next block.
@(private = "file")
@(optimization_mode = "favor_size")
anchor :: proc(c: ^Html_Conv, id: string, inline: bool) {
	if len(id) == 0 {return}
	o := c.out
	if len(o.anchors) >= HTML_MAX_ANCHORS || o.str_bytes + len(id) > HTML_STR_CAP {return}
	if c.tdepth == 0 {
		if _, dup := o.anchors[id]; dup {return}
	}
	s := clone(c, id)
	o.str_bytes += len(s)
	em := cur_em(c)
	if inline && em.blk != .None {
		mark(c, em, .Anchor, em.blk_start, 0, s)
	} else {
		append(&c.pending, s, loc = HTML_LOC)
	}
}

// --- the element stack -------------------------------------------------------------

@(private = "file")
table_base :: #force_inline proc(c: ^Html_Conv) -> i32 {
	return i32(c.tables[c.tdepth - 1].stack_base) if c.tdepth > 0 else 0
}

// Is `tag` open in the current scope (not behind a table boundary)? O(1).
@(private = "file")
open_in_scope :: #force_inline proc(c: ^Html_Conv, tag: Html_Tag) -> i32 {
	t := c.top[u8(tag)]
	return t if t > table_base(c) else 0
}

// May the start of a new item (<li>, <dt>, <dd>) close the open one at `x`? The standard looks
// up the open elements and stops at a block such as <section> or <form>: the new item is
// inside that one, and the open item goes on around it. Only <address>, <div> and <p> let it
// through. Without this the section was closed with the item, its end tag found nothing, and
// what came after it ran into the last word (a random page in the gate, 2026-12-24).
@(private = "file")
item_closes :: proc(c: ^Html_Conv, x: i32) -> bool {
	for i := i32(c.depth); i > x; i -= 1 {
		#partial switch c.stack[i - 1].tag {
		case .Address, .Div, .P, .Legend:
		case:
			return false
		}
	}
	return true
}

@(private = "file")
@(optimization_mode = "favor_size")
push :: proc(c: ^Html_Conv, tag: Html_Tag) -> ^Html_Open {
	if c.depth >= HTML_MAX_DEPTH {
		c.overflow += 1
		return nil
	}
	e := &c.stack[c.depth]
	e^ = {tag = tag, prev = c.top[u8(tag)]}
	c.depth += 1
	c.top[u8(tag)] = i32(c.depth)
	return e
}

@(private = "file")
@(optimization_mode = "favor_size")
pop_to :: proc(c: ^Html_Conv, idx: i32) {
	// idx is +1: pop entries until depth == idx - 1
	for c.depth >= int(idx) && c.depth > 0 {pop(c)}
}

@(private = "file")
@(optimization_mode = "favor_size")
pop :: #force_no_inline proc(c: ^Html_Conv) {
	c.depth -= 1
	e := c.stack[c.depth]
	c.top[u8(e.tag)] = e.prev
	em := cur_em(c)
	#partial switch e.tag {
	case .Ul, .Ol, .Menu:
		c.list_top = e.prev_list
		em_end_block(c, em)
	case .Li:
		if e.cont {em_pop_cont(c, em)} else {em_end_block(c, em)}
		c.item_depth -= 1
		if em == &c.em && em.ncont == 0 && len(c.lifts) > 0 {lift_flush(c)}
	case .Blockquote:
		if e.cont {em_pop_cont(c, em)} else {em_end_block(c, em)}
		c.quote_depth -= 1
		if em == &c.em && em.ncont == 0 && len(c.lifts) > 0 {lift_flush(c)}
	case .Dt:
		em_end_block(c, em)
		if e.bold && c.inl.bold > 0 {c.inl.bold -= 1}
	case .H1, .H2, .H3, .H4, .H5, .H6:
		em_end_block(c, em)
		em.pend_heading = 0
	case .Pre, .Xmp, .Listing, .Plaintext:
		pre_finish(c, em)
	case .Table:
		table_finish(c)
	case:
		em_end_block(c, em)
	}
}

// The emitter that content goes to now: the open cell's, or the top level's.
// Content that reaches a table outside any cell is fostered into a cell of its
// own, written before the table (the standard moves it there too).
@(private = "file")
@(optimization_mode = "favor_size")
cur_em :: proc(c: ^Html_Conv) -> ^Html_Em {
	if c.tdepth == 0 {return &c.em}
	return &c.tables[c.tdepth - 1].em
}

@(private = "file")
@(optimization_mode = "favor_size")
need_cell :: #force_no_inline proc(c: ^Html_Conv) -> ^Html_Em {
	if c.tdepth > 0 {
		t := &c.tables[c.tdepth - 1]
		if !t.in_cell {cell_open(c, t, -1, {.Foster}, 0)}
	}
	return cur_em(c)
}

// --- pre ------------------------------------------------------------------------------

@(private = "file")
@(optimization_mode = "favor_size")
pre_finish :: #force_no_inline proc(c: ^Html_Conv, em: ^Html_Em) {
	c.pre = false
	body := string(c.pre_buf[:])
	if len(body) > 0 && body[len(body) - 1] == '\n' {body = body[:len(body) - 1]}
	if len(body) == 0 {return}
	k := 0
	for i := 0; i < len(body); {
		r := 0
		for i + r < len(body) && body[i + r] == '`' {r += 1}
		k = max(k, r)
		i += max(r, 1)
	}
	k = max(3, k + 1)
	em_begin_block(c, em, .Raw)
	for _ in 0 ..< k {buf_byte(em.buf, '`')}
	info := string(c.pre_info[:c.pre_ilen])
	put(em.buf, info)
	i := 0
	for i <= len(body) {
		j := i
		for j < len(body) && body[j] != '\n' {j += 1}
		em_end_line(em)
		em_open_line(em)
		put(em.buf, body[i:j])
		i = j + 1
	}
	em_end_line(em)
	em_open_line(em)
	for _ in 0 ..< k {buf_byte(em.buf, '`')}
	em.line_content = true
	mark(c, em, .Fence, em.blk_start, len(em.buf), clone(c, info))
	em_end_block(c, em)
	when HTML_INTENT {
		intent_kind(c, .Fence)
		intent_run(c, body, {.Code})
	}
	clear(&c.pre_buf)
}

// `language-X` / `lang-X` in a class list: X, sanitized to a fence info word.
@(private = "file")
@(optimization_mode = "favor_size")
pre_take_info :: proc(c: ^Html_Conv, class: string) {
	if c.pre_ilen > 0 {return}
	i := 0
	for i < len(class) {
		for i < len(class) && is_space(class[i]) {i += 1}
		j := i
		for j < len(class) && !is_space(class[j]) {j += 1}
		w := class[i:j]
		i = j
		p := 0
		if len(w) > 9 && w[:9] == "language-" {p = 9} else if len(w) > 5 && w[:5] == "lang-" {p = 5}
		if p == 0 {continue}
		n := 0
		for b in transmute([]u8)w[p:] {
			ok := (b | 32) >= 'a' && (b | 32) <= 'z' || b >= '0' && b <= '9' || b == '_' || b == '+' || b == '.' || b == '#' || b == '-'
			if !ok || n == len(c.pre_info) {break}
			c.pre_info[n] = b
			n += 1
		}
		c.pre_ilen = n
		return
	}
}

// --- tables -----------------------------------------------------------------------------

@(private = "file")
@(optimization_mode = "favor_size")
cell_open :: proc(c: ^Html_Conv, t: ^Html_Table, row: int, flags: bit_set[Html_Cell_Flag], align: u8) {
	cell_close(c, t)
	parent := &c.em if c.tdepth <= 1 else &c.tables[c.tdepth - 2].em
	if row >= 0 {
		r := &t.rows[row]
		if r.count == 0 {
			r.first = u32(len(t.cells))
			r.all_th = true
		}
		r.count += 1
		if .Th not_in flags {r.all_th = false}
	}
	append(&t.cells, Html_Cell{start = u32(len(t.buf)), row = i32(row), src = u32(c.src), flags = flags, align = align}, loc = HTML_LOC)
	t.saved = c.inl
	t.in_cell = true
	em := &t.em
	em.ncont = 0
	em.base_depth = parent.ncont + parent.base_depth
	em.blk = .None
	em.has_blocks = false
	em.line_open = false
	em.pend_heading = 0
	em.space = false
	if .Caption in flags {inc(&c.inl.ital)}
}

@(private = "file")
@(optimization_mode = "favor_size")
cell_close :: proc(c: ^Html_Conv, t: ^Html_Table) {
	if !t.in_cell {return}
	pop_to(c, i32(t.stack_base + 1))
	em := &t.em
	em_end_block(c, em)
	for em.ncont > 0 {em_pop_cont(c, em)}
	cl := &t.cells[len(t.cells) - 1]
	cl.len = u32(len(t.buf)) - cl.start
	c.inl = t.saved
	t.in_cell = false
}

@(private = "file")
@(optimization_mode = "favor_size")
row_open :: proc(c: ^Html_Conv, t: ^Html_Table) {
	cell_close(c, t)
	append(&t.rows, Html_Row{src = u32(c.src), head = t.in_thead}, loc = HTML_LOC)
	t.row_open = true
}

@(private = "file")
@(optimization_mode = "favor_size")
table_start :: proc(c: ^Html_Conv) {
	if c.tdepth >= HTML_MAX_TABLES || c.flat > 0 || c.depth >= HTML_MAX_DEPTH {
		c.flat += 1
		cur_em(c).space = true
		return
	}
	em := need_cell(c) if c.tdepth > 0 else &c.em
	em_end_block(c, em)
	push(c, .Table)
	t := &c.tables[c.tdepth]
	clear(&t.buf)
	clear(&t.cells)
	clear(&t.rows)
	clear(&t.marks)
	t.in_cell = false
	t.row_open = false
	t.in_thead = false
	t.has_block = false
	t.src = c.src
	t.stack_base = c.depth
	t.em.buf = &t.buf
	t.em.tbl = t
	when HTML_INTENT {t.intent_lo = len(c.out.intent)}
	c.tdepth += 1
}

// The first mark at or after buffer offset `off` (marks are in buffer order).
@(private = "file")
@(optimization_mode = "favor_size")
mark_at :: proc(t: ^Html_Table, off: int) -> int {
	lo, hi := 0, len(t.marks)
	for lo < hi {
		mid := (lo + hi) / 2
		if int(t.marks[mid].off) < off {lo = mid + 1} else {hi = mid}
	}
	return lo
}

// </table>: write the buffered table into the enclosing emitter, as a GFM pipe
// table, or -- a cell holds a block, or a row would pass HTML_ROW_CAP -- as
// each cell's blocks in order (a layout table).
@(private = "file")
@(optimization_mode = "favor_size")
table_finish :: #force_no_inline proc(c: ^Html_Conv) {
	t := &c.tables[c.tdepth - 1]
	if t.in_cell {
		em := &t.em
		em_end_block(c, em)
		for em.ncont > 0 {em_pop_cont(c, em)}
		cl := &t.cells[len(t.cells) - 1]
		cl.len = u32(len(t.buf)) - cl.start
		c.inl = t.saved
		t.in_cell = false
	}
	c.tdepth -= 1
	nborn := 0
	when HTML_INTENT {nborn = len(c.out.intent) - t.intent_lo}
	parent := cur_em(c)
	ncols := 0
	// The preview draws a pipe table only outside lists and quotes: inside one
	// its rows are text. A data table in an item or a quote at the top level is
	// LIFTED: written as a pipe table after the outermost item or
	// quote that holds it closes (lift_flush), so it stays a table with its rows
	// and columns. One inside a table cell is written as blocks there, as before.
	contained := parent.ncont + parent.base_depth > 0
	lift := contained && parent == &c.em
	layout := t.has_block || (contained && !lift)
	for row in t.rows {
		ncols = max(ncols, int(row.count))
		w := 2
		for ci in int(row.first) ..< len(t.cells) {
			if w > HTML_ROW_CAP {layout = true;break}
			if int(t.cells[ci].row) == -1 {continue}
			if int(t.cells[ci].row) != int(t.cells[row.first].row) {break}
			w += int(t.cells[ci].len) + 3
		}
		if w > HTML_ROW_CAP {layout = true}
	}
	ncols = min(ncols, HTML_MAX_COLS)
	head := -1
	for row, ri in t.rows {if row.head && row.count > 0 {head = ri;break}}
	if head < 0 {for row, ri in t.rows {if row.all_th && row.count > 0 {head = ri;break}}}
	if head < 0 {for row, ri in t.rows {if row.count > 0 {head = ri;break}}}
	lifted := false
	// Runs after intent_table (defers run last-first): a lifted table's Table block
	// moves to the lift, to be appended where the table is written.
	defer {when HTML_INTENT {if lifted {
				n := len(c.out.intent)
				b := c.out.intent[n - 1]
				b.depth, b.quote, b.cell = 0, 0, -1
				c.lifts[len(c.lifts) - 1].intent = b
				resize(&c.out.intent, n - 1)
			}}}
	defer {when HTML_INTENT {intent_table(c, t, nborn, layout || ncols == 0, head)}}
	// Caption and fostered content first, as blocks.
	for cl, ci in t.cells {if cl.row < 0 {copy_blocks(c, parent, t, ci)}}
	defer clear(&t.marks)
	if ncols == 0 {return}
	if layout {
		for cl, ci in t.cells {if cl.row >= 0 {copy_blocks(c, parent, t, ci)}}
		return
	}
	if lift {
		// The rows into lift_buf, through an emitter of its own with no prefixes.
		le := Html_Em {
			buf = &c.lift_buf,
		}
		l := Html_Lift {
			lo     = len(c.lift_buf),
			ids_lo = len(c.lift_ids),
		}
		write_row(c, &le, t, head, ncols)
		buf_byte(&c.lift_buf, '\n')
		buf_byte(&c.lift_buf, '|')
		col := 0
		for ci := int(t.rows[head].first); ci < len(t.cells) && col < ncols; ci += 1 {
			if int(t.cells[ci].row) != head {continue}
			put(&c.lift_buf, ALIGN_DELIM[t.cells[ci].align & 3])
			col += 1
		}
		for ; col < ncols; col += 1 {put(&c.lift_buf, ALIGN_DELIM[0])}
		for row, ri in t.rows {
			if ri == head || row.count == 0 {continue}
			buf_byte(&c.lift_buf, '\n')
			write_row(c, &le, t, ri, ncols)
		}
		l.hi = len(c.lift_buf)
		for cl in t.cells {
			if cl.row < 0 {continue}
			for mi := mark_at(t, int(cl.start)); mi < len(t.marks) && int(t.marks[mi].off) < int(cl.start + cl.len); mi += 1 {
				m := t.marks[mi]
				if m.kind == .Anchor {append(&c.lift_ids, m.s, loc = HTML_LOC)} else {str_free(m.s)}
			}
		}
		l.ids_hi = len(c.lift_ids)
		append(&c.lifts, l, loc = HTML_LOC)
		lifted = true
		return
	}
	saved_src := c.src
	c.src = t.src
	em_begin_block(c, parent, .Raw)
	c.src = saved_src
	block_start := parent.blk_start
	write_row(c, parent, t, head, ncols)
	// The delimiter row, aligned by the header's cells.
	em_end_line(parent)
	em_open_line(parent)
	buf_byte(parent.buf, '|')
	col := 0
	for ci := int(t.rows[head].first); ci < len(t.cells) && col < ncols; ci += 1 {
		cl := t.cells[ci]
		if int(cl.row) != head {continue}
		put(parent.buf, ALIGN_DELIM[cl.align & 3])
		col += 1
	}
	for ; col < ncols; col += 1 {put(parent.buf, ALIGN_DELIM[0])}
	for row, ri in t.rows {
		if ri == head || row.count == 0 {continue}
		em_end_line(parent)
		em_open_line(parent)
		saved := c.src
		c.src = int(row.src)
		mark(c, parent, .Pair, parent.line_start, 0, "")
		c.src = saved
		write_row(c, parent, t, ri, ncols)
	}
	parent.line_content = true
	em_end_block(c, parent)
	// Marks inside a data table's cells: anchors name the table; pairs are per row.
	for cl in t.cells {
		if cl.row < 0 {continue}
		for mi := mark_at(t, int(cl.start)); mi < len(t.marks) && int(t.marks[mi].off) < int(cl.start + cl.len); mi += 1 {
			m := t.marks[mi]
			if m.kind == .Anchor {mark(c, parent, .Anchor, block_start, 0, m.s)} else {str_free(m.s)}
		}
	}
}

// The lifted tables, written at the top level now that no item or quote is open:
// each its own block, at the current source offset (so the map stays monotonic
// and a click on it syncs to where its list ended), with the ids its cells held.
@(private = "file")
@(optimization_mode = "favor_size")
lift_flush :: #force_no_inline proc(c: ^Html_Conv) {
	em := &c.em
	for l in c.lifts {
		em_begin_block(c, em, .Raw)
		when HTML_INTENT {c.out.intent[len(c.out.intent) - 1] = l.intent}
		put(em.buf, string(c.lift_buf[l.lo:l.hi]))
		for id in c.lift_ids[l.ids_lo:l.ids_hi] {mark(c, em, .Anchor, em.blk_start, 0, id)}
		em.line_content = true
		em_end_block(c, em)
	}
	clear(&c.lifts)
	clear(&c.lift_buf)
	clear(&c.lift_ids)
}

@(rodata, private = "file")
ALIGN_DELIM :=[4]string{" --- |", " :--- |", " :---: |", " ---: |"}

// One pipe-table row. A cell's blocks join with <br>, soft breaks become spaces,
// a raw `|` (0x02) is `\|`, and an image (0x03 X 0x04 Y) is its italic alt X.
// Cells past the last column join the last one.
@(private = "file")
@(optimization_mode = "favor_size")
write_row :: proc(c: ^Html_Conv, em: ^Html_Em, t: ^Html_Table, r, ncols: int) {
	buf_byte(em.buf, '|')
	col := 0
	left := int(t.rows[r].count)
	for ci := int(t.rows[r].first); ci < len(t.cells) && left > 0; ci += 1 {
		cl := t.cells[ci]
		if int(cl.row) != r {continue}
		left -= 1
		if col > 0 && col < ncols {put(em.buf, " |")}
		buf_byte(em.buf, ' ')
		s := string(t.buf[cl.start:cl.start + cl.len])
		for len(s) > 0 && s[len(s) - 1] == '\n' {s = s[:len(s) - 1]}
		i := 0
		for i < len(s) {
			b := s[i]
			switch b {
			case '\n':
				j := i
				for j < len(s) && s[j] == '\n' {j += 1}
				put(em.buf, " " if j - i == 1 else "<br>")
				i = j
				continue
			case 0x02:
				// A row splits at a `|` after an even run of backslashes: `a\|`
				// verbatim would read `\\` then a bare `|`.
				n := 0
				for n < len(em.buf) && em.buf[len(em.buf) - 1 - n] == '\\' {n += 1}
				if n % 2 == 1 {buf_byte(em.buf, '\\')}
				put(em.buf, "\\|")
			case 0x03:
			case 0x04:
				for i < len(s) && s[i] != '\n' {i += 1}
				continue
			case:
				buf_byte(em.buf, b)
			}
			i += 1
		}
		col += 1
	}
	for ; col < ncols; col += 1 {
		if col > 0 {put(em.buf, " |")}
		buf_byte(em.buf, ' ')
	}
	put(em.buf, " |")
}

// A cell's blocks, copied line by line under em's prefixes, with the cell's
// marks translated: a block start maps to the copied line's start; a fence's
// end maps to the end of the copied closer line.
@(private = "file")
@(optimization_mode = "favor_size")
copy_blocks :: proc(c: ^Html_Conv, em: ^Html_Em, t: ^Html_Table, ci: int) {
	cl := t.cells[ci]
	base := int(cl.start)
	s := string(t.buf[cl.start:cl.start + cl.len])
	for len(s) > 0 && s[len(s) - 1] == '\n' {s = s[:len(s) - 1]}
	mi := mark_at(t, base)
	mend := base + int(cl.len)
	if len(s) == 0 {
		for ; mi < len(t.marks) && int(t.marks[mi].off) < mend; mi += 1 {str_free(t.marks[mi].s)}
		return
	}
	saved := c.src
	c.src = int(cl.src)
	// Text is escaped, so only a block's own syntax starts a cell's first line
	// with one of these: such a cell cannot sit on a list item's marker line.
	f := s[0]
	para := !(f == '#' || f == '`' || f == '|' || f == '!' || f == '>' || f == '*' || f == '-' || f == '~' || f == ' ' || f == 0x03 || (f >= '0' && f <= '9'))
	em_begin_block(c, em, .Raw, 0, para)
	c.src = saved
	fence_off, fence_end := -1, -1
	fence_mark: Html_Mark
	i := 0
	for i <= len(s) {
		j := i
		for j < len(s) && s[j] != '\n' {j += 1}
		line := s[i:j]
		if i > 0 {
			em_end_line(em)
			if len(line) == 0 {
				em_sep_line(em)
				em.line_start = len(em.buf)
			} else {
				em_open_line(em)
			}
		}
		pl := em.line_start
		for ; mi < len(t.marks) && int(t.marks[mi].off) <= base + j; mi += 1 {
			m := t.marks[mi]
			if m.kind == .Fence {
				fence_off, fence_end, fence_mark = pl, int(m.end), m
				continue
			}
			sv := c.src
			c.src = int(m.src)
			mark(c, em, m.kind, pl, 0, m.s)
			c.src = sv
		}
		for k := 0; k < len(line); k += 1 {
			switch line[k] {
			case 0x02:
				buf_byte(em.buf, '|')
			case 0x03:
				for k < len(line) && line[k] != 0x04 {k += 1}
			case:
				buf_byte(em.buf, line[k])
			}
		}
		if fence_off >= 0 && base + j == fence_end {
			sv := c.src
			c.src = int(fence_mark.src)
			mark(c, em, .Fence, fence_off, len(em.buf), fence_mark.s)
			c.src = sv
			fence_off = -1
		}
		i = j + 1
	}
	em.line_content = true
	em_end_block(c, em)
}

@(private = "file")
@(optimization_mode = "favor_size")
table_tag :: proc(c: ^Html_Conv, tag: Html_Tag, end: bool) {
	if c.flat > 0 || c.tdepth == 0 {
		if end && tag == .Table && c.flat > 0 {c.flat -= 1}
		if !end && tag == .Table {table_start(c);return}
		cur_em(c).space = true
		return
	}
	t := &c.tables[c.tdepth - 1]
	tok := &c.tz.tok
	switch {
	case tag == .Table && end:
		pop_to(c, i32(t.stack_base))
	case tag == .Table:
		// A table inside a table but outside a cell: the standard closes the
		// first. A table inside a cell nests.
		if !t.in_cell || .Foster in t.cells[len(t.cells) - 1].flags {
			pop_to(c, i32(t.stack_base))
		} else {
			t.has_block = true
		}
		table_start(c)
	case tag == .Caption && !end:
		cell_open(c, t, -1, {.Caption}, 0)
	case tag == .Tr && !end:
		row_open(c, t)
	case (tag == .Td || tag == .Th) && !end:
		if !t.row_open {row_open(c, t)}
		al: u8 = 0
		a := tok.attrs[.Align]
		switch {
		case len(a) == 4 && lower_prefix(a, "left"):
			al = 1
		case len(a) == 6 && (lower_prefix(a, "center") || lower_prefix(a, "middle")):
			al = 2
		case len(a) == 5 && lower_prefix(a, "right"):
			al = 3
		}
		cell_open(c, t, len(t.rows) - 1, {.Th} if tag == .Th else {}, al)
	case tag == .Td || tag == .Th || tag == .Caption:
		cell_close(c, t)
	case tag == .Tr:
		cell_close(c, t)
		t.row_open = false
	case tag == .Thead || tag == .Tbody || tag == .Tfoot:
		cell_close(c, t)
		t.row_open = false
		t.in_thead = tag == .Thead && !end
	}
}

// --- resources --------------------------------------------------------------------

@(private = "file")
@(optimization_mode = "favor_size")
pct_decode :: proc(dst: ^[dynamic]u8, s: string) -> string {
	clear(dst)
	hexv :: proc(b: u8) -> int {
		switch {
		case b >= '0' && b <= '9':
			return int(b - '0')
		case (b | 32) >= 'a' && (b | 32) <= 'f':
			return int((b | 32) - 'a' + 10)
		}
		return -1
	}
	for i := 0; i < len(s); i += 1 {
		if s[i] == '%' && i + 2 < len(s) {
			h, l := hexv(s[i + 1]), hexv(s[i + 2])
			if h >= 0 && l >= 0 {
				buf_byte(dst, u8(h * 16 + l))
				i += 2
				continue
			}
		}
		buf_byte(dst, s[i])
	}
	return string(dst[:])
}

// A URL attribute's value without leading and trailing ASCII whitespace, as the
// URL standard reads it.
@(private = "file")
@(optimization_mode = "favor_size")
trim_ws :: proc(s: string) -> string {
	i, j := 0, len(s)
	for i < j && is_space(s[i]) {i += 1}
	for j > i && is_space(s[j - 1]) {j -= 1}
	return s[i:j]
}

@(private = "file")
@(optimization_mode = "favor_size")
lower_prefix :: proc(s, p: string) -> bool {
	return ascii_lower_prefix(transmute([]u8)s, p)
}

@(private = "file")
@(optimization_mode = "favor_size")
has_ctl :: proc(s: string) -> bool {
	for b in transmute([]u8)s {if b < 0x20 || b == 0x7F {return true}}
	return false
}

// The host of `scheme://[user@]host[:port]/...`, lowercased into dst, and the port.
@(private = "file")
@(optimization_mode = "favor_size")
url_host :: proc(dst: ^[dynamic]u8, rest: string) -> (host: string, port: string) {
	end := len(rest)
	for i in 0 ..< len(rest) {if rest[i] == '/' || rest[i] == '?' || rest[i] == '#' || rest[i] == '\\' {end = i;break}}
	h := rest[:end]
	for i := len(h) - 1; i >= 0; i -= 1 {if h[i] == '@' {h = h[i + 1:];break}}
	if len(h) > 0 && h[0] == '[' {
		for i in 0 ..< len(h) {
			if h[i] == ']' {
				if i + 1 < len(h) && h[i + 1] == ':' {port = h[i + 2:]}
				h = h[:i + 1]
				break
			}
		}
	} else {
		for i := len(h) - 1; i >= 0; i -= 1 {if h[i] == ':' {port = h[i + 1:];h = h[:i];break}}
	}
	clear(dst)
	for b in transmute([]u8)h {buf_byte(dst, b + 32 if b >= 'A' && b <= 'Z' else b)}
	return string(dst[:]), port
}

// Strip a query and fragment, percent-decode, `/` -> `\`. "" for a device
// result (`\\?\`, `\\.\`), and for a UNC one unless `unc` (an image source,
// the image door decides whether its server may be read; a link to a
// share stays text here).
@(private = "file")
@(optimization_mode = "favor_size")
local_path :: proc(c: ^Html_Conv, raw: string, unc := false) -> string {
	cut := len(raw)
	for i in 0 ..< len(raw) {if raw[i] == '?' || raw[i] == '#' {cut = i;break}}
	d := pct_decode(&c.scratch, raw[:cut])
	for &b in c.scratch {if b == '/' {b = '\\'}}
	d = string(c.scratch[:])
	if len(d) == 0 || has_ctl(d) {return ""}
	if len(d) >= 2 && d[0] == '\\' && d[1] == '\\' {
		if !unc || len(d) < 3 || d[2] == '?' || d[2] == '.' || d[2] == '\\' {return ""}
	}
	return d
}

@(private = "file")
@(optimization_mode = "favor_size")
res_add :: proc(c: ^Html_Conv, kind: Html_Res_Kind, url, host, alt: string, w, h: int, fetch := "") -> i32 {
	o := c.out
	n := len(url) + len(host) + len(alt) + len(fetch)
	if len(o.res) >= HTML_MAX_RES || o.str_bytes + n > HTML_STR_CAP {return -1}
	if kind == .Image_Data {
		if o.data_bytes + len(url) > HTML_DATA_CAP {return res_add(c, .Image_Refused, HTML_DATA_LARGE, host, alt, w, h)}
		o.data_bytes += len(url)
	}
	o.str_bytes += n
	r := Html_Res {
		kind = kind,
		url   = clone(c, url),
		fetch = clone(c, fetch),
		host  = clone(c, host),
		alt   = clone(c, alt),
		w    = u16(clamp(w, 0, 65535)),
		h    = u16(clamp(h, 0, 65535)),
	}
	r.hash = fnv64(fnv64(0xcbf29ce484222325 ~ u64(kind), url), "")
	append(&o.res, r, loc = HTML_LOC)
	return i32(len(o.res) - 1)
}

// An href: a resource index, -2 for a `#id` fragment (in c.inl.frag), or -1.
@(private = "file")
@(optimization_mode = "favor_size")
link_target :: proc(c: ^Html_Conv, raw: string) -> (idx: i32, frag: string) {
	raw := trim_ws(raw)
	if len(raw) == 0 {return -1, ""}
	if raw[0] == '#' {
		f := pct_decode(&c.scratch, raw[1:])
		if len(f) == 0 || len(f) > HTML_ID_CAP || has_ctl(f) || c.out.str_bytes + len(f) > HTML_STR_CAP {return -1, ""}
		for b in transmute([]u8)f {if b == ')' || b == ' ' || b == '(' {return -1, ""}}
		c.out.str_bytes += len(f)
		s := clone(c, f)
		append(&c.frags, s, loc = HTML_LOC)
		return -2, s
	}
	// One res_add at the end: url and host are slices of scratch2 (the decoded
	// href), scratch (a built URL or a local path) or scratch3 (the host).
	d := pct_decode(&c.scratch2, raw)
	kind: Html_Res_Kind = .Link_Path
	url, host: string
	switch {
	case lower_prefix(d, "https://"), lower_prefix(d, "http://"), lower_prefix(d, "mailto:"):
		if has_ctl(d) {return -1, ""}
		kind = .Link_Url
		url = raw if lower_prefix(raw, "http") || lower_prefix(raw, "mailto:") else d
		if p := 8 if lower_prefix(d, "https://") else 7; d[p - 1] == '/' {
			host, _ = url_host(&c.scratch3, d[p:])
		}
	case len(d) >= 2 && d[0] == '/' && d[1] == '/':
		if has_ctl(d) {return -1, ""}
		kind = .Link_Url
		host, _ = url_host(&c.scratch3, d[2:])
		clear(&c.scratch)
		buf_str(&c.scratch, "https:")
		buf_str(&c.scratch, d)
		url = string(c.scratch[:])
	case lower_prefix(d, "file:///"):
		url = local_path(c, raw[8:] if lower_prefix(raw, "file:///") else d[8:])
	case has_scheme(d):
		return -1, "" // javascript:, vbscript:, data:, file://host, any other scheme
	case:
		url = local_path(c, raw)
	}
	if len(url) == 0 {return -1, ""}
	return res_add(c, kind, url, host, "", 0, 0), ""
}

// `letters:` -- a scheme, not a drive letter (`C:` is one letter).
@(private = "file")
@(optimization_mode = "favor_size")
has_scheme :: proc(d: string) -> bool {
	for i in 0 ..< len(d) {
		b := d[i] | 32
		if d[i] == ':' {return i >= 2}
		if !(b >= 'a' && b <= 'z' || i > 0 && (d[i] >= '0' && d[i] <= '9' || d[i] == '+' || d[i] == '-' || d[i] == '.')) {return false}
	}
	return false
}

// An image source: always a resource (so the placeholder can say why), unless
// the caps are hit.
@(private = "file")
@(optimization_mode = "favor_size")
image_res :: #force_no_inline proc(c: ^Html_Conv, raw, alt: string, w, h: int) -> i32 {
	raw := trim_ws(raw)
	// One res_add at the end, as in link_target: refused unless a case says otherwise.
	d := pct_decode(&c.scratch2, raw)
	kind: Html_Res_Kind = .Image_Refused
	url, host, fetch: string
	fbuf: [HTML_HREF_CAP + 8]u8
	switch {
	case lower_prefix(d, "data:"):
		url = "data:" // not an image
		if raw == HTML_DATA_OVER {
			url = HTML_DATA_LARGE
		} else if len(d) > 5 && lower_prefix(d, "data:image/") {kind, url = .Image_Data, raw}
	case lower_prefix(d, "https://"), len(d) >= 2 && d[0] == '/' && d[1] == '/':
		if has_ctl(d) {break}
		port: string
		host, port = url_host(&c.scratch3, d[8:] if d[0] != '/' else d[2:])
		clear(&c.scratch)
		if d[0] == '/' {buf_str(&c.scratch, "https:")}
		buf_str(&c.scratch, d)
		url = string(c.scratch[:])
		if (port == "" || port == "443") && !host_is_literal_or_local(host) {
			kind = .Image_Remote
			// The raw form, when it spells the scheme (or `//`) itself. A prefix that
			// was encoded (`%2F%2Fhost`) has no raw URL to give; the decoded one is
			// fetched then. Either way http_fetch runs every host rule on what it gets.
			fetch = url
			if lower_prefix(raw, "https://") {
				fetch = raw
			} else if len(raw) >= 2 && raw[0] == '/' && raw[1] == '/' && len(raw) + 6 <= len(fbuf) {
				copy(fbuf[:], "https:")
				copy(fbuf[6:], raw)
				fetch = string(fbuf[:len(raw) + 6])
			}
		}
	case lower_prefix(d, "http://"):
		url = d
		host, _ = url_host(&c.scratch3, d[7:])
	case lower_prefix(d, "file:///"):
		url = local_path(c, raw[8:] if lower_prefix(raw, "file:///") else d[8:])
		if len(url) > 0 {kind = .Image_Local}
	case lower_prefix(d, "file://"):
		// `file://host/share/x.png` is `\\host\share\x.png`: a local image
		// resource, which the image door reads only on an allowed server.
		src := raw[7:] if lower_prefix(raw, "file://") else d[7:]
		if len(src) + 2 <= len(fbuf) {
			copy(fbuf[:], "//")
			copy(fbuf[2:], src)
			url = local_path(c, string(fbuf[:len(src) + 2]), true)
			if len(url) > 0 {kind = .Image_Local}
		}
	case has_scheme(d):
	case:
		url = local_path(c, raw, true)
		if len(url) > 0 {kind = .Image_Local}
	}
	return res_add(c, kind, url, host, alt, w, h, fetch)
}

// The payload of an Image_Data url (`data:image/...[;base64],...`), decoded: the
// URL standard's forgiving base64 when the header ends `;base64` (ASCII whitespace
// skipped, at most two `=` at the end), percent-decoding otherwise. ok false on a
// malformed payload. Pure; the image worker calls it, so a
// payload is never decoded on the main thread.
@(optimization_mode = "favor_size")
html_data_url_bytes :: proc(url: string, allocator := context.allocator) -> (b: []u8, ok: bool) {
	comma := -1
	for i in 0 ..< len(url) {if url[i] == ',' {comma = i;break}}
	if comma < 0 || !ascii_lower_prefix(transmute([]u8)url, "data:") {return nil, false}
	head, body := url[:comma], url[comma + 1:]
	out := make([dynamic]u8, 0, len(body), allocator)
	if len(head) >= 7 && ascii_lower_prefix(transmute([]u8)head[len(head) - 7:], ";base64") {
		acc, n, pad := u32(0), 0, 0
		for c in transmute([]u8)body {
			v: u32
			switch {
			case is_space(c):
				continue
			case c == '=':
				pad += 1
				continue
			case pad > 0:
				delete(out)
				return nil, false // data after the padding
			case c >= 'A' && c <= 'Z':
				v = u32(c - 'A')
			case c >= 'a' && c <= 'z':
				v = u32(c - 'a' + 26)
			case c >= '0' && c <= '9':
				v = u32(c - '0' + 52)
			case c == '+':
				v = 62
			case c == '/':
				v = 63
			case:
				delete(out)
				return nil, false
			}
			acc = acc << 6 | v
			n += 1
			if n % 4 == 0 {append(&out, u8(acc >> 16), u8(acc >> 8), u8(acc))}
		}
		switch n % 4 {
		case 1:
			delete(out)
			return nil, false
		case 2:
			append(&out, u8(acc >> 4))
		case 3:
			append(&out, u8(acc >> 10), u8(acc >> 2))
		}
		if pad > 2 || (pad > 0 && (n + pad) % 4 != 0) {
			delete(out)
			return nil, false
		}
	} else {
		hexv :: proc(b: u8) -> int {
			switch {
			case b >= '0' && b <= '9':
				return int(b - '0')
			case (b | 32) >= 'a' && (b | 32) <= 'f':
				return int((b | 32) - 'a' + 10)
			}
			return -1
		}
		for i := 0; i < len(body); i += 1 {
			if body[i] == '%' && i + 2 < len(body) {
				if h, l := hexv(body[i + 1]), hexv(body[i + 2]); h >= 0 && l >= 0 {
					append(&out, u8(h * 16 + l))
					i += 2
					continue
				}
			}
			append(&out, body[i])
		}
	}
	return out[:], true
}

@(private = "file")
@(optimization_mode = "favor_size")
dim :: proc(s: string) -> int {
	v, n := 0, 0
	for n < len(s) && s[n] >= '0' && s[n] <= '9' && n < 6 {
		v = v * 10 + int(s[n] - '0')
		n += 1
	}
	if n == 0 || (n < len(s) && s[n:] != "px") {return 0}
	return v
}

@(private = "file")
@(optimization_mode = "favor_size")
on_img :: proc(c: ^Html_Conv) {
	tok := &c.tz.tok
	src := tok.attrs[.Src]
	if .Src not_in tok.has && .Srcset in tok.has {
		ss := tok.attrs[.Srcset]
		i := 0
		for i < len(ss) && (is_space(ss[i]) || ss[i] == ',') {i += 1}
		j := i
		for j < len(ss) && !is_space(ss[j]) && ss[j] != ',' {j += 1}
		src = ss[i:j]
	}
	// alt: `]`, `|` and newlines become spaces (it sits inside ![...]).
	clear(&c.scratch)
	for b in transmute([]u8)tok.attrs[.Alt] {buf_byte(&c.scratch, ' ' if b == ']' || b == '|' || b == '\n' || b == '[' else b)}
	alt := clone(c, string(c.scratch[:]))
	defer str_free(alt)
	em := need_cell(c)
	if len(src) == 0 {
		em_text(c, em, alt)
		return
	}
	w, h := dim(tok.attrs[.Width]), dim(tok.attrs[.Height])
	idx := image_res(c, src, alt, w, h)
	if idx < 0 {
		em_text(c, em, alt)
		return
	}
	// Hoist: the paragraph closes, the image is its own block, text resumes.
	if len(em.label) > 0 {em_flush_label(c, em)}
	if len(em.code) > 0 {em_flush_code(c, em)}
	space := em.space
	em_end_block(c, em)
	em_begin_block(c, em, .Raw)
	when HTML_INTENT {
		intent_kind(c, .Image)
		intent_run(c, alt, {})
	}
	if em.tbl != nil {
		buf_byte(em.buf, 0x03)
		if len(alt) > 0 {
			buf_byte(em.buf, '*')
			put_esc(em.buf, alt)
			buf_byte(em.buf, '*')
		}
		buf_byte(em.buf, 0x04)
	}
	put(em.buf, "![")
	put(em.buf, alt)
	if w > 0 {
		buf_byte(em.buf, '|')
		put_int(em.buf, w)
		if h > 0 {
			buf_byte(em.buf, 'x')
			put_int(em.buf, h)
		}
	}
	put(em.buf, "](nwt:")
	put_int(em.buf, int(idx))
	buf_byte(em.buf, ')')
	em.line_content = true
	em_end_block(c, em)
	em.space = space
	if c.inl.link != -1 && len(c.inl.fallback) == 0 {
		r := &c.out.res[idx]
		c.inl.fallback = r.alt if len(r.alt) > 0 else r.host
	}
}

@(private = "file")
@(optimization_mode = "favor_size")
link_close :: proc(c: ^Html_Conv) {
	if c.inl.link == -1 {return}
	em := cur_em(c)
	// A permalink mark (`<a class="headerlink" href="#x">¶</a>`, what doc tools
	// put after each heading) is a widget for a browser's hover, not text: the
	// reader drops it. The heading keeps its anchor.
	if c.inl.link == -2 {
		switch string(em.label[:]) {
		case "¶", "#", "§", "🔗":
			clear(&em.label)
			em.label_space = false
		}
	}
	if len(em.label) > 0 {em_flush_label(c, em)}
	if !c.inl.link_wrote && len(c.inl.fallback) > 0 {
		// An image-only link: a one-line link paragraph under the image, labeled
		// with the alt text, else the host, else "Link".
		em_end_block(c, em)
		em_piece(c, em, .Link, c.inl.fallback)
		em_end_block(c, em)
	}
	c.inl.link = -1
	c.inl.frag = ""
	c.inl.fallback = ""
	c.inl.link_wrote = false
}

// --- tokens -----------------------------------------------------------------------

@(private = "file")
inc :: #force_inline proc(v: ^u8) {if v^ < HTML_INLINE_SAT {v^ += 1}}
@(private = "file")
dec :: #force_inline proc(v: ^u8) {if v^ > 0 {v^ -= 1}}

@(private = "file")
@(optimization_mode = "favor_size")
fmt_counter :: proc(c: ^Html_Conv, t: Html_Tag) -> ^u8 {
	i := &c.inl
	#partial switch t {
	case .B, .Strong:
		return &i.bold
	case .I, .Em, .Cite, .Dfn, .Var:
		return &i.ital
	case .S, .Strike, .Del:
		return &i.strike
	case .U, .Ins:
		return &i.under
	case .Mark:
		return &i.mark
	case .Sub:
		return &i.sub
	case .Sup:
		return &i.sup
	case .Kbd:
		return &i.kbd
	}
	return &i.code
}

@(private = "file")
@(optimization_mode = "favor_size")
on_text :: #force_no_inline proc(c: ^Html_Conv, s: string) {
	if c.skip_text {return}
	if c.in_title {
		for b in transmute([]u8)s {
			if len(c.title) >= HTML_ALT_CAP {break}
			if is_space(b) {
				if len(c.title) > 0 && c.title[len(c.title) - 1] != ' ' {buf_byte(&c.title, ' ')}
			} else {
				buf_byte(&c.title, b)
			}
		}
		return
	}
	n := 0
	for b in transmute([]u8)s {if !is_space(b) {n += 1}}
	c.text_len += n
	if c.noscript > 0 {c.ns_text += n}
	if c.pre {
		s := s
		if !c.pre_any && len(s) > 0 && s[0] == '\n' {s = s[1:]}
		c.pre_any = true
		buf_str(&c.pre_buf, s)
		return
	}
	if c.tdepth > 0 && !c.tables[c.tdepth - 1].in_cell {
		all := true
		for b in transmute([]u8)s {if !is_space(b) {all = false;break}}
		if all {return}
	}
	em_text(c, need_cell(c), s)
}

@(private = "file")
@(optimization_mode = "favor_size")
on_start :: #force_no_inline proc(c: ^Html_Conv) {
	tok := &c.tz.tok
	tag := html_tag_of(tok.name)
	cls := tag_class(tag)
	unknown_block := false
	if tag == .Unknown {
		// Unknown elements: inline when html_format says the name is inline, or
		// when it is namespaced (`o:p` in Word's HTML); otherwise a block break.
		// Never pushed, so an end tag can never match some other unknown element.
		named := false
		for b in transmute([]u8)tok.name {if b == ':' {named = true}}
		unknown_block = !(named || html_is_inline(tok.name))
		cls = .Inline
	}
	if c.pre {
		// Inside <pre> every tag is ignored except <br>, the info word on a first
		// <code>, and what drops content.
		switch {
		case tag == .Br:
			buf_byte(&c.pre_buf, '\n')
		case tag == .Code && len(c.pre_buf) == 0:
			pre_take_info(c, tok.attrs[.Class])
		case cls == .Drop && !tok.self_closing:
			c.drop_tag, c.drop_nest = tag, 1
		}
		return
	}
	if tag == .Script {
		c.saw_script = true
		if c.script_at == 0 {c.script_at = tok.src + 1}
	}
	if tag == .Noscript {c.noscript += 1}
	if .Id in tok.has {anchor(c, tok.attrs[.Id], !unknown_block && (cls == .Inline || cls == .Format || tag == .A || tag == .Img || tag == .Br || tag == .Input))}
	if unknown_block {
		em_end_block(c, cur_em(c))
		return
	}
	switch cls {
	case .Void:
		return
	case .Drop:
		if !tok.self_closing {c.drop_tag, c.drop_nest = tag, 1}
		return
	case .Raw:
		if tag == .Title {
			if !c.title_done && c.depth < 3 {c.in_title = true} else {c.skip_text = true}
		}
		return
	case .Format:
		inc(fmt_counter(c, tag))
		return
	case .Inline:
		// A button is a box of its own: its label never runs into the text or the
		// next button around it (`<button>Accept</button><button>Reject</button>`).
		if tag == .Button {cur_em(c).space = true}
		return
	case .Block, .Special:
	}
	tbl := &c.tables[c.tdepth - 1] if c.tdepth > 0 else nil
	if tbl != nil && tbl.in_cell && tag_is_cell_block(tag) {tbl.has_block = true}
	#partial switch tag {
	case .Table, .Caption, .Tr, .Td, .Th, .Thead, .Tbody, .Tfoot:
		table_tag(c, tag, false)
		return
	case .A:
		link_close(c)
		// Two links with nothing between (a minified nav, `<a>x</a><a>y</a>`) are
		// two words to a reader: with no CSS to space them they read "xy".
		if em := cur_em(c); em.link_end > 0 && em.link_end == len(em.buf) {em.space = true}
		if .Name in tok.has {anchor(c, tok.attrs[.Name], true)}
		if .Href in tok.has {
			c.inl.link, c.inl.frag = link_target(c, tok.attrs[.Href])
		}
		return
	case .Q:
		inc(&c.inl.q)
		em_word(c, need_cell(c), "“")
		return
	case .Br:
		em := need_cell(c)
		if em.blk == .Heading {em.space = true;return}
		if em.blk == .None {return}
		if len(em.label) > 0 {em_flush_label(c, em)}
		if len(em.code) > 0 {em_flush_code(c, em)}
		em.space = false
		em_piece(c, em, .Raw, "<br>")
		return
	case .Img:
		on_img(c)
		return
	case .Input:
		em := cur_em(c)
		if len(tok.attrs[.Type]) == 8 && lower_prefix(tok.attrs[.Type], "checkbox") && em.ncont > 0 && em.blk == .None {
			ct := &em.cont[em.ncont - 1]
			// One box per item, and only before its text: a box after text, or a
			// second box, is not the item's task state (the preview draws it as text).
			if !ct.quote && ct.first && int(ct.mlen) + 4 <= len(ct.marker) && ct.marker[ct.mlen - 2] != ']' && len(em.code) == 0 && len(em.label) == 0 {
				copy(ct.marker[ct.mlen:], "[x] " if .Checked in tok.has else "[ ] ")
				ct.mlen += 4
			}
		}
		return
	case .Hr:
		em := need_cell(c)
		if p := open_in_scope(c, .P); p > 0 {pop_to(c, p)}
		em_begin_block(c, em, .Raw)
		put(em.buf, "***")
		em.line_content = true
		em_end_block(c, em)
		when HTML_INTENT {intent_kind(c, .Rule)}
		return
	}
	// Everything left is a block on the stack. Outside a cell in a table it is
	// ignored (a <form> around rows, say): the rows are what matter.
	if tbl != nil && !tbl.in_cell {
		tbl.loose += 1
		cur_em(c).space = true
		return
	}
	if c.depth >= HTML_MAX_DEPTH {
		c.overflow += 1
		em_end_block(c, cur_em(c))
		return
	}
	// A block start closes an open <p>.
	if p := open_in_scope(c, .P); p > 0 {pop_to(c, p)}
	#partial switch tag {
	case .H1, .H2, .H3, .H4, .H5, .H6:
		h: i32 = 0
		for ht := Html_Tag(.H1); ht <= .H6; ht += Html_Tag(1) {h = max(h, open_in_scope(c, ht))}
		if h > 0 {pop_to(c, h)}
	case .Li:
		if li := open_in_scope(c, .Li); li > 0 && li > c.list_top && item_closes(c, li) {pop_to(c, li)}
		if c.list_top <= table_base(c) {
			e := push(c, .Ul)
			if e != nil {
				e.implied = true
				e.prev_list = c.list_top
				c.list_top = i32(c.depth)
			}
		}
	case .Dt, .Dd:
		dl := open_in_scope(c, .Dl)
		x := max(open_in_scope(c, .Dt), open_in_scope(c, .Dd))
		if x > dl && item_closes(c, x) {pop_to(c, x)}
	}
	em := need_cell(c)
	em_end_block(c, em)
	c.blk_src = tok.src + 1
	e := push(c, tag)
	if e == nil {return}
	#partial switch tag {
	case .Ul, .Ol, .Menu:
		e.prev_list = c.list_top
		c.list_top = i32(c.depth)
		e.ordered = tag == .Ol
		e.num = 1
		if tag == .Ol && .Start in tok.has {
			v, neg, n := 0, false, 0
			st := tok.attrs[.Start]
			if len(st) > 0 && st[0] == '-' {neg, n = true, 1}
			for n < len(st) && st[n] >= '0' && st[n] <= '9' && v < 100_000_000 {v = v * 10 + int(st[n] - '0');n += 1}
			e.num = 0 if neg else i32(v)
		}
	case .Li:
		c.item_depth += 1
		mk: [16]u8
		n := 2
		if c.list_top > 0 && c.stack[c.list_top - 1].ordered {
			l := &c.stack[c.list_top - 1]
			n = itoa(mk[:], min(int(l.num), 999_999_999)) // a marker has at most nine digits
			mk[n] = '.'
			mk[n + 1] = ' '
			n += 2
			l.num += 1
		} else {
			mk[0], mk[1] = '-', ' '
		}
		e.cont = em_push_cont(em, false, string(mk[:n]), n)
	case .Blockquote:
		c.quote_depth += 1
		e.cont = em_push_cont(em, true, "", 0)
	case .Dt:
		e.bold = c.inl.bold < HTML_INLINE_SAT
		inc(&c.inl.bold)
	case .H1, .H2, .H3, .H4, .H5, .H6:
		em.pend_heading = int(tag - .H1) + 1
	case .Pre, .Xmp, .Listing, .Plaintext:
		c.pre = true
		c.pre_any = false
		c.pre_ilen = 0
		clear(&c.pre_buf)
		pre_take_info(c, tok.attrs[.Class])
	}
}

@(private = "file")
@(optimization_mode = "favor_size")
on_end :: #force_no_inline proc(c: ^Html_Conv) {
	tok := &c.tz.tok
	tag := html_tag_of(tok.name)
	cls := tag_class(tag)
	if tag == .Unknown {
		named := false
		for b in transmute([]u8)tok.name {if b == ':' {named = true}}
		if named || html_is_inline(tok.name) {return}
		if !c.pre {em_end_block(c, cur_em(c))}
		return
	}
	switch cls {
	case .Format:
		if !c.pre {
			if tag == .Code || tag == .Tt || tag == .Samp {
				dec(&c.inl.code)
				if c.inl.code == 0 {
					em := cur_em(c)
					if len(em.code) > 0 {em_flush_code(c, em)}
				}
			} else {
				dec(fmt_counter(c, tag))
			}
		}
		return
	case .Raw:
		if tag == .Title {
			if c.in_title {c.title_done = true}
			c.in_title = false
			c.skip_text = false
		}
		if tag == .Script && c.script_at > 0 {
			// The reader's position, past `</script>`: a skipped body has no token
			// of its own, so the end tag's `src` is where the body began.
			c.script_len += max(0, html_in_pos(&c.tz.inp) - (c.script_at - 1))
			c.script_at = 0
		}
		return
	case .Inline, .Void, .Drop:
		if tag == .Button {cur_em(c).space = true}
		if tag == .Noscript && c.noscript > 0 {c.noscript -= 1}
		return
	case .Block, .Special:
	}
	if c.pre && tag != .Pre && tag != .Xmp && tag != .Listing {
		// end tags of other elements inside <pre>: only those that close it matter
		if c.top[u8(tag)] == 0 {return}
	}
	#partial switch tag {
	case .Table, .Caption, .Tr, .Td, .Th, .Thead, .Tbody, .Tfoot:
		table_tag(c, tag, true)
		return
	case .A:
		link_close(c)
		return
	case .Q:
		if c.inl.q > 0 {
			dec(&c.inl.q)
			em_word(c, need_cell(c), "”")
		}
		return
	case .Br:
		// </br> is <br>, as the standard says
		em := cur_em(c)
		if em.blk == .Para {em.space = false;em_piece(c, em, .Raw, "<br>")}
		return
	case .Img, .Input, .Hr:
		return
	}
	if c.overflow > 0 {
		c.overflow -= 1
		return
	}
	if x := open_in_scope(c, tag); x > 0 {
		pop_to(c, x)
	} else if c.tdepth > 0 && c.tables[c.tdepth - 1].loose > 0 {
		// The end of a block that was ignored at its start: its last word and the next one
		// are not one word (`<table><pre>a</pre><b>c</b>`).
		c.tables[c.tdepth - 1].loose -= 1
		cur_em(c).space = true
	} else if tag == .P {
		em_end_block(c, cur_em(c)) // `</p>` with none open: an empty paragraph break
	}
	c.blk_src = 0 // text after a block's end is not that block's
}

@(private = "file")
@(optimization_mode = "favor_size")
out_bytes :: proc(c: ^Html_Conv) -> int {
	n := len(c.out.md) + len(c.pre_buf) + len(c.lift_buf)
	for k in 0 ..< c.tdepth {n += len(c.tables[k].buf)}
	return n
}

@(private = "file")
@(optimization_mode = "favor_size")
notice :: proc(c: ^Html_Conv, text: string) {
	em := &c.em
	em_begin_block(c, em, .Para)
	when HTML_INTENT {
		intent_kind(c, .Notice)
		intent_run(c, text, {})
	}
	put_esc(em.buf, text)
	em.line_content = true
	em_end_block(c, em)
}

// Convert HTML to the shadow Markdown and its side tables. Streams `read` in
// 64 KB blocks and polls `cancel` once per block: false = canceled (out is
// then partial and must be destroyed). A refused read ends the conversion with
// truncated = .Read_Fault and still returns true. Never recursive; memory is
// bounded by the caps.
@(optimization_mode = "favor_size")
html_to_md :: proc(read: Html_Reader_Source, limits: Html_Limits, cancel: ^bool, out: ^Html_Out) -> bool {
	c := new(Html_Conv, loc = HTML_LOC)
	defer {
		html_tokenizer_destroy(&c.tz)
		for &t in c.tables {
			for m in t.marks {str_free(m.s)} // a canceled run leaves marks uncommitted
			dyn_free(&t.buf)
			dyn_free(&t.cells)
			dyn_free(&t.rows)
			dyn_free(&t.marks)
			dyn_free(&t.em.label)
			dyn_free(&t.em.code)
		}
		dyn_free(&c.em.label)
		dyn_free(&c.em.code)
		dyn_free(&c.pre_buf)
		dyn_free(&c.title)
		dyn_free(&c.first_text)
		for s in c.pending {str_free(s)}
		dyn_free(&c.pending)
		for s in c.frags {str_free(s)}
		dyn_free(&c.frags)
		for s in c.lift_ids {str_free(s)} // a canceled run leaves lifts unwritten
		dyn_free(&c.lift_ids)
		dyn_free(&c.lift_buf)
		dyn_free(&c.lifts)
		dyn_free(&c.scratch)
		dyn_free(&c.scratch2)
		dyn_free(&c.scratch3)
		dyn_free(&c.flushbuf)
		dyn_free(&c.flushcode)
		free(c, loc = HTML_LOC)
	}
	c.out = out
	c.lim = limits
	if c.lim.src_cap <= 0 {c.lim.src_cap = HTML_SRC_CAP}
	if c.lim.out_cap <= 0 {c.lim.out_cap = HTML_OUT_CAP}
	c.inl.link = -1
	c.em.buf = &out.md
	html_tokenizer_init(&c.tz, read, c.lim.src_cap, cancel)
	tz := &c.tz
	for html_next(tz) {
		tok := &tz.tok
		c.src = tok.src
		if c.drop_nest > 0 {
			if tok.name == html_tag_name(c.drop_tag) {
				if tok.kind == .Start && !tok.self_closing {c.drop_nest += 1}
				if tok.kind == .End {c.drop_nest -= 1}
			}
			continue
		}
		switch tok.kind {
		case .Text:
			on_text(c, tok.text)
		case .Start:
			on_start(c)
		case .End:
			on_end(c)
		case .Eof:
		}
		if out_bytes(c) > c.lim.out_cap {
			out.truncated = .Output_Cap
			break
		}
	}
	if tz.inp.canceled {return false}
	cut := false
	if out.truncated == .None {
		switch {
		case tz.inp.fault:
			out.truncated = .Read_Fault
		case read.length > c.lim.src_cap:
			if c.lim.partial {cut = true} else {out.truncated = .Source_Cap}
		}
	}
	// Close everything: open elements (finishing tables and fences), the link.
	c.drop_nest = 0
	c.in_title = false
	c.src = min(read.length, c.lim.src_cap)
	pop_to(c, 1)
	link_close(c)
	em_end_block(c, &c.em)
	if len(c.lifts) > 0 {lift_flush(c)} // pop_to closed every item and quote, so this is a no-op
	for id in c.pending {commit(c, .Anchor, len(out.md), 0, c.src, id)}
	clear(&c.pending)
	body := len(out.md) > 0
	c.blk_src = 0
	switch {
	case out.truncated != .None:
		notice(c, HTML_NOTICE_CAP)
	case cut:
		notice(c, HTML_NOTICE_PARTIAL)
	case !body && c.saw_script:
		out.scripted_empty = true
		notice(c, HTML_NOTICE_SCRIPTED)
	case !body && len(c.title) == 0:
		notice(c, HTML_NOTICE_EMPTY)
	case body && c.saw_script && c.text_len <= HTML_PACKED_TEXT:
		if c.script_at > 0 {c.script_len += max(0, c.src - (c.script_at - 1))} // unclosed: to the end
		in_script := c.script_len >= HTML_PACKED_SCRIPT && c.script_len >= 32 * c.text_len
		fallback := c.ns_text > 0 && 2 * c.ns_text >= c.text_len
		out.script_packed = in_script || fallback
	}
	// The title: an H1 at the top, unless the first block is a heading saying
	// the same. Inserted at the end, so every shadow offset shifts by its length.
	// A packed page's notice goes above it, the first thing in Read.
	t := string(c.title[:])
	for len(t) > 0 && t[len(t) - 1] == ' ' {t = t[:len(t) - 1]}
	out.title = clone(c, t)
	want_title := len(t) > 0 && !out.scripted_empty && !(c.first_head && string(c.first_text[:]) == t)
	if want_title || out.script_packed {
		clear(&c.scratch)
		if out.script_packed {
			put_esc(&c.scratch, HTML_NOTICE_PACKED)
			buf_str(&c.scratch, "\n\n")
		}
		head_at := len(c.scratch)
		held := 0
		if want_title {
			buf_str(&c.scratch, "# ")
			for held < len(t) && len(c.scratch) - head_at < HTML_MD_HEADING {
				_, sz := utf8.decode_rune(transmute([]u8)t[held:])
				put_esc(&c.scratch, t[held:held + sz])
				held += sz
			}
			buf_str(&c.scratch, "\n\n" if body || len(out.md) > 0 else "\n")
		}
		bias := len(c.scratch)
		n := len(out.md)
		resize(&out.md, n + bias, loc = HTML_LOC)
		copy(out.md[bias:], out.md[:n])
		copy(out.md[:bias], c.scratch[:])
		for &m in out.smap {m.md += u32(bias)}
		for _, &v in out.anchors {v += u32(bias)}
		for &f in out.fences {f.start += u32(bias);f.end += u32(bias)}
		if want_title && head_at > 0 {inject_at(&out.smap, 0, Html_Map{0, u32(head_at)}, loc = HTML_LOC)}
		inject_at(&out.smap, 0, Html_Map{0, 0}, loc = HTML_LOC)
		when HTML_INTENT {
			// Each block injected at 0, the last one first: the notice ends up on top.
			ins :: proc(out: ^Html_Out, kind: Html_Intent_Kind, level: u8, text: string) {
				inject_at(&out.intent, 0, Html_Intent_Block{kind = kind, level = level, run_lo = u32(len(out.intent_runs)), run_hi = u32(len(out.intent_runs) + 1)}, loc = HTML_LOC)
				lo := u32(len(out.intent_text))
				append(&out.intent_text, text, loc = HTML_LOC)
				append(&out.intent_runs, Html_Intent_Run{lo = lo, hi = u32(len(out.intent_text))}, loc = HTML_LOC)
			}
			if want_title {ins(out, .Heading, 1, t[:held])}
			if out.script_packed {ins(out, .Notice, 0, HTML_NOTICE_PACKED)}
		}
	}
	if len(out.smap) == 0 || out.smap[0].md != 0 {inject_at(&out.smap, 0, Html_Map{0, 0}, loc = HTML_LOC)}
	return true
}
