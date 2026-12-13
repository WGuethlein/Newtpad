// Layer: base -- the HTML reader's tokenizer and character references (HTML
// reader spec §3.1, §3.4). Pure: no platform, no program.
//
// A forgiving tokenizer modelled on the HTML Living Standard's states, cut down
// to what a reader needs. It never fails: every byte sequence is some sequence of
// Text / Start / End tokens. It STREAMS its input through Html_In -- 64 KB blocks
// read on demand, `cancel` polled once per block -- so a 100 MB one-line file
// costs a 64 KB window, never a copy. Everything it stores is capped: a tag name
// at 64 bytes, each attribute at its own cap (the HTML_*_CAP constants), a text token at
// HTML_TEXT_CHUNK. A 10 MB attribute is scanned once and stored capped.
//
// Text it hands out is already normalised: character references decoded, CR and
// CRLF turned into LF, U+0000, the other C0 controls (except TAB, LF, FF) and
// invalid UTF-8 turned into U+FFFD. The converter never sees a raw byte it has to
// second-guess, and it may use C0 bytes as private markers.
package base

import "base:intrinsics"
import "base:runtime"
import "core:unicode/utf8"

HTML_BLOCK :: 64 * 1024 // one source read; `cancel` is polled once per read
HTML_TEXT_CHUNK :: 4096 // a Text token holds at most this many (normalised) bytes
HTML_NAME_CAP :: 64 // a longer tag name is stored as "" (an unknown element)
HTML_HREF_CAP :: 8 * 1024 // href, src (not data:), srcset
HTML_DATA_SRC_CAP :: 8 * 1024 * 1024 // one data: src
HTML_ALT_CAP :: 1024 // alt, title: truncated at a UTF-8 boundary
HTML_ID_CAP :: 256 // id, name, class: ignored when longer
HTML_SMALL_CAP :: 64 // start, type, checked, align, width, height

// Where the converter's bytes come from. `read` copies up to len(dst) bytes at
// `pos` and returns how many; fewer than asked for before `length` is a refused
// read (a changed file under a file source), which ends the conversion.
Html_Reader_Source :: struct {
	data:   rawptr,
	read:   proc(data: rawptr, pos: int, dst: []u8) -> int,
	length: int,
}

// A source over bytes in memory. `b` must outlive the conversion.
@(optimization_mode = "favor_size")
html_source_bytes :: proc(b: ^[]u8) -> Html_Reader_Source {
	rd :: proc(data: rawptr, pos: int, dst: []u8) -> int {
		s := (^[]u8)(data)^
		if pos >= len(s) {return 0}
		return copy(dst, s[pos:])
	}
	return {data = b, read = rd, length = len(b^)}
}

// A source over a piece table -- a worker's pt_view. A refused read (pt.fault)
// comes back short, which Html_In reports as a fault.
@(optimization_mode = "favor_size")
html_source_pt :: proc(pt: ^Piece_Table) -> Html_Reader_Source {
	rd :: proc(data: rawptr, pos: int, dst: []u8) -> int {
		pt := (^Piece_Table)(data)
		n := pt_read(pt, pos, dst)
		if pt_faulted(pt) {return min(n, len(dst) - 1)}
		return n
	}
	return {data = pt, read = rd, length = pt.length}
}

// The streaming input window. buf[p:n] is unread; buf[0] is source offset `base`.
Html_In :: struct {
	src:       Html_Reader_Source,
	limit:     int, // read no further than this source offset
	cancel:    ^bool,
	buf:       [HTML_BLOCK + 256]u8,
	p, n:      int,
	base:      int,
	read:      int, // source offset of the next byte to read
	fault:     bool,
	cancelled: bool,
}

// Make at least `need` unread bytes available (need <= 256), reading blocks as
// required. False when fewer remain before the limit, or on cancel or a fault.
@(optimization_mode = "favor_size")
html_in_fill :: proc(r: ^Html_In, need: int) -> bool {
	if r.n - r.p >= need {return true}
	if r.p > 0 {
		copy(r.buf[:], r.buf[r.p:r.n])
		r.n -= r.p
		r.base += r.p
		r.p = 0
	}
	for r.n - r.p < need && r.read < r.limit && !r.fault && !r.cancelled {
		if r.cancel != nil && intrinsics.atomic_load(r.cancel) {
			r.cancelled = true
			break
		}
		want := min(HTML_BLOCK, r.limit - r.read, len(r.buf) - r.n)
		if want <= 0 {break}
		got := r.src.read(r.src.data, r.read, r.buf[r.n:r.n + want])
		if got < want {
			r.fault = true
			got = max(got, 0)
		}
		r.n += got
		r.read += got
	}
	return r.n - r.p >= need
}

// The byte `k` past the cursor, or -1 at the end.
html_in_peek :: #force_inline proc(r: ^Html_In, k: int) -> int {
	if r.p + k >= r.n && !html_in_fill(r, k + 1) {return -1}
	return int(r.buf[r.p + k])
}

// The same, out of line: for the paths that run once per `<` or `&`, not once
// per byte (references, comments, raw-text ends, tag starts).
@(private = "file")
@(optimization_mode = "favor_size")
peek_cold :: #force_no_inline proc(r: ^Html_In, k: int) -> int {return html_in_peek(r, k)}

html_in_pos :: #force_inline proc(r: ^Html_In) -> int {return r.base + r.p}

Html_Tok_Kind :: enum u8 {
	Eof,
	Text,
	Start,
	End,
}

// The attributes a reader stores. Every other attribute is scanned and dropped.
Html_Attr :: enum u8 {
	Href,
	Src,
	Srcset,
	Alt,
	Title,
	Id,
	Name,
	Start,
	Type,
	Checked,
	Class,
	Align,
	Width,
	Height,
}

@(private = "file")
HTML_ATTR_NAMES := [Html_Attr]string {
	.Href    = "href",
	.Src     = "src",
	.Srcset  = "srcset",
	.Alt     = "alt",
	.Title   = "title",
	.Id      = "id",
	.Name    = "name",
	.Start   = "start",
	.Type    = "type",
	.Checked = "checked",
	.Class   = "class",
	.Align   = "align",
	.Width   = "width",
	.Height  = "height",
}

Html_Token :: struct {
	kind:         Html_Tok_Kind,
	name:         string, // lowercased; "" when longer than HTML_NAME_CAP
	self_closing: bool,
	src:          int, // source offset of the token's first byte
	text:         string, // Text only
	attrs:        [Html_Attr]string,
	has:          bit_set[Html_Attr], // present and stored
	over:         bit_set[Html_Attr], // present, but longer than its cap: not stored
}

@(private = "file")
Html_Raw :: enum u8 {
	None,
	Skip, // script, style, iframe, noembed, noframes, textarea: content dropped
	Rcdata, // title: references decoded
	Rawtext, // xmp: verbatim
	Plaintext, // the rest of the file is text
}

// The raw-text elements, in Html_Raw order after the six Skip ones: RAW_NAMES[6:]
// are Rcdata, Rawtext, Plaintext.
@(rodata, private = "file")
RAW_NAMES := [9]string{"script", "style", "iframe", "noembed", "noframes", "textarea", "title", "xmp", "plaintext"}

Html_Tokenizer :: struct {
	inp:      Html_In,
	tok:      Html_Token,
	text:     [dynamic]u8,
	abuf:     [Html_Attr][dynamic]u8,
	namebuf:  [HTML_NAME_CAP]u8, // an attribute's name
	tagbuf:   [HTML_NAME_CAP]u8, // the tag's name (tok.name points here)
	raw:      Html_Raw,
	raw_name: string, // the element whose end tag ends raw mode
	cr:       bool, // the last text byte was a CR written as LF (CRLF across chunks)
}

// Every byte-buffer append in the tokenizer and the converter goes through these
// two. A direct `append` carries its own 48-byte Source_Code_Location record per
// call site; through here there is one per helper.
@(private)
buf_byte :: proc(b: ^[dynamic]u8, c: u8) {append(b, c, loc = HTML_LOC)}
@(private)
buf_str :: #force_no_inline proc(b: ^[dynamic]u8, s: string) {append(b, s, loc = HTML_LOC)}

// The one location every allocator call of the reader reports. A global, so each
// call passes its address: a constant would be one more 48-byte record per site.
@(private, rodata)
HTML_LOC := runtime.Source_Code_Location{file_path = #file, procedure = "html reader"}

// `delete`, out of line: one call per site, not an inlined free and its record.
@(private)
dyn_free :: #force_inline proc(a: ^[dynamic]$T) {dyn_free_raw((^runtime.Raw_Dynamic_Array)(a), size_of(T))}

@(private)
dyn_free_raw :: #force_no_inline proc(a: ^runtime.Raw_Dynamic_Array, elem: int) {
	runtime.mem_free_with_size(a.data, a.cap * elem, a.allocator, HTML_LOC)
}

@(private)
str_free :: #force_no_inline proc(s: string) {
	runtime.mem_free_with_size(raw_data(s), len(s), context.allocator, HTML_LOC)
}

@(optimization_mode = "favor_size")
html_tokenizer_init :: proc(t: ^Html_Tokenizer, src: Html_Reader_Source, limit: int, cancel: ^bool) {
	t.inp.src = src
	t.inp.limit = min(limit, src.length)
	t.inp.cancel = cancel
}

@(optimization_mode = "favor_size")
html_tokenizer_destroy :: proc(t: ^Html_Tokenizer) {
	dyn_free(&t.text)
	for &b in t.abuf {dyn_free(&b)}
}

@(private = "file")
is_ws :: #force_inline proc(c: int) -> bool {return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f'}
@(private = "file")
is_alpha :: #force_inline proc(c: int) -> bool {return (c | 32) >= 'a' && (c | 32) <= 'z'}
// Does `<` followed by c1 open a start tag? Only an ASCII letter does: `a < b`,
// `<3` and `<=` are text. One answer, for the tag switch and the text scan.
@(private = "file")
tag_open :: #force_inline proc(c1: int) -> bool {return is_alpha(c1)}
@(private = "file")
is_alnum :: #force_inline proc(c: int) -> bool {return is_alpha(c) || (c >= '0' && c <= '9')}

// Append rune `r` to `b` as UTF-8, with the tokenizer's normalisation.
@(private = "file")
@(optimization_mode = "favor_size")
put_rune :: proc(b: ^[dynamic]u8, r: rune) {
	r := r
	if r == 0 || r > 0x10FFFF || (r >= 0xD800 && r <= 0xDFFF) {r = utf8.RUNE_ERROR}
	bytes, n := utf8.encode_rune(r)
	buf_str(b, string(bytes[:n]))
}

// Copy one source character at the cursor into `b`, normalised: CR/CRLF -> LF,
// C0 controls other than TAB/LF/FF and invalid UTF-8 -> U+FFFD. Advances.
@(private = "file")
@(optimization_mode = "favor_size")
put_char :: proc(t: ^Html_Tokenizer, b: ^[dynamic]u8) {
	r := &t.inp
	c := r.buf[r.p]
	if c < 0x80 {
		r.p += 1
		switch {
		case c == '\r':
			buf_byte(b, '\n')
			if html_in_peek(r, 0) == '\n' {r.p += 1}
		case c < 0x20 && c != '\t' && c != '\n' && c != '\f':
			put_rune(b, utf8.RUNE_ERROR)
		case:
			append(b, c, loc = HTML_LOC) // inline: this is the per-byte path
		}
		return
	}
	html_in_fill(r, 4)
	ru, size := utf8.decode_rune(r.buf[r.p:r.n])
	if ru == utf8.RUNE_ERROR && size <= 1 {
		put_rune(b, utf8.RUNE_ERROR)
		r.p += 1
		return
	}
	buf_str(b, string(r.buf[r.p:r.p + size]))
	r.p += size
}

@(rodata, private = "file")
WIN1252 := [32]u16{0x20AC, 0, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, 0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0, 0x017D, 0, 0, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0, 0x017E, 0x0178}

// A character reference at the cursor (which is on `&`). On success it is
// consumed and its code point returned; otherwise nothing is consumed and the
// caller takes the `&` literally. Linear in the input; never recursive.
@(optimization_mode = "favor_size")
html_ref :: proc(r: ^Html_In, in_attr: bool) -> (cp: rune, ok: bool) {
	html_in_fill(r, 40)
	if peek_cold(r, 1) == '#' {
		k := 2
		hex := false
		if c := peek_cold(r, 2); c == 'x' || c == 'X' {hex, k = true, 3}
		v, digits := 0, 0
		any := false
		for {
			c := peek_cold(r, k)
			d := -1
			switch {
			case c >= '0' && c <= '9':
				d = c - '0'
			case hex && (c | 32) >= 'a' && (c | 32) <= 'f':
				d = (c | 32) - 'a' + 10
			}
			if d < 0 {break}
			any = true
			if digits > 0 || d != 0 { 	// leading zeros do not count toward the 8-digit rule
				digits += 1
				if digits <= 8 {v = v * (16 if hex else 10) + d}
			}
			k += 1
			if k > 200 {
				// A long digit run: consume what was read, so the peek window never
				// has to hold it. Only after a digit, so "nothing consumed" holds.
				r.p += k
				k = 0
			}
		}
		if !any {return 0, false}
		if peek_cold(r, k) == ';' {k += 1}
		r.p += k
		switch {
		case digits > 8, v == 0, v > 0x10FFFF, v >= 0xD800 && v <= 0xDFFF:
			return utf8.RUNE_ERROR, true
		case v < 0x20 && v != '\t' && v != '\n' && v != '\f':
			// As a raw C0 byte is (put_char): the converter's private markers
			// (0x02 0x03 0x04 in a cell buffer) must never come from the document.
			// `&#2;` in a table cell was written as `\|` (htmlfuzztest, T5).
			return utf8.RUNE_ERROR, true
		case v >= 0x80 && v <= 0x9F:
			w := WIN1252[v - 0x80]
			return w == 0 ? utf8.RUNE_ERROR : rune(w), true
		}
		return rune(v), true
	}
	// Named: an alphanumeric run, then `;`, or one of the legacy forms.
	name: [32]u8
	k := 1
	for k <= 32 {
		c := peek_cold(r, k)
		if !is_alnum(c) {break}
		name[k - 1] = u8(c)
		k += 1
	}
	if k == 1 || k > 32 {return 0, false}
	s := string(name[:k - 1])
	next := peek_cold(r, k)
	v := html_entity_lookup(s)
	if next == ';' {
		if v < 0 {return 0, false}
		r.p += k + 1
		return rune(v), true
	}
	// The legacy no-`;` forms amp lt gt quot nbsp copy reg, named by their code
	// points: each of these has exactly one name in the table.
	switch v {
	case 38, 60, 62, 34, 160, 169, 174:
		if in_attr && next == '=' {return 0, false}
		r.p += k
		return rune(v), true
	}
	return 0, false
}

// The bytes of a tag or attribute name at the cursor, lowercased: up to
// whitespace, `/`, `>` (and, for an attribute after its first byte, `=`).
// Returns false at EOF.
@(private = "file")
@(optimization_mode = "favor_size")
read_name :: proc(t: ^Html_Tokenizer, attr: bool, buf: []u8) -> (s: string, long: bool, ok: bool) {
	r := &t.inp
	n := 0
	for i := 0;; i += 1 {
		c := html_in_peek(r, 0)
		if c < 0 {return "", false, false}
		if is_ws(c) || c == '/' || c == '>' || (attr && c == '=' && i > 0) {break}
		if c >= 'A' && c <= 'Z' {c += 32}
		if n < len(buf) {buf[n] = u8(c)}
		n += 1
		r.p += 1
	}
	if n > len(buf) {return "", true, true}
	return string(buf[:n]), false, true
}

@(private = "file")
@(optimization_mode = "favor_size")
skip_ws :: proc(r: ^Html_In) -> int {
	for {
		c := html_in_peek(r, 0)
		if !is_ws(c) {return c}
		r.p += 1
	}
}

// Parse attributes up to and including `>`. Stores only the Html_Attr set, the
// first of each, capped. False when the file ends inside the tag.
@(private = "file")
@(optimization_mode = "favor_size")
read_attrs :: proc(t: ^Html_Tokenizer, store: bool) -> bool {
	r := &t.inp
	for {
		c := skip_ws(r)
		switch c {
		case -1:
			return false
		case '>':
			r.p += 1
			return true
		case '/':
			r.p += 1
			if html_in_peek(r, 0) == '>' {
				r.p += 1
				t.tok.self_closing = true
				return true
			}
			continue
		}
		name, long, ok := read_name(t, true, t.namebuf[:])
		if !ok {return false}
		which := -1
		if store && !long {
			for n, a in HTML_ATTR_NAMES {
				if n == name && a not_in t.tok.has && a not_in t.tok.over {
					which = int(a)
					break
				}
			}
		}
		c = skip_ws(r)
		if c != '=' {
			// A bare attribute (`checked`): present, with an empty value.
			if which >= 0 {
				a := Html_Attr(which)
				clear(&t.abuf[a])
				t.tok.has += {a}
			}
			continue
		}
		r.p += 1
		c = skip_ws(r)
		if c < 0 {return false}
		quote := 0
		if c == '"' || c == '\'' {
			quote = c
			r.p += 1
		}
		if which < 0 {
			// Not stored: scan to the end of the value, fast.
			for {
				if r.p >= r.n && !html_in_fill(r, 1) {return false}
				ch := int(r.buf[r.p])
				if quote != 0 ? ch == quote : (is_ws(ch) || ch == '>') {break}
				r.p += 1
			}
			if quote != 0 {r.p += 1}
			continue
		}
		a := Html_Attr(which)
		b := &t.abuf[a]
		clear(b)
		lim := HTML_SMALL_CAP
		#partial switch a {
		case .Href, .Src, .Srcset:
			lim = HTML_HREF_CAP
		case .Alt, .Title:
			lim = HTML_ALT_CAP
		case .Id, .Name, .Class:
			lim = HTML_ID_CAP
		}
		over := false
		for {
			if r.p >= r.n && !html_in_fill(r, 1) {return false}
			ch := int(r.buf[r.p])
			if quote != 0 ? ch == quote : (is_ws(ch) || ch == '>') {break}
			if over {
				r.p += 1
				continue
			}
			if ch == '&' {
				if cp, ok := html_ref(r, true); ok {
					put_rune(b, cp)
				} else {
					buf_byte(b, '&')
					r.p += 1
				}
			} else {
				put_char(t, b)
			}
			if len(b) > lim {
				if a == .Src && lim < HTML_DATA_SRC_CAP && len(b) >= 5 && ascii_lower_prefix(b[:], "data:") {
					lim = HTML_DATA_SRC_CAP
					continue
				}
				if a == .Alt || a == .Title {
					// Truncate at a UTF-8 boundary and keep scanning.
					k := lim
					for k > 0 && b[k] & 0xC0 == 0x80 {k -= 1}
					resize(b, k, loc = HTML_LOC)
				}
				over = true
			}
		}
		if quote != 0 {r.p += 1}
		if over && a == .Src && lim == HTML_DATA_SRC_CAP {
			// A data: image over 8 MB: keep HTML_DATA_OVER ("data:" and a control
			// byte, which put_char never lets through from the page), so the
			// converter says "too large to show", not "could not be shown".
			resize(b, 5, loc = HTML_LOC)
			append(b, HTML_DATA_OVER[5], loc = HTML_LOC)
			t.tok.has += {a}
		} else if over && a != .Alt && a != .Title {
			t.tok.over += {a}
			clear(b)
		} else {
			t.tok.has += {a}
		}
	}
}

@(optimization_mode = "favor_size")
ascii_lower_prefix :: proc(b: []u8, prefix: string) -> bool {
	if len(b) < len(prefix) {return false}
	for i in 0 ..< len(prefix) {
		c := b[i]
		if c >= 'A' && c <= 'Z' {c += 32}
		if c != prefix[i] {return false}
	}
	return true
}

// Skip to the end of a comment or bogus comment. `dash` = a real comment (ends
// at `-->`, or `<!-->` / `<!--->`); otherwise it ends at the next `>`. Unclosed:
// to the end of the file, as the standard has it.
@(private = "file")
@(optimization_mode = "favor_size")
skip_comment :: proc(r: ^Html_In, dash: bool) {
	dashes := 0
	if dash {
		if peek_cold(r, 0) == '>' {r.p += 1;return}
		if peek_cold(r, 0) == '-' && peek_cold(r, 1) == '>' {r.p += 2;return}
	}
	for {
		if r.p >= r.n && !html_in_fill(r, 1) {return}
		c := r.buf[r.p]
		r.p += 1
		if c == '>' && (!dash || dashes >= 2) {return}
		dashes = dashes + 1 if c == '-' else 0
	}
}

// Does the cursor (on `<`) start `</name` followed by whitespace, `/` or `>`?
@(private = "file")
@(optimization_mode = "favor_size")
at_end_tag :: proc(r: ^Html_In, name: string) -> bool {
	if peek_cold(r, 1) != '/' {return false}
	html_in_fill(r, len(name) + 3)
	for i in 0 ..< len(name) {
		c := peek_cold(r, 2 + i)
		if c >= 'A' && c <= 'Z' {c += 32}
		if c != int(name[i]) {return false}
	}
	c := peek_cold(r, 2 + len(name))
	return is_ws(c) || c == '/' || c == '>'
}

// Fill the next token into t.tok. False only at the end of the input.
@(optimization_mode = "favor_size")
html_next :: #force_no_inline proc(t: ^Html_Tokenizer) -> bool {
	r := &t.inp
	tok := &t.tok
	for {
		tok^ = {}
		tok.src = html_in_pos(r)
		if r.p >= r.n && !html_in_fill(r, 1) {return false}
		// Raw text: everything up to `</name`.
		if t.raw != .None {
			clear(&t.text)
			for len(t.text) < HTML_TEXT_CHUNK {
				if r.p >= r.n && !html_in_fill(r, 1) {break}
				c := r.buf[r.p]
				if c == '<' && t.raw != .Plaintext && at_end_tag(r, t.raw_name) {
					if len(t.text) > 0 {break}
					r.p += 2
					tok.name = t.raw_name
					tok.kind = .End
					if _, _, ok := read_name(t, false, t.tagbuf[:]); !ok {return false}
					t.raw = .None
					if !read_attrs(t, false) {return false}
					tok.name = t.raw_name
					return true
				}
				switch t.raw {
				case .Skip:
					r.p += 1
				case .Rcdata:
					if c == '&' {
						if cp, ok := html_ref(r, false); ok {put_rune(&t.text, cp);continue}
					}
					put_char(t, &t.text)
				case .Rawtext, .Plaintext, .None:
					put_char(t, &t.text)
				}
			}
			if len(t.text) == 0 {continue}
			tok.kind = .Text
			tok.text = string(t.text[:])
			return true
		}
		c := r.buf[r.p]
		if c == '<' {
			c1 := peek_cold(r, 1)
			switch {
			case tag_open(c1):
				r.p += 1
				name, long, ok := read_name(t, false, t.tagbuf[:])
				if !ok {return false}
				tok.kind = .Start
				tok.name = "" if long else name
				if !read_attrs(t, true) {return false}
				for i in 0 ..< len(Html_Attr) {
					a := Html_Attr(i)
					if a in tok.has {tok.attrs[a] = string(t.abuf[a][:])}
				}
				t.raw = .None
				for n, i in RAW_NAMES {
					if tok.name == n {
						t.raw = .Skip if i < 6 else Html_Raw(i - 4)
						t.raw_name = n // static: it survives the next token overwriting tagbuf
						break
					}
				}
				return true
			case c1 == '/':
				c2 := peek_cold(r, 2)
				switch {
				case is_alpha(c2):
					r.p += 2
					name, long, ok := read_name(t, false, t.tagbuf[:])
					if !ok {return false}
					tok.kind = .End
					tok.name = "" if long else name
					if !read_attrs(t, false) {return false}
					return true
				case c2 == '>':
					r.p += 3
					continue
				case c2 < 0:
				// `</` at the very end: text
				case:
					r.p += 2
					skip_comment(r, false)
					continue
				}
			case c1 == '!':
				if peek_cold(r, 2) == '-' && peek_cold(r, 3) == '-' {
					r.p += 4
					skip_comment(r, true)
				} else {
					r.p += 2
					skip_comment(r, false)
				}
				continue
			case c1 == '?':
				r.p += 2
				skip_comment(r, false)
				continue
			}
		}
		// Text, up to the next `<` that starts markup.
		clear(&t.text)
		for len(t.text) < HTML_TEXT_CHUNK {
			if r.p >= r.n && !html_in_fill(r, 1) {break}
			c = r.buf[r.p]
			if c == '<' && len(t.text) > 0 {
				c1 := peek_cold(r, 1)
				if tag_open(c1) || c1 == '/' || c1 == '!' || c1 == '?' {break}
			}
			if c == '&' {
				if cp, ok := html_ref(r, false); ok {put_rune(&t.text, cp);continue}
				buf_byte(&t.text, '&')
				r.p += 1
				continue
			}
			if c == '<' {
				buf_byte(&t.text, '<')
				r.p += 1
				continue
			}
			put_char(t, &t.text)
		}
		tok.kind = .Text
		tok.text = string(t.text[:])
		return true
	}
}
