// Layer: program -- the preview's CONTAINER PATH.
//
// The preview is still a flat list of per-line blocks; what this file adds is the
// answer to "which containers is this block inside". A block carries
// `cls.path` -- the blockquotes, list items and callouts that enclose it,
// outermost first -- and every container decision downstream reads that one
// answer: the block's indent and wrap width (md_cont_geometry), the quote bar,
// callout box and list indent guides (md_cont_draw), and the parity dump's tree
// (md_cont_dump_nodes). There is no whole-document tree.
//
// HOW THE PATH IS COMPUTED. CommonMark's container algorithm is a function of
// (the containers open after the previous line, this line), so it is stepped
// line by line exactly as the fence state is: md_ctx_step is pure, md_walk
// carries the result block to block, and every layout is keyed on the context it
// was built in (Md_Layout.in_ctx), so an edit above a block that changes its
// containers changes its key.
//
// THE LOOK-BACK BOUND. A walk enters the document partway down, so its first
// block needs the containers open above it. md_ctx_seed scans backwards for a
// RESET line -- a line whose containers are a function of itself alone: byte 0,
// or a non-blank line at column 0 that is not a `>` and cannot be a lazy
// continuation (it follows a blank line, or it is a heading, rule, fence or list
// marker). From the reset it steps forward to the entry. The scan is bounded by
// MD_CTX_LOOKBACK lines and MD_CTX_BUDGET bytes. BEYOND THE BOUND the context is
// UNKNOWN (exact = false) and the first block is read LOCALLY: quote markers from
// its own prefix, and list ancestry synthesized from its own indentation (one
// bullet per two columns -- the pre-batch-2 reading). It never inherits a
// container it could not see, so a callout further than the bound above the
// entry renders its body as a plain quote until the walk passes a reset line;
// that is the documented cost, never a confident wrong nesting.
package main

import fmt "src:say"
import "core:strings"
import base "src:base"
import plat "src:platform"

MD_MAX_NEST :: 8
MD_CTX_LOOKBACK :: 256
MD_CTX_BUDGET :: 64 * 1024

Md_Cont_Kind :: enum u8 {
	None,
	Quote,
	Bullet,
	Ordered,
	Task,
	Callout,
}

Md_Container :: struct {
	kind:  Md_Cont_Kind,
	first: bool, // opened on THIS line (cleared in the context carried onward)
	col:   u16, // the column this container's content starts at, in the source line
	mark:  u8, // list: '-', '*', '+' or '.', ')'; callout: Md_Callout index
	fold:  u8, // callout: 0, '+' or '-'
	// The byte offset of the line this container opened on, when the stepper was
	// told it (md_ctx_step's `at`); 0 otherwise. A folded callout's view state is
	// keyed on it (md_cont_folded), so a walk that enters mid-callout still knows
	// which callout it is in.
	at:    int,
}

Md_Path :: struct {
	e: [MD_MAX_NEST]Md_Container,
	n: u8,
}

// The containers open after a line, carried to the next one.
Md_Ctx :: struct {
	path:  Md_Path,
	para:  bool, // that line left a paragraph open, so a lazy continuation may follow
	exact: bool, // derived from a reset line within the look-back bound (see header)
	fndef: bool, // the last non-blank line was a footnote definition (no rule above the next)
}

md_cont_is_item :: #force_inline proc(k: Md_Cont_Kind) -> bool {return k == .Bullet || k == .Ordered || k == .Task}
md_cont_is_quote :: #force_inline proc(k: Md_Cont_Kind) -> bool {return k == .Quote || k == .Callout}

// Is anything on the path a list item? A blank or a paragraph INSIDE a list item
// is still inside the list, so md_walk's after-list gap must not fire on it
// (Obsidian stacks a loose list's items exactly as a tight one's).
md_cont_in_item :: proc(path: Md_Path) -> bool {
	for k in 0 ..< int(path.n) {if md_cont_is_item(path.e[k].kind) {return true}}
	return false
}

// --- callouts -------------------------------------------------------------------

Md_Callout :: enum u8 {
	Note,
	Abstract,
	Info,
	Todo,
	Tip,
	Success,
	Question,
	Warning,
	Failure,
	Danger,
	Bug,
	Example,
	Quote,
}

// The 13 Obsidian types and their aliases (Obsidian 1.12 docs, "Callouts").
@(private = "file")
MD_CALLOUT_NAMES := [?]struct {
	name: string,
	kind: Md_Callout,
}{
	{"note", .Note},
	{"abstract", .Abstract},
	{"summary", .Abstract},
	{"tldr", .Abstract},
	{"info", .Info},
	{"todo", .Todo},
	{"tip", .Tip},
	{"hint", .Tip},
	{"important", .Tip},
	{"success", .Success},
	{"check", .Success},
	{"done", .Success},
	{"question", .Question},
	{"help", .Question},
	{"faq", .Question},
	{"warning", .Warning},
	{"caution", .Warning},
	{"attention", .Warning},
	{"failure", .Failure},
	{"fail", .Failure},
	{"missing", .Failure},
	{"danger", .Danger},
	{"error", .Danger},
	{"bug", .Bug},
	{"example", .Example},
	{"quote", .Quote},
	{"cite", .Quote},
}

// Obsidian's --callout-* colors, as the theme role of each type's color family
// (theme.odin, Md_Callout_*). The Obsidian themes state Obsidian's values per
// theme (they differ between dark and light); Dark and Light derive the values
// batch 2 drew, so they do not change.
MD_CALLOUT_ROLE := [Md_Callout]Color_Role {
	.Note     = .Md_Callout_Blue,
	.Abstract = .Md_Callout_Cyan,
	.Info     = .Md_Callout_Blue,
	.Todo     = .Md_Callout_Blue,
	.Tip      = .Md_Callout_Cyan,
	.Success  = .Md_Callout_Green,
	.Question = .Md_Callout_Orange,
	.Warning  = .Md_Callout_Orange,
	.Failure  = .Md_Callout_Red,
	.Danger   = .Md_Callout_Red,
	.Bug      = .Md_Callout_Red,
	.Example  = .Md_Callout_Purple,
	.Quote    = .Md_Callout_Gray,
}

// THE ICON DECISION. Obsidian draws a Lucide SVG per type; Newtpad has no SVG
// renderer and adds no dependency for one. Each type gets a symbol from Segoe UI
// Symbol, which is already the first face of every Font_Set's fallback chain
// (platform FALLBACK_FONTS), drawn at Obsidian's 18px icon box in the callout's
// color. Same box, same color, same meaning; a different drawing (filled
// symbol glyphs, not 2px stroked outlines). Recorded in the ledger as class B.
MD_CALLOUT_ICON := [Md_Callout]string {
	.Note     = "✎", // pencil
	.Abstract = "☰", // clipboard-list
	.Info     = "ℹ", // info
	.Todo     = "☑", // check-circle
	.Tip      = "✦", // flame (no flame in the symbol face)
	.Success  = "✔", // check
	.Question = "❓", // help-circle
	.Warning  = "⚠", // alert-triangle
	.Failure  = "✘", // x
	.Danger   = "⚡", // zap
	.Bug      = "✱", // bug (no bug in the symbol face)
	.Example  = "≡", // list
	.Quote    = "❝", // quote
}

md_callout_color :: proc(k: Md_Callout, a: f32 = 1) -> [4]f32 {
	c := md_palette().callout[MD_CALLOUT_ROLE[k]]
	return {c[0], c[1], c[2], a}
}

// `top` over `under`, composited in sRGB -- as a browser does it. The render target
// blends in LINEAR light (gfx.odin, the _SRGB view), where a 10% wash comes out at
// roughly 25%: Obsidian's callout fill, rgba(2,122,255,0.1) over (30,30,30), is
// (27,39,52) in a browser and drew as (28,49,93) here. So a translucent preview fill
// is resolved against what is under it before it reaches the GPU, and the GPU only
// ever sees it opaque.
md_over :: proc(top, under: [4]f32) -> [4]f32 {
	a := top[3]
	return {top[0] * a + under[0] * (1 - a), top[1] * a + under[1] * (1 - a), top[2] * a + under[2] * (1 - a), a + under[3] * (1 - a)}
}

// `[!type]`, an optional fold marker, then the title. `s` is the text after the
// `>` and its optional space.
md_callout_head :: proc(s: string) -> (kind: Md_Callout, fold: u8, name, title: string, ok: bool) {
	t := strings.trim_left(s, " ")
	if !strings.has_prefix(t, "[!") {return}
	close := base.find_byte(t, ']')
	if close < 3 {return}
	name = t[2:close]
	for i in 0 ..< len(name) {
		c := name[i]
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '-' || c == '_') {return}
	}
	kind = .Note // an unknown type draws as a note, as Obsidian does
	for n in MD_CALLOUT_NAMES {
		if strings.equal_fold(n.name, name) {kind = n.kind;break}
	}
	rest := t[close + 1:]
	if len(rest) > 0 && (rest[0] == '+' || rest[0] == '-') {
		fold = rest[0]
		rest = rest[1:]
	}
	title = strings.trim_space(rest)
	ok = true
	return
}

// --- line prefixes ----------------------------------------------------------------

// Advance over spaces (and tabs, to the next multiple of 4) from byte i at column
// col, stopping before reaching column `limit` would be passed.
@(private = "file")
md_cont_spaces :: proc(line: string, i, col, limit: int) -> (j, c: int) {
	j, c = i, col
	for j < len(line) {
		switch line[j] {
		case ' ':
			if c + 1 > limit {return}
			c += 1
		case '\t':
			nc := (c / 4 + 1) * 4
			if nc > limit {return}
			c = nc
		case:
			return
		}
		j += 1
	}
	return
}

// A list marker at byte j (column cj): `-`, `*`, `+`, or 1-9 digits and `.`/`)`,
// followed by a space or a tab. `mend` is the byte after the marker.
@(private = "file")
md_cont_marker_at :: proc(line: string, j, cj: int) -> (ok, ordered: bool, mark: u8, mend, mcol: int) {
	if j >= len(line) {return}
	c := line[j]
	if c == '-' || c == '*' || c == '+' {
		if j + 1 < len(line) && (line[j + 1] == ' ' || line[j + 1] == '\t') {
			return true, false, c, j + 1, cj + 1
		}
		return
	}
	k := j
	for k < len(line) && k - j < 9 && line[k] >= '0' && line[k] <= '9' {k += 1}
	if k == j || k >= len(line) {return}
	if (line[k] == '.' || line[k] == ')') && k + 1 < len(line) && (line[k + 1] == ' ' || line[k + 1] == '\t') {
		return true, true, line[k], k + 1, cj + (k + 1 - j)
	}
	return
}

// The text of a continuation line with its quote markers removed. md_join_run's
// hook: a quote paragraph's second line is `> more`, and only `more` is text.
md_cont_strip :: proc(s: string) -> string {
	rest := s
	for {
		j := 0
		for j < len(rest) && j < 3 && rest[j] == ' ' {j += 1}
		if j < len(rest) && rest[j] == '>' {
			rest = rest[j + 1:]
			if len(rest) > 0 && rest[0] == ' ' {rest = rest[1:]}
			continue
		}
		break
	}
	return rest
}

// --- the join predicate -------------------------------------------------------------

// What md_para_bounds needs to know about one raw line to decide whether it joins
// the line above or below it into one paragraph block.
Md_Line_Sig :: struct {
	blank:  bool,
	para:   bool, // the line's text (after its quote markers and any list marker) is paragraph text
	marker: bool, // it opens a list item
	chead:  bool, // it is a callout header `> [!type]`
	plain:  bool, // no quote marker, no list marker, paragraph text: a plain prose line
	// The text is a table row to md_classify (two unescaped pipes), so `para` is
	// false here; md_line_sig_at makes it paragraph text when no delimiter row
	// makes its pipe run a table (GFM, the project notes).
	pipe:   bool,
	qdepth: int,
}

md_line_sig :: proc(line: string) -> (s: Md_Line_Sig) {
	if len(strings.trim_space(line)) == 0 {
		s.blank = true
		return
	}
	rest := line
	for {
		j := 0
		for j < len(rest) && j < 3 && rest[j] == ' ' {j += 1}
		if j < len(rest) && rest[j] == '>' {
			rest = rest[j + 1:]
			if len(rest) > 0 && rest[0] == ' ' {rest = rest[1:]}
			s.qdepth += 1
			continue
		}
		break
	}
	// ANY indent counts for the marker here, as it does in md_list: an indented
	// bullet is a nested item, never a lazy continuation of the paragraph above.
	lead := 0
	for lead < len(rest) && (rest[lead] == ' ' || rest[lead] == '\t') {lead += 1}
	if ok, _, _, mend, _ := md_cont_marker_at(rest, lead, lead); ok && !md_is_rule(rest) {
		s.marker = true
		rest = strings.trim_left(rest[mend:], " \t")
	}
	if s.qdepth > 0 && !s.marker {
		if _, _, _, _, ok := md_callout_head(rest); ok {s.chead = true}
	}
	// A footnote definition starts its own block, like a list item: it is never
	// the lazy continuation of the line above.
	if s.qdepth == 0 && !s.marker {
		if _, _, ok := md_cont_fn_def(rest); ok {s.marker = true}
	}
	s.para = len(strings.trim_space(rest)) > 0 && md_is_run_line(rest)
	s.plain = s.qdepth == 0 && !s.marker && s.para
	s.pipe = !s.para && md_is_pipe_text(rest)
	return
}

// Could this text be a paragraph line that md_classify calls a table row? A line
// with two unescaped pipes and nothing else making it a block. Whether it IS text
// depends on the lines around it (a delimiter row); md_line_sig_at decides that
// for the joins. The container step below cannot see the lines around it; it lets
// such a line continue a container's paragraph lazily (GFM), and the one case it
// gets wrong is a real table's header directly under a quote's or an item's
// paragraph with no blank line between.
md_is_pipe_text :: proc(rest: string) -> bool {
	// (A setext underline holds no pipe, so md_is_run_line's other half never applies.)
	if len(strings.trim_space(rest)) == 0 {return false}
	return md_classify(rest, strings.trim_left(rest, " \t"), {}).kind == .Table
}

// Does line `b` continue the paragraph that line `a` (directly above it) ends
// with? THE pairwise rule md_para_bounds scans with, in both directions -- a pure
// function of two adjacent lines, so the maximal run containing any line is the
// same run from every entry (md_para_bounds' "one answer per paragraph").
//
// `b.qdepth <= a.qdepth` is CommonMark's lazy continuation and its ordinary
// quote continuation at once: `> a` / `> b` join (one paragraph, one bar), `> a`
// / `b` join lazily, and `> > a` / `> b` join lazily into the INNER quote. A
// deeper `b` opens a new blockquote, which interrupts the paragraph. A list
// marker on `b` always opens an item, and a callout header never continues --
// its line is the title, not the start of a paragraph.
md_cont_joins :: proc(a, b: Md_Line_Sig) -> bool {
	return a.para && !a.chead && !b.blank && !b.marker && b.para && b.qdepth <= a.qdepth
}

// --- the step ---------------------------------------------------------------------

// One RAW line against the containers open above it. Returns the line's path
// (entries opened on this line marked `first`), the byte offset where the line's
// own text starts after its container prefix, and the context for the next line.
md_ctx_step :: proc(prev: Md_Ctx, line: string, in_fence: bool, at := -1) -> (path: Md_Path, off: int, next: Md_Ctx) {
	path, off, next = md_ctx_step_raw(prev, line, in_fence)
	if at >= 0 {
		for k in 0 ..< int(path.n) {
			if !path.e[k].first {continue}
			path.e[k].at = at
			if k < int(next.path.n) && next.path.e[k].kind == path.e[k].kind {next.path.e[k].at = at}
		}
	}
	// Footnote definitions form one section; its rule goes above the first.
	blank := len(strings.trim_space(line)) == 0
	_, _, def := md_cont_fn_def(line)
	next.fndef = !in_fence && ((blank && prev.fndef) || (def && path.n == 0) || (prev.fndef && prev.para && !blank && path.n == 0))
	return
}

@(private = "file")
md_ctx_step_raw :: proc(prev: Md_Ctx, line: string, in_fence: bool) -> (path: Md_Path, off: int, next: Md_Ctx) {
	pv := prev
	next.exact = prev.exact
	i, col := 0, 0
	blank := len(strings.trim_space(line)) == 0
	// UNKNOWN context (beyond the look-back bound, or a test that built one block
	// alone): read list ancestry from the line's own indentation, two columns per
	// level -- the pre-container reading. See the header.
	if !prev.exact && prev.path.n == 0 && !blank && !in_fence {
		ind := 0
		for k in 0 ..< len(line) {
			if line[k] == ' ' {ind += 1} else if line[k] == '\t' {ind = (ind / 4 + 1) * 4} else {break}
		}
		for lvl := 1; lvl * 2 <= ind && int(pv.path.n) < MD_MAX_NEST - 1; lvl += 1 {
			pv.path.e[pv.path.n] = {kind = .Bullet, col = u16(lvl * 2), mark = '-'}
			pv.path.n += 1
		}
	}
	matched := 0
	for matched < int(pv.path.n) {
		c := pv.path.e[matched]
		if md_cont_is_quote(c.kind) {
			j, cj := md_cont_spaces(line, i, col, col + 3)
			if j < len(line) && line[j] == '>' {
				i, col = j + 1, cj + 1
				if i < len(line) && line[i] == ' ' {i += 1;col += 1}
				matched += 1
				continue
			}
			break
		}
		if blank {matched += 1;continue}
		j, cj := md_cont_spaces(line, i, col, int(c.col))
		if cj >= int(c.col) {
			i, col = j, cj
			matched += 1
			continue
		}
		break
	}
	keep :: proc(p: Md_Path, n: int) -> (out: Md_Path) {
		out.n = u8(n)
		for k in 0 ..< n {
			out.e[k] = p.e[k]
			out.e[k].first = false
		}
		return
	}
	if in_fence {
		// Inside a fence nothing opens and nothing closes: the fence's lines keep the
		// containers it was opened in, so its band does not jump mid-block.
		path = keep(pv.path, int(pv.path.n))
		next.path = path
		off = i
		return
	}
	path = keep(pv.path, matched)
	if blank {
		next.path = path
		off = len(line)
		return
	}
	opened := 0
	for int(path.n) < MD_MAX_NEST {
		j, cj := md_cont_spaces(line, i, col, col + 3)
		if j >= len(line) {break}
		if line[j] == '>' {
			ni, ncol := j + 1, cj + 1
			if ni < len(line) && line[ni] == ' ' {ni += 1;ncol += 1}
			e := Md_Container {
				kind  = .Quote,
				first = true,
				col   = u16(ncol),
			}
			if k, fold, _, _, ok := md_callout_head(line[ni:]); ok {
				e.kind, e.mark, e.fold = .Callout, u8(k), fold
			}
			path.e[path.n] = e
			path.n += 1
			i, col = ni, ncol
			opened += 1
			if e.kind == .Callout {break} // the rest of the line is the title
			continue
		}
		ok, ordered, mark, mend, mcol := md_cont_marker_at(line, j, cj)
		if !ok || md_is_rule(line[j:]) {break}
		k, kc := md_cont_spaces(line, mend, mcol, mcol + 4)
		ccol := kc
		if k >= len(line) || kc - mcol > 4 || (k < len(line) && line[k] == ' ') {
			// An empty item, or content indented 5+ (code inside the item): the
			// content column is the marker's own end plus one.
			ccol = mcol + 1
			k = min(mend + 1, len(line))
		}
		kind := Md_Cont_Kind.Ordered if ordered else .Bullet
		if !ordered {
			if _, _, task := md_task(line[k:]); task {kind = .Task}
		}
		path.e[path.n] = {kind = kind, first = true, col = u16(ccol), mark = mark}
		path.n += 1
		i, col = k, ccol
		opened += 1
	}
	rest := line[i:]
	if opened == 0 && matched < int(pv.path.n) && prev.para && (md_is_run_line(rest) || md_is_pipe_text(rest)) {
		// LAZY CONTINUATION: the paragraph above stays open, and so does every
		// container it is in.
		path = keep(pv.path, int(pv.path.n))
		next.path = path
		next.para = true
		off = i
		return
	}
	next.path = keep(path, int(path.n))
	inner := path.e[path.n - 1].kind if path.n > 0 else .None
	// A pipe line does NOT leave `para` set for the line after it: this step cannot
	// tell a pipe line of prose from a table row (a table inside a quote ends at an
	// unmarked line, it is not continued lazily). The joins see the difference
	// (md_line_sig_at) and draw `> a|b|c` / `lazy` as one quote paragraph anyway.
	next.para = inner != .Callout && md_is_run_line(rest) || (opened > 0 && md_cont_is_item(inner) && len(strings.trim_space(rest)) > 0 && md_is_run_line(rest))
	off = i
	return
}

// Is the line at `ls` a RESET line -- one whose containers depend on nothing above
// it? See the header. `above` is the line before it ("" when there is none).
@(private = "file")
md_ctx_is_reset :: proc(line, above: string, at_top: bool) -> bool {
	if len(line) == 0 || line[0] == ' ' || line[0] == '\t' || line[0] == '>' {return false}
	if len(strings.trim_space(line)) == 0 {return false}
	if at_top || len(strings.trim_space(above)) == 0 {return true}
	// Not a lazy continuation candidate: anything md_classify does not call a
	// paragraph line, except a table row (a pipe line after a paragraph is that
	// paragraph's text until a delimiter row says otherwise).
	k := md_classify(line, line, {}).kind
	return k != .Para && k != .Table
}

// The containers open above `p`, and the fence state they imply. See the header
// for the bound and what happens beyond it. `in_fence` is overridden only when the
// seed is exact: a fence inside a container (`> ````) is invisible to the lexer
// md_fence_seed asks, and only this walk can see it.
//
// `fence_known` (optional) says whether the fence state handed back is KNOWN or
// md_fence_seed's guess at the reset (md_fence_known): a writer must refuse on a
// guess even when the container seed itself is exact.
md_ctx_seed :: proc(doc: ^Document, p: int, in_fence: ^Md_Fence, fence_known: ^bool = nil) -> (ctx: Md_Ctx) {
	rec: Md_Seed_Cache
	ctx, rec = md_ctx_seed_memo(doc, p, in_fence, nil)
	if fence_known != nil {fence_known^ = rec.fence_known}
	return
}

// THE SEED CACHE. A frame walks from the same anchor several times (the draw, the
// links, the scrollbar fraction, the probe), and md_ctx_seed's look-back reads up
// to MD_CTX_LOOKBACK lines and steps forward again each time. On 20 hard-wrapped
// 100-line paragraphs that was a third of a frame (mdperftest hardwrap 20x100,
// debug: main 2.34 ms, uncached 3.87 ms). Two reuses, both EXACT -- the cached
// answer is the one md_ctx_seed would compute, never a history-dependent guess:
//
//   * the same entry byte: the answer itself.
//   * an entry BELOW a cached one (a scroll down): the look-back from `p` stops
//     when it reaches the cached entry's line, and the cached scan says what lies
//     above it -- the reset it found (and how many lines / bytes up), or that
//     there was none within the bound. Combined, that is exactly the scan
//     md_ctx_seed would have made from `p`; the forward step then starts from the
//     cached context instead of from the reset.
//
// Keyed on doc.revision (bumped by every buffer change; md_para's key), the
// length, and whether the lex index is live (md_fence_seed's answer at the reset
// can sharpen when it lands). Fixed slots in the Document, round-robin, no
// allocation -- md_para's shape. mdconttest checks the cached answer against the
// uncached one at every line of a mixed fixture, in scroll order and out of it.
MD_SEED_SLOTS :: 8

// Lines md_ctx_seed has read (look-back and forward step), for mdperftest's work
// gate. Main thread only, like every preview pass.
g_md_seed_lines := 0

Md_Seed_Cache :: struct {
	valid:    bool,
	p:        int,
	revision: u64,
	length:   int,
	idx_live: bool,
	k:        int, // exact: lines from p's own line up to the reset (0 = p's line is one)
	bud:      int, // the topmost line start the byte budget was checked at
	fence:    Md_Fence, // exact: the fence state at p
	// Whether `fence` is known or rests on md_fence_seed's guess at the reset
	// (md_fence_known). Sticky through the forward walk: a fence line after an
	// unknown state cannot be told an opener from a closer.
	fence_known: bool,
	ctx:      Md_Ctx,
}

// The scan, optionally joined to a cached scan from `from.p` (< p). `rec` is what
// a cache entry for `p` records.
@(private = "file")
md_ctx_seed_memo :: proc(doc: ^Document, p: int, in_fence: ^Md_Fence, from: ^Md_Seed_Cache) -> (ctx: Md_Ctx, rec: Md_Seed_Cache) {
	rec.p = p
	if doc == nil || p <= 0 {
		ctx.exact = true
		rec.ctx, rec.fence_known = ctx, true
		return
	}
	buf, abuf: [RENDER_LINE_CAP]u8
	// The scan starts at `p`'s OWN line (a reset there means nothing above matters)
	// and walks up at most MD_CTX_LOOKBACK lines / MD_CTX_BUDGET bytes.
	r := -1
	ls := p
	bud := p
	found_k := 0
	joined := false
	for k in 0 ..= MD_CTX_LOOKBACK {
		if k > 0 {
			if ls <= 0 {r, found_k = 0, k;break}
			nls, exact := base.pt_line_start_cap(&doc.pt, ls - 1, RENDER_LINE_CAP)
			if !exact {break}
			ls = nls
		}
		if ls == 0 {r, found_k = 0, k;break} // byte 0 is always a reset
		if p - ls > MD_CTX_BUDGET {break}
		bud = ls
		if from != nil && ls == from.p {
			// The cached scan covered this line and everything above it.
			joined = true
			found_k = k
			break
		}
		g_md_seed_lines += 1
		line, _, _ := md_line_at(doc, ls, buf[:])
		above := ""
		if ls > 0 {
			as, aexact := base.pt_line_start_cap(&doc.pt, ls - 1, RENDER_LINE_CAP)
			if !aexact {break}
			above, _, _ = md_line_at(doc, as, abuf[:])
		}
		if md_ctx_is_reset(line, above, ls == 0) {r, found_k = ls, k;break}
	}
	c := Md_Ctx{}
	f := Md_Fence{}
	x := 0
	if joined {
		// From `p` the reset is `from.k` lines further up than from `from.p`, and the
		// topmost budget check moves up to the cached one. Out of either bound, the
		// scan from `p` would have stopped short of the reset: unknown.
		if !from.ctx.exact || from.k + found_k > MD_CTX_LOOKBACK || p - from.bud > MD_CTX_BUDGET {
			rec.bud = bud
			return
		}
		c, f, x = from.ctx, from.fence, from.p
		rec.k, rec.bud = from.k + found_k, from.bud
		rec.fence_known = from.fence_known
	} else {
		if r < 0 {
			rec.bud = bud
			return // unknown: exact = false, read locally
		}
		rec.fence_known = true
		if r > 0 {
			f, _ = md_fence_seed(doc, r)
			rec.fence_known = md_fence_known(doc, r)
		}
		c = Md_Ctx {
			exact = true,
		}
		x = r
		rec.k, rec.bud = found_k, bud
	}
	for x < p && x <= doc.pt.length {
		g_md_seed_lines += 1
		line, le, _ := md_line_at(doc, x, buf[:])
		if len(line) > 0 && line[len(line) - 1] == '\r' {line = line[:len(line) - 1]}
		_, off, nx := md_ctx_step(c, line, f.n > 0, x)
		f = md_cont_fence_next(f, line, off)
		c = nx
		x = le + 1
	}
	ctx = c
	rec.ctx, rec.fence = c, f
	if in_fence != nil {in_fence^ = f}
	return
}

// md_ctx_seed through the per-document cache. `fence` is in/out as in md_ctx_seed.
md_ctx_seed_cached :: proc(doc: ^Document, p: int, fence: ^Md_Fence) -> Md_Ctx {
	if doc == nil || p <= 0 {return md_ctx_seed(doc, p, fence)}
	live := lex_index_live(doc)
	best := -1
	for &c, i in doc.md_seed {
		if !c.valid || c.revision != doc.revision || c.length != doc.pt.length || c.idx_live != live {continue}
		if c.p == p {
			if c.ctx.exact && fence != nil {fence^ = c.fence}
			return c.ctx
		}
		if c.p < p && p - c.p <= MD_CTX_BUDGET && (best < 0 || c.p > doc.md_seed[best].p) {best = i}
	}
	from := &doc.md_seed[best] if best >= 0 else nil
	ctx, rec := md_ctx_seed_memo(doc, p, fence, from)
	rec.valid, rec.revision, rec.length, rec.idx_live = true, doc.revision, doc.pt.length, live
	doc.md_seed[doc.md_seed_next] = rec
	doc.md_seed_next = (doc.md_seed_next + 1) % MD_SEED_SLOTS
	return ctx
}

// --- classification -----------------------------------------------------------

// THE HOOK after md_classify: give the line its container path and, inside a
// container, re-classify what follows the container prefix. Kinds this produces:
//   * a list item opened on this line            -> .List (bullet, task, content)
//   * a callout header                            -> .Quote, `ctitle`, title text
//   * an empty `>` line                           -> .Blank (a paragraph break)
//   * paragraph text whose innermost box is a quote -> .Quote (level = quote depth)
//   * anything else                               -> what the prefix-free text is
md_cont_apply :: proc(doc: ^Document, e: ^Md_Layout, in_ctx: Md_Ctx, fence: Md_Fence) {
	in_fence := fence.n > 0
	path, off, next := md_ctx_step(in_ctx, e.src, in_fence, e.start)
	e.in_ctx, e.out_ctx = in_ctx, next
	e.cls.path = path
	if path.n == 0 {
		// A footnote definition draws where it is written, numbered, in the
		// footnote section's face (Obsidian moves the section to the end of the
		// note; a definition written mid-note is drawn mid-note here: ledgered). A
		// definition nothing references has no number and Obsidian drops it; it
		// stays a plain paragraph here.
		if !in_fence && e.cls.kind == .Para {
			if label, text, ok := md_cont_fn_def(e.src); ok {
				if n, nok := md_cont_fn_number(doc, label); nok {
					// With Obsidian's back-reference arrow (text presentation).
					delete(e.joined)
					e.joined = strings.concatenate({text, "↩︎"})
					e.cls.content = e.joined
					e.cls.fnote = n
				}
			}
		}
		return
	}
	rest := e.src[off:]
	if in_fence {
		// The closer is the opener's character, at least as long (CommonMark 4.5),
		// asked of the one producer the seed walk and the fold skip use, so the
		// drawn close and the fence state after it cannot disagree.
		if md_cont_fence_next(fence, e.src, off).n == 0 {e.cls.kind = .Fence_Close}
		e.cont_off = off
		return
	}
	e.cont_off = off
	inner := path.e[path.n - 1]
	quotes, items := 0, 0
	for k in 0 ..< int(path.n) {
		if md_cont_is_quote(path.e[k].kind) {quotes += 1} else {items += 1}
	}
	if inner.first && md_cont_is_item(inner.kind) {
		e.cls.kind = .List
		e.cls.level = items - 1
		e.cls.task, e.cls.task_done = false, false
		// The marker is the bytes just before `off` (and its spaces).
		mk := strings.trim_right(e.src[:off], " \t")
		e.cls.bullet = "•"
		if inner.kind == .Ordered {
			j := len(mk)
			for j > 0 && (mk[j - 1] >= '0' && mk[j - 1] <= '9' || mk[j - 1] == '.' || mk[j - 1] == ')') {j -= 1}
			e.cls.bullet = mk[j:]
		}
		e.cls.content = rest
		if r, done, task := md_task(rest); task {
			e.cls.task, e.cls.task_done, e.cls.content = true, done, r
		}
		return
	}
	if inner.first && inner.kind == .Callout {
		_, _, name, title, _ := md_callout_head(rest)
		if title == "" {
			b := strings.builder_make(context.temp_allocator)
			for r, k in name {
				strings.write_rune(&b, r - 32 if k == 0 && r >= 'a' && r <= 'z' else r)
			}
			title = strings.to_string(b)
		}
		e.cls.kind, e.cls.level = .Quote, quotes
		e.cls.ctitle = true
		delete(e.joined)
		e.joined = strings.clone(title)
		e.cls.content = e.joined
		return
	}
	if len(strings.trim_space(rest)) == 0 {
		e.cls.kind = .Blank
		return
	}
	c := md_classify(rest, strings.trim_left(rest, " \t"), {})
	#partial switch c.kind {
	case .Para:
		if md_cont_is_quote(inner.kind) {
			e.cls = Md_Class {
				kind    = .Quote,
				level   = quotes,
				content = strings.trim_left(rest, " \t"),
				path    = path,
			}
		} else {
			e.cls = Md_Class {
				kind    = .Para,
				content = rest,
				path    = path,
			}
		}
	case .Table, .List, .Quote:
		// A table inside a container is not modeled (md_table_bounds reads raw
		// lines); it renders as the container's paragraph text. Recorded in the project notes.
		e.cls = Md_Class {
			kind    = .Quote if md_cont_is_quote(inner.kind) else .Para,
			level   = quotes,
			content = strings.trim_left(rest, " \t"),
			path    = path,
		}
	case:
		c.path = path
		e.cls = c
	}
}

// Per-entry left edges (relative to the column), the content inset, and the right
// inset, from Obsidian's CSS as the reference dumps measure it:
//   blockquote: 2px border + 24px padding                     (p at +26)
//   callout:    24px left / 12px right padding                (p at +24)
//   list:       a top-level list, or any list inside a quote or
//               callout, or an ordered list inside an item: 3ch (li at +25.9);
//               a bullet list inside a list item: 2.25em      (li at +36)
md_cont_layout :: proc(m: ^Md_Metrics, path: Md_Path) -> (xs: [MD_MAX_NEST]f32, content, rpad: f32) {
	x := f32(0)
	for k in 0 ..< int(path.n) {
		e := path.e[k]
		xs[k] = x
		switch e.kind {
		case .Quote:
			x += max(m.quote_bar_w, 2) + m.quote_inset
		case .Callout:
			x += sx(24)
			rpad += sx(12)
		case .Bullet, .Task, .Ordered:
			nested := k > 0 && md_cont_is_item(path.e[k - 1].kind)
			x += m.list_step if nested && e.kind != .Ordered else m.list_indent
		case .None:
		}
	}
	content = x
	return
}

MD_CALLOUT_PAD :: 12
MD_CALLOUT_ICON_W :: 18
MD_CALLOUT_ICON_GAP :: 4

// The first footnote li's top padding (0.075 em of its 14 px: 1.05 px at 16), which
// sits between the section's rule and the first definition's text.
md_fn_lpad :: proc(m: ^Md_Metrics) -> f32 {return m.s * 0.065625}

// How far above the first definition's top the section's rule is drawn: the 32 px
// below the rule plus that padding. One producer for the draw and the dump.
md_fn_rule_dy :: proc(m: ^Md_Metrics) -> f32 {return md_scale(m.s, 2.125) + md_fn_lpad(m)}

// THE HOOK after md_layout_build's kind switch: indent, marker and wrap width from
// the path. Returns how much the right edge moves in (a callout's padding).
md_cont_geometry :: proc(e: ^Md_Layout, m: ^Md_Metrics, base_col: ^[4]f32, lead, px: ^f32) -> (rin: f32) {
	if e.cls.fnote > 0 {
		// The footnotes section (reference: footnotes): 14 px text on a 21 px line
		// in an ol whose items start 22.6 px in, 1.05 px of li padding each side;
		// the first definition has the section's rule above it, 32 px either side
		// of a 2 px line.
		px^ = md_scale(m.s, 0.875)
		lead^ = md_scale(m.s, 1.3125)
		e.indent = m.s * 1.4125
		e.above = 0 if e.in_ctx.fndef else md_scale(m.s, 4.125) + md_fn_lpad(m)
		e.below = m.s * 0.13
		return 0
	}
	if e.cls.kind == .Table && e.cls.tbl_first {
		// Obsidian wraps a table in a block whose 16 px margin does NOT collapse
		// with the table's own (reference: structure, table-align): 32 px above it
		// after a paragraph, where a collapsed pair would give 16.
		e.above = max(e.above, 2 * m.para_below)
	}
	if e.cls.path.n == 0 {return 0}
	_, content, rpad := md_cont_layout(m, e.cls.path)
	e.cbox = content
	e.crpad = rpad
	#partial switch e.cls.kind {
	case .List:
		e.indent = content
		// The FIRST item of a list that is not nested in another item: the ul/ol's
		// own 16 px top margin (a nested list has none). "First" is decided against
		// the line above's context, so an item after a blank in the same list, or
		// one more item of it, is not first; a new bullet character or delimiter is.
		k := int(e.cls.path.n) - 1
		in_item := k > 0 && md_cont_is_item(e.cls.path.e[k - 1].kind)
		if !in_item {
			pv := e.in_ctx.path
			cont := int(pv.n) > k && md_cont_is_item(pv.e[k].kind) && (pv.e[k].kind == .Ordered) == (e.cls.path.e[k].kind == .Ordered) && pv.e[k].mark == e.cls.path.e[k].mark
			if !cont {e.above = max(e.above, m.para_below)}
		}
		if e.cls.task {
			// Obsidian's checkbox sits 24 px (1.5 em) left of the item text at every
			// depth (tasks, task-in-quote: input x = li text x - 24).
			e.marker = max(0, e.indent - md_scale(m.s, 1.5))
		} else {
			// A number needs its own width. The bullet's hang here put "1." against the
			// text and "10." into it (2026-12-10 to v0.143.3).
			e.marker = md_number_x(e) if e.marker_w > 0 else max(0, e.indent - m.list_hang)
		}
	case .Quote:
		e.indent = content
		// A callout's body is ordinary text, not quote text: the innermost box
		// decides.
		if e.cls.path.e[e.cls.path.n - 1].kind == .Callout && !e.cls.ctitle {base_col^ = g_theme[.Md_Text]}
		// A paragraph further down a quote it did not open: the quote's own top
		// margin was spent on its first block; the air above this one is the
		// paragraph gap the block above already carries.
		opened := false
		for k in 0 ..< int(e.cls.path.n) {if e.cls.path.e[k].first {opened = true}}
		if !opened {e.above = 0}
		if e.cls.ctitle {
			e.indent = content + sx(MD_CALLOUT_ICON_W + MD_CALLOUT_ICON_GAP)
			lead^ = md_scale(m.s, 1.3) // --line-height-tight
			if k, ok := md_cont_callout(e.cls.path); ok {base_col^ = md_callout_color(k)}
			// The box's own top margin collapses with whatever is above it, exactly as
			// a paragraph's does (para.above is 0, the block above supplies the air);
			// below, the title row is followed by the content's first margin.
			e.above = 0
			e.below = m.para_below
			// A callout inside a callout: measured 20 px above it in Obsidian
			// (callout-nested fixture), against the 16 of a top-level one.
			for k in 0 ..< int(e.cls.path.n) - 1 {
				if e.cls.path.e[k].kind == .Callout {e.above = md_scale(m.s, 1.25)}
			}
		}
	case .Para:
		e.indent += content
		// A paragraph of a list item that is not its first (it follows a blank line
		// inside the item -- a lazy line would have joined the block above): a
		// loose item's later p keeps its 16 px top margin, and as the item's last
		// child its bottom margin is canceled, so the next item follows at li padding.
		if md_cont_in_item(e.cls.path) {
			e.above = m.para_below
			e.below = 0
		}
	case:
		e.indent += content
	}
	return rpad
}

// The innermost callout on a path, if any.
md_cont_callout :: proc(path: Md_Path) -> (k: Md_Callout, ok: bool) {
	for i := int(path.n) - 1; i >= 0; i -= 1 {
		if path.e[i].kind == .Callout {return Md_Callout(path.e[i].mark), true}
	}
	return
}

// Shift a shaped block's lines and glyphs down by dy (a callout title's top
// padding lives INSIDE the title block, so the walk's gaps stay pure margins).
@(private = "file")
md_cont_shift :: proc(e: ^Md_Layout, dy: f32) {
	for &g in e.sh.glyphs {g.y += dy}
	for &l in e.sh.line_boxes {l.top += dy;l.y += dy}
	for &b in e.boxes {b.y += dy;b.baseline += dy}
	e.sh.height += dy
	e.h += dy
}

// THE HOOK deferred from md_layout_build's top, so it also runs after the kinds
// that return early: the context after the block's LAST line, and a callout's
// paddings. A block that closes a callout learns that from the line after it, so
// it reads one line past its own end and is keyed on the revision (multiline).
md_cont_finish :: proc(doc: ^Document, m: ^Md_Metrics, e: ^Md_Layout, line_end: int, in_fence: Md_Fence) {
	if !e.valid {return}
	buf: [RENDER_LINE_CAP]u8
	c := e.out_ctx
	// Step the lines this block absorbed below its own.
	f := e.out_fence
	q := line_end + 1
	for q <= e.end && q <= doc.pt.length {
		line, le, _ := md_line_at(doc, q, buf[:])
		if len(line) > 0 && line[len(line) - 1] == '\r' {line = line[:len(line) - 1]}
		_, _, nx := md_ctx_step(c, line, f.n > 0, q)
		c = nx
		if le <= q {break}
		q = le + 1
	}
	e.out_ctx = c
	path := e.cls.path
	// Obsidian syntax that reaches outside the block: a footnote reference's
	// number depends on every reference above it, so the block is revision-keyed;
	// a paragraph that is only %%comments%% is not drawn at all.
	if strings.contains(e.src, "[^") {e.multiline = true}
	// H9: never for the HTML reader's shadow, whose `%%` is text (`%` cannot be escaped).
	if e.cls.kind == .Para && !is_shadow(doc) && md_cont_all_comment(e.cls.content) {
		e.cls.kind = .Blank
		e.h, e.above, e.below = 0, 0, 0
	}
	// The kinds md_layout_build returns from before its geometry hook: their band
	// still starts at the container's content edge.
	#partial switch e.cls.kind {
	case .Fence_Open, .Fence_Close, .Rule:
		if path.n > 0 {
			_, content, rpad := md_cont_layout(m, path)
			e.cbox, e.crpad = content, rpad
		}
		// A code block inside a list item sits directly under the item's text, with
		// no margin either side (Obsidian: `li > pre` at the p's bottom, the next
		// item 1.2 px of li padding below it).
		if md_cont_in_item(path) {
			if e.cls.kind == .Fence_Open {e.above = 0}
			if e.cls.kind == .Fence_Close {e.below = 0}
		}
	}
	has_callout := false
	for k in 0 ..< int(path.n) {if path.e[k].kind == .Callout {has_callout = true}}
	if !has_callout {return}
	pad := sx(MD_CALLOUT_PAD)
	if e.cls.ctitle && e.h > 0 {md_cont_shift(e, pad)}
	// Which callouts close after this block: step the next line.
	nl := ""
	if e.next <= doc.pt.length {
		l, _, _ := md_line_at(doc, e.next, buf[:])
		nl = l
		if len(nl) > 0 && nl[len(nl) - 1] == '\r' {nl = nl[:len(nl) - 1]}
	}
	np, _, _ := md_ctx_step(c, nl, e.out_fence.n > 0)
	if e.next > doc.pt.length {np = {}}
	closes := md_cont_count_closes(path, np)
	e.ccloses = u8(closes)
	if closes > 0 {
		extra := md_cont_tail(m, path, closes, e.cls.ctitle || e.cls.kind == .Blank)
		if e.cls.kind == .Blank {e.h = extra} else {e.h += extra}
		e.ctail = extra
	}
	e.multiline = true
}

// How many callouts on `path` close before a line whose path is `np`.
md_cont_count_closes :: proc(path, np: Md_Path) -> int {
	closes := 0
	for k in 0 ..< int(path.n) {
		if path.e[k].kind != .Callout {continue}
		if k >= int(np.n) || np.e[k].first || np.e[k].kind != .Callout {closes += 1}
	}
	return closes
}

// The air below a block that closes `closes` callouts: each ends with its last
// child's bottom margin (or, for an outer one, the inner callout's) and then its
// bottom padding -- Obsidian's p has margin 16 inside the box, and padding stops it
// collapsing outward. A title with no body has no child, so the innermost close is
// padding alone; an empty `>` line already sat one gap below the text, so it owes
// no margin (`no_margin`). The list items inside the closing callouts close first,
// each with its li bottom padding, inside the box (md_walk skips them:
// md_cont_items_closed).
md_cont_tail :: proc(m: ^Md_Metrics, path: Md_Path, closes: int, no_margin: bool) -> f32 {
	if closes <= 0 {return 0}
	cut := md_cont_closing_callout(path, closes)
	items := 0
	if cut >= 0 {for i in cut + 1 ..< int(path.n) {if md_cont_is_item(path.e[i].kind) {items += 1}}}
	margins := closes - 1 if no_margin else closes
	return sx(MD_CALLOUT_PAD) * f32(closes) + m.para_below * f32(margins) + m.list_pad * f32(items)
}

// --- folded callouts ------------------------------------------------------------
//
// `> [!type]-` starts collapsed and `> [!type]+` expanded; a click on the title
// flips it (md_fold_toggle). VIEW state, per document: the flips are keyed on the
// title line's offset. An EDIT shifts them (md_fold_shift, from pt_edit_replace, as
// the table view's sort is shifted); a whole-buffer swap (undo restore, reload)
// drops them, through offset_epoch, and starts every callout over from its source.
//
// They used to be dropped on every offset_epoch bump, edits included: ticking a task inside an expanded `[!todo]-` re-collapsed it
// at once -- the toggle's own write bumped the epoch -- and in Split every
// keystroke re-collapsed every callout the reader had opened.

MD_FOLD_FLIPS :: 16

// Carry the flips through one edit: [at, at+n) replaced by `text`. Called by
// pt_edit_replace with `valid` = whether the flips were current BEFORE the edit
// bumped offset_epoch; re-stamps them current after it.
//
//   - before the edit: unmoved;
//   - after the removed range: moved by the length change;
//   - inside a removed range: the title line's start is gone -- the flip goes too
//     (deleting a callout forgets it);
//   - exactly at a pure insertion: the title line starts after the inserted text's
//     last newline (Enter at the start of a title pushes it down), else unmoved.
md_fold_shift :: proc(doc: ^Document, valid: bool, at, n: int, text: []u8) {
	if doc == nil {return}
	if !valid {
		doc.md_fold_flips = {}
		doc.md_fold_epoch = doc.offset_epoch
		return
	}
	delta := len(text) - n
	for &f in doc.md_fold_flips {
		if f == 0 {continue}
		o := f - 1
		switch {
		case o < at:
		case n == 0 && o == at:
			for i := len(text) - 1; i >= 0; i -= 1 {
				if text[i] == '\n' {o += i + 1;break}
			}
		case o < at + n:
			f = 0
			continue
		case:
			o += delta
		}
		f = o + 1
	}
	doc.md_fold_epoch = doc.offset_epoch
}

// Is this path entry a callout that is collapsed right now?
md_cont_folded :: proc(doc: ^Document, e: Md_Container) -> bool {
	if e.kind != .Callout || e.fold == 0 {return false}
	return (e.fold == '-') != md_fold_flipped(doc, e.at)
}

@(private = "file")
md_fold_flipped :: proc(doc: ^Document, at: int) -> bool {
	if doc == nil || doc.md_fold_epoch != doc.offset_epoch {return false}
	for f in doc.md_fold_flips {if f == at + 1 {return true}}
	return false
}

// Flip the callout whose title line starts at `at`. View state only: no undo step,
// no write.
md_fold_toggle :: proc(doc: ^Document, at: int) {
	if doc == nil {return}
	if doc.md_fold_epoch != doc.offset_epoch {
		doc.md_fold_flips = {}
		doc.md_fold_epoch = doc.offset_epoch
	}
	for &f in doc.md_fold_flips {
		if f == at + 1 {f = 0;return}
	}
	for &f in doc.md_fold_flips {
		if f == 0 {f = at + 1;return}
	}
	// Full: forget the oldest.
	copy(doc.md_fold_flips[:], doc.md_fold_flips[1:])
	doc.md_fold_flips[MD_FOLD_FLIPS - 1] = at + 1
}

Md_Fold_Skip :: struct {
	valid:            bool,
	from, k:          int,
	revision:         u64,
	length:           int,
	ctx:              Md_Ctx,
	fence:            Md_Fence,
	to:               int,
	out_ctx:          Md_Ctx,
	out_fence:        Md_Fence,
}
MD_FOLD_SKIP_SLOTS :: 4
// md_fold_skip's budget: a collapsed body longer than this is not skipped (it
// shows expanded). 2048 lines measured ~0.8 ms debug per revision (4096 was 1.6).
MD_FOLD_SKIP_LINES :: 2048
MD_FOLD_SKIP_BYTES :: 1024 * 1024
g_md_fold_skip_lines := 0 // lines md_fold_skip has stepped, for mdconttest's cost gate

// Step the raw lines from `from` while they stay inside container `k` of `hold`
// (a collapsed callout): where the first line outside it starts, and the context
// and fence there. md_walk jumps the collapsed body with this instead of laying it
// out, so a collapsed callout of any length costs one bounded memo per frame and
// none of the layout cache's slots. Remembered per document on the revision.
md_fold_skip :: proc(doc: ^Document, from: int, ctx: Md_Ctx, fence: Md_Fence, hold: Md_Path, k: int) -> (to: int, out_ctx: Md_Ctx, out_fence: Md_Fence) {
	for s in doc.md_fold_skip {
		if s.valid && s.from == from && s.k == k && s.revision == doc.revision && s.length == doc.pt.length && s.ctx == ctx && s.fence == fence {
			return s.to, s.out_ctx, s.out_fence
		}
	}
	buf: [RENDER_LINE_CAP]u8
	c, f, x := ctx, fence, from
	lines := 0
	for x <= doc.pt.length {
		// BOUNDED: the memo is keyed on the revision,
		// so every edit ANYWHERE re-ran this over the whole body -- ~190 ms debug per
		// keystroke for a collapsed callout of 400k lines. Past the budget the skip
		// is refused (to == from), which both callers read as "not skipped": the body
		// is walked like any other, viewport-first, and the callout shows expanded.
		// The refusal is memoized like an answer, so it costs the budget once per
		// revision, not per frame.
		if lines >= MD_FOLD_SKIP_LINES || x - from > MD_FOLD_SKIP_BYTES {
			x, c, f = from, ctx, fence
			break
		}
		lines += 1
		g_md_fold_skip_lines += 1
		line, le, _ := md_line_at(doc, x, buf[:])
		if len(line) > 0 && line[len(line) - 1] == '\r' {line = line[:len(line) - 1]}
		path, off, nx := md_ctx_step(c, line, f.n > 0, x)
		if !md_cont_shares(hold, path, k) {break}
		f = md_cont_fence_next(f, line, off)
		c = nx
		x = max(le, x) + 1
	}
	doc.md_fold_skip[doc.md_fold_skip_next] = {true, from, k, doc.revision, doc.pt.length, ctx, fence, x, c, f}
	doc.md_fold_skip_next = (doc.md_fold_skip_next + 1) % MD_FOLD_SKIP_SLOTS
	return x, c, f
}

// The path of the line at `p` under `ctx` (empty past the end).
md_cont_peek_path :: proc(doc: ^Document, p: int, ctx: Md_Ctx, fence: Md_Fence) -> Md_Path {
	if p > doc.pt.length {return {}}
	buf: [RENDER_LINE_CAP]u8
	line, _, _ := md_line_at(doc, p, buf[:])
	if len(line) > 0 && line[len(line) - 1] == '\r' {line = line[:len(line) - 1]}
	np, _, _ := md_ctx_step(ctx, line, fence.n > 0)
	return np
}

// How many list items open on `prev` (a block's path) are closed by the time the
// block with path `next` starts: every item from the first entry the two do not
// share (md_cont_shares' rule: same box, and not reopened on `next`'s line) down.
// md_walk adds one item padding per closed item -- Obsidian's li padding-bottom,
// which sits below everything the item held, not below its first line.
//
// `prev_ccloses` is the previous block's lay.ccloses: items inside a callout that
// block CLOSED are padded inside the callout's tail (md_cont_finish), so they are
// not counted again here.
md_cont_items_closed :: proc(prev, next: Md_Path, prev_ccloses: int = 0) -> int {
	k := 0
	for k < int(prev.n) && k < int(next.n) && md_cont_shares(prev, next, k) {k += 1}
	cut := md_cont_closing_callout(prev, prev_ccloses)
	n := 0
	for i in k ..< int(prev.n) {
		if cut >= 0 && i > cut {break}
		if md_cont_is_item(prev.e[i].kind) {n += 1}
	}
	return n
}

// The path index of the OUTERMOST callout among the `ccloses` innermost ones (the
// callouts a block closes), or -1.
md_cont_closing_callout :: proc(path: Md_Path, ccloses: int) -> int {
	if ccloses <= 0 {return -1}
	for k in 0 ..< int(path.n) {
		if path.e[k].kind == .Callout && md_cont_closes_at(path, k, ccloses) {return k}
	}
	return -1
}

// --- decorations ----------------------------------------------------------------

// Does the block whose in-context is `prev` share container k with `path`? Then
// the decoration of container k bridges the gap above this block.
@(private = "file")
md_cont_shares :: proc(prev, path: Md_Path, k: int) -> bool {
	if int(prev.n) <= k || path.e[k].first {return false}
	for i in 0 ..= k {
		a, b := prev.e[i], path.e[i]
		if a.kind != b.kind || a.col != b.col || a.mark != b.mark {return false}
	}
	return true
}

// The quote bars, callout boxes and list indent guides of one placed block, drawn
// UNDER its text over [y - gap, y + h] when the block above shares the container,
// else [y, y + h] -- so a container's decoration is continuous from its first
// block to its last, with no seam at a block boundary. `h` is the ADMITTED height.
md_cont_draw :: proc(gfx: ^plat.Gfx, qp: ^plat.Quad_Pipeline, text: ^plat.Text, doc: ^Document, m: ^Md_Metrics, blk: Md_Walk_Block, cx, x1, y, h: f32) {
	lay, gap := blk.lay, blk.gap
	if qp == nil || lay == nil {return}
	// Inline backgrounds: a highlight's band and a tag's pill, from the same span
	// boxes the draw and the link hit-test read. A box below the admitted height
	// is on a line the pane refused, so it gets no background either. DEFERRED, so
	// they land on top of the container fills below (a callout's fill is opaque
	// once composited: md_over).
	pal := md_palette()
	ox := md_block_origin(lay, cx)
	defer for b in lay.boxes {
		if b.span < 0 || b.span >= len(lay.spans) || b.y + b.h > h + 0.5 {continue}
		st := lay.spans[b.span].style
		if .Highlight in st {
			plat.quads_draw(gfx, qp, []plat.Quad{{pos = {ox + b.x, y + b.y}, size = {b.w, b.h}, color = pal.mark_bg}})
		}
		if .Tag in st {
			// The span's OWN left padding, which the shaper advanced by: md_tag_pad for
			// an inline tag (md_cont_span), the same for a tags property (md_fm_layout),
			// whose right padding also carries the gap to the next pill.
			padx := lay.shape[b.span].pad_l
			r := b.h * 0.5
			plat.quads_draw(gfx, qp, []plat.Quad{{pos = {ox + b.x - padx, y + b.y}, size = {b.w + 2 * padx, b.h}, color = pal.tag_bg, radius = {r, r, r, r}}})
		}
		if .Pill in st {
			// A list property's item (P7): Obsidian's multi-select pill, a 1 px
			// --background-modifier-border outline on nothing. Two quads, the outline
			// and the page inside it -- this runs BEFORE md_block_draw's selection, so
			// a selected pill still reads as selected.
			padx := lay.shape[b.span].pad_l
			ph := md_fm_pill_h(m)
			py := y + b.y + (b.h - ph) * 0.5
			r, e := ph * 0.5, hairline()
			plat.quads_draw(gfx, qp, []plat.Quad{
				{pos = {ox + b.x - padx, py}, size = {b.w + 2 * padx, ph}, color = g_theme[.Md_Border], radius = {r, r, r, r}},
				{pos = {ox + b.x - padx + e, py + e}, size = {b.w + 2 * padx - 2 * e, ph - 2 * e}, color = g_theme[.Bg_Base], radius = {r - e, r - e, r - e, r - e}},
			})
		}
	}
	if lay.cls.fnote > 0 {
		if !lay.in_ctx.fndef {
			// The section's rule, in the middle of the 66 px above the first item.
			plat.quads_draw(gfx, qp, []plat.Quad{{pos = {cx, y - md_fn_rule_dy(m)}, size = {x1 - cx, sx(2)}, color = pal.rule}})
		}
		if len(lay.sh.line_boxes) > 0 {
			lb := lay.sh.line_boxes[0]
			plat.text_draw(gfx, text, fmt.tprintf("%d.", lay.cls.fnote), cx + sx(4), y + lb.y, md_scale(m.s, 0.875), g_theme[.Md_Muted], .Body)
		}
	}
	path := lay.cls.path
	if path.n == 0 {return}
	xs, _, _ := md_cont_layout(m, path)
	prev := lay.in_ctx.path
	rin := f32(0)
	under := g_theme[.Bg_Base] // what a callout's translucent fill composites over (md_over)
	for k in 0 ..< int(path.n) {
		e := path.e[k]
		bridge := md_cont_shares(prev, path, k)
		// Whole pixels: two segments meeting at a fractional y would each
		// antialias the shared row, and a translucent box paints it twice (a seam).
		top := md_cont_px(y - gap if bridge else y)
		bot := md_cont_px(y + h)
		x := cx + xs[k]
		switch e.kind {
		case .Quote:
			plat.quads_draw(gfx, qp, []plat.Quad{{pos = {x, top}, size = {max(m.quote_bar_w, 2), bot - top}, color = pal.quote_bar}})
		case .Callout:
			kind := Md_Callout(e.mark)
			r := sx(4)
			// The block that closes this callout carries its bottom corners.
			closes := blk.ccloses > 0 && md_cont_closes_at(path, k, int(blk.ccloses))
			fill := md_over(md_callout_color(kind, 0.1), under)
			under = fill
			md_box_part(gfx, qp, x, top, (x1 - rin) - x, bot, r, !bridge, closes, fill)
			rin += sx(12)
			if lay.cls.ctitle && k == int(path.n) - 1 && !bridge && h > 0 {
				// The icon: an 18px box at the title's left, baseline-aligned with it.
				if len(lay.sh.line_boxes) > 0 {
					lb := lay.sh.line_boxes[0]
					plat.text_draw(gfx, text, MD_CALLOUT_ICON[kind], x + sx(24), y + lb.y, m.body, md_callout_color(kind), .Body)
					// A foldable callout's chevron, 4 px after the title: pointing right
					// while collapsed, down while open.
					if e.fold != 0 {
						chev := "›" if blk.folded else "⌄"
						plat.text_draw(gfx, text, chev, md_block_origin(lay, cx) + lb.width + sx(MD_CALLOUT_ICON_GAP), y + lb.y, m.body, md_callout_color(kind), .Body)
					}
				}
			}
		case .Bullet, .Task, .Ordered:
			// An indent guide for every ANCESTOR item this block sits under (not for
			// the innermost item on its own opener line, and not for an item whose
			// own text this block is).
			if k == int(path.n) - 1 {continue}
			if !md_cont_is_item(path.e[k + 1].kind) {continue} // only a NESTED LIST has a guide
			// At the ancestor's bullet: its content x less Obsidian's 0.8em hang, plus
			// half a bullet dot.
			gx := cx + md_cont_item_x(m, path, k) - m.list_hang + sx(3)
			plat.quads_draw(gfx, qp, []plat.Quad{{pos = {gx, top}, size = {max(hairline(), 1), bot - top}, color = pal.guide}})
		case .None:
		}
	}
}

// The content x of item k (relative to the column): the left edge of whatever
// follows it on the path, or its own content inset.
@(private = "file")
md_cont_item_x :: proc(m: ^Md_Metrics, path: Md_Path, k: int) -> f32 {
	sub := path
	sub.n = u8(k + 1)
	_, c, _ := md_cont_layout(m, sub)
	return c
}

// Is callout k among the `n` innermost callouts of `path` (the ones that close)?
@(private = "file")
md_cont_closes_at :: proc(path: Md_Path, k, n: int) -> bool {
	seen := 0
	for i := int(path.n) - 1; i >= 0; i -= 1 {
		if path.e[i].kind != .Callout {continue}
		if seen >= n {return false}
		if i == k {return true}
		seen += 1
	}
	return false
}

// --- the parity dump's tree ----------------------------------------------------------

@(private = "file")
Md_Dump_Frame :: struct {
	tag:    string,
	node:   int,
	entry:  Md_Container,
	role:   u8, // 0 list, 1 li, 2 blockquote, 3 callout, 4 callout-content, 5 pre, 6 code, 7 leaf, 8 title, 9 table
	serial: int, // list frames: which list (for looseness)
}

// A block captured without a path (mdparitytest's synthetic blocks) gets the
// path its kind and level imply -- the pre-batch-2 reading.
@(private = "file")
md_cont_dump_path :: proc(b: Md_Dump_Block) -> (p: Md_Path) {
	if b.path.n > 0 {return b.path}
	#partial switch b.kind {
	case .List:
		for k in 0 ..= b.level {
			if k >= MD_MAX_NEST {break}
			e := Md_Container {
				kind = .Bullet,
				col  = u16(2 * k + 2),
				mark = '-',
			}
			if k == b.level {
				e.first = true
				if b.bullet != "•" && len(b.bullet) > 0 {e.kind, e.mark = .Ordered, b.bullet[len(b.bullet) - 1]}
			}
			p.e[p.n] = e
			p.n += 1
		}
	case .Quote:
		for k in 0 ..< min(b.level, MD_MAX_NEST) {
			p.e[p.n] = {kind = .Quote, col = u16(2 * k + 2)}
			p.n += 1
		}
	}
	return
}

// Lists are the same list when their marker family is: a bullet list changes with
// its bullet character, an ordered list with its delimiter (CommonMark 5.3).
@(private = "file")
md_cont_same_list :: proc(a, b: Md_Container) -> bool {
	ao, bo := a.kind == .Ordered, b.kind == .Ordered
	return ao == bo && a.mark == b.mark
}

// The flat captured blocks grouped into Obsidian's containers by their PATH.
md_cont_dump_nodes :: proc(d: ^Md_Dump, allocator := context.temp_allocator) -> []Md_Dump_Node {
	loose := make([dynamic]bool, 0, 8, context.temp_allocator)
	// Twice: the first pass only learns which lists are LOOSE (a blank line between
	// two of their items' direct children), which the second needs before it emits
	// a list's first item. Looseness has no geometry in Obsidian's reading view
	// (a loose item's `p` has no margins there), only the `li > p` structure, so it
	// is a property the dump states and the draw does not need.
	_ = md_cont_dump_build(d, &loose, false, context.temp_allocator)
	return md_cont_dump_build(d, &loose, true, allocator)
}

@(private = "file")
md_cont_dump_build :: proc(d: ^Md_Dump, loose: ^[dynamic]bool, final: bool, allocator := context.temp_allocator) -> []Md_Dump_Node {
	nodes := make([dynamic]Md_Dump_Node, 0, 64, allocator)
	stack := make([dynamic]Md_Dump_Frame, 0, 16, context.temp_allocator)
	serials := 0
	push :: proc(nodes: ^[dynamic]Md_Dump_Node, stack: ^[dynamic]Md_Dump_Frame, tag, cls: string, role: u8, entry: Md_Container = {}, serial := 0) -> int {
		parent := stack[len(stack) - 1].node if len(stack) > 0 else -1
		append(nodes, Md_Dump_Node{d = len(stack), parent = parent, tag = tag, cls = cls})
		append(stack, Md_Dump_Frame{tag = tag, node = len(nodes) - 1, entry = entry, role = role, serial = serial})
		return len(nodes) - 1
	}
	leaf :: proc(nodes: ^[dynamic]Md_Dump_Node, stack: ^[dynamic]Md_Dump_Frame, n: Md_Dump_Node) -> int {
		v := n
		v.d = len(stack)
		v.parent = stack[len(stack) - 1].node if len(stack) > 0 else -1
		append(nodes, v)
		return len(nodes) - 1
	}
	pop_to :: proc(stack: ^[dynamic]Md_Dump_Frame, keep: int) {if len(stack) > keep {resize(stack, keep)}}
	runs_into :: proc(nodes: ^[dynamic]Md_Dump_Node, stack: ^[dynamic]Md_Dump_Frame, runs: []Md_Dump_Run, keep: proc(r: Md_Dump_Run, data: rawptr) -> []Md_Dump_Box = nil, data: rawptr = nil, weight := 0) {
		for r in runs {
			if .Label in r.style {continue} // P10's label: drawn, not document text
			boxes := r.boxes if keep == nil else keep(r, data)
			if keep != nil && len(boxes) == 0 {continue}
			depth := len(stack)
			for st in MD_DUMP_INLINE_ORDER {
				if st not_in r.style {continue}
				el := push(nodes, stack, MD_DUMP_INLINE_TAG[st], MD_DUMP_INLINE_CLS[st], 7)
				// md_block_draw's own condition for the chip: code, not inside a link.
				if (st == .Code || st == .Kbd || st == .Math) && .Link not_in r.style {nodes[el].deco, nodes[el].bg = true, md_palette().code_bg}
				if st == .Sup {push(nodes, stack, "a", "footnote-link", 7)} // <sup><a>[n]</a></sup>
			}
			// A plain run inherits the enclosing element's asked-for weight (a heading's),
			// as #text does in the DOM (batch 1's md_dump_weight).
			w := weight if r.style & {.Bold, .Code} == {} else 0
			leaf(nodes, stack, Md_Dump_Node{tag = "#text", text = r.text, lines = boxes, css = true, px = r.px, set = r.set, family = r.family, color = r.color, weight = w})
			resize(stack, depth)
		}
	}
	block_css :: proc(n: ^Md_Dump_Node, b: Md_Dump_Block) {
		n.css, n.px, n.lead, n.set, n.family, n.color = true, b.px, b.lead, b.set, b.family, b.color
		n.x, n.y, n.w, n.h = b.x, b.y, b.w, b.h - b.ctail // the leaf, not the box's tail
	}
	same :: proc(f: Md_Dump_Frame, e: Md_Container, role: u8) -> bool {
		return f.role == role && f.entry.kind == e.kind && f.entry.col == e.col && f.entry.mark == e.mark
	}

	pal := md_palette()
	trow := 0 // the row index within the open table, separator included (md_zebra_row's)
	pending_blank := false
	mermaid := -1 // the open mermaid fence's div node (P10), or -1
	for b in d.blocks {
		if b.kind == .Blank {
			pending_blank = true
			continue
		}
		path := md_cont_dump_path(b)
		xs, content, _ := md_cont_layout(&d.m, path)
		// --- the containers -----------------------------------------------------
		fi := 0
		outer_rpad := f32(0)
		reused_lists: [MD_MAX_NEST]int // path index -> list serial reused, or -1
		for k in 0 ..< MD_MAX_NEST {reused_lists[k] = -1}
		for k in 0 ..< int(path.n) {
			e := path.e[k]
			switch e.kind {
			case .Quote:
				if !e.first && fi < len(stack) && same(stack[fi], e, 2) {
					fi += 1
					continue
				}
				pop_to(&stack, fi)
				q := push(&nodes, &stack, "blockquote", "", 2, e)
				nodes[q].deco, nodes[q].border = true, pal.quote_bar
				fi += 1
			case .Callout:
				if !e.first && fi + 1 < len(stack) && same(stack[fi], e, 3) && stack[fi + 1].role == 4 {
					fi += 2
					outer_rpad += sx(12)
					continue
				}
				pop_to(&stack, fi)
				cn := push(&nodes, &stack, "div", "callout", 3, e)
				nodes[cn].x, nodes[cn].y = d.cx + xs[k], b.y
				nodes[cn].w = d.column - xs[k] - outer_rpad
				if b.ctitle && k == int(path.n) - 1 {
					t := push(&nodes, &stack, "div", "callout-title", 8)
					block_css(&nodes[t], b)
					// The title's weight is its div's (600), not a <strong>.
					truns := make([]Md_Dump_Run, len(b.runs), context.temp_allocator)
					for r, i in b.runs {
						truns[i] = r
						truns[i].style -= {.Bold}
					}
					runs_into(&nodes, &stack, truns)
					pop_to(&stack, fi + 1)
				}
				push(&nodes, &stack, "div", "callout-content", 4, e)
				fi += 2
				outer_rpad += sx(12)
			case .Bullet, .Task, .Ordered:
				// Same list: same marker family at the same place on the path. NOT the same
			// content column -- `9.` and `10.` are one list.
			lf := fi < len(stack) && stack[fi].role == 0 && md_cont_same_list(stack[fi].entry, e)
				if lf && !e.first && fi + 1 < len(stack) && stack[fi + 1].role == 1 {
					reused_lists[k] = stack[fi].serial
					fi += 2
					continue
				}
				if lf {
					reused_lists[k] = stack[fi].serial
					pop_to(&stack, fi + 1)
				} else {
					pop_to(&stack, fi)
					serial := serials
					serials += 1
					for serial >= len(loose) {append(loose, false)}
					push(&nodes, &stack, "ol" if e.kind == .Ordered else "ul", "", 0, e, serial)
				}
				push(&nodes, &stack, "li", "", 1, e, stack[fi].serial)
				fi += 2
			case .None:
			}
		}
		// A fence's body and close stay inside the pre its open pushed.
		keep := fi
		if (b.kind == .Fence_Body || b.kind == .Fence_Close) && fi < len(stack) && stack[fi].role == 5 {keep = fi + 2}
		if b.kind == .Table && fi < len(stack) && stack[fi].role == 9 {keep = fi + 1}
		fn_open := b.fnote > 0 && fi == 0 && len(stack) > 0 && stack[0].tag == "ol" && stack[0].entry.mark == 'f'
		if fn_open {keep = 1}
		pop_to(&stack, keep)
		// LOOSENESS: a blank line, then a direct child of an item of a list that
		// continues past it.
		if pending_blank && !final {
			for k in 0 ..< int(path.n) {
				if reused_lists[k] >= 0 && int(path.n) == k + 1 && reused_lists[k] < len(loose) {loose[reused_lists[k]] = true}
			}
		}
		pending_blank = false
		// Every open callout grows to cover this block.
		for f in stack {
			if f.role != 3 {continue}
			n := &nodes[f.node]
			n.h = max(n.h, b.y + b.h - n.y)
		}
		if b.ctitle {continue} // the title went into its callout above
		in_loose := false
		if len(stack) > 0 && stack[len(stack) - 1].role == 1 {
			s := stack[len(stack) - 1].serial
			in_loose = s < len(loose) && loose[s]
		}
		// --- the leaf -------------------------------------------------------------
		switch b.kind {
		case .Blank:
		case .Fence_Open:
			if b.label == "mermaid" {
				// P10: Obsidian draws a diagram (div.mermaid > svg) where Newtpad shows
				// the labeled source. Dumped as the div, one box over the whole fence,
				// so what follows still pairs with Obsidian's next element.
				n := Md_Dump_Node{tag = "div", cls = "mermaid"}
				block_css(&n, b)
				n.x, n.w = d.cx + content, d.column - content - outer_rpad
				mermaid = leaf(&nodes, &stack, n)
				continue
			}
			pre := push(&nodes, &stack, "pre", "", 5)
			nodes[pre].x, nodes[pre].y, nodes[pre].w, nodes[pre].h = d.cx + content, b.y, d.column - content - outer_rpad, b.h
			nodes[pre].deco, nodes[pre].bg = true, pal.code_bg
			push(&nodes, &stack, "code", "", 6)
		case .Fence_Body, .Fence_Close:
			if mermaid >= 0 {
				nodes[mermaid].h = b.y + b.h - b.ctail - nodes[mermaid].y
				if b.kind == .Fence_Close {mermaid = -1}
				continue
			}
			if len(stack) == 0 || stack[len(stack) - 1].role != 6 {
				pre := push(&nodes, &stack, "pre", "", 5)
				nodes[pre].x, nodes[pre].y, nodes[pre].w = d.cx + content, b.y, d.column - content - outer_rpad
				nodes[pre].deco, nodes[pre].bg = true, pal.code_bg
				push(&nodes, &stack, "code", "", 6)
			}
			pre := stack[len(stack) - 2].node
			nodes[pre].h = b.y + b.h - b.ctail - nodes[pre].y
			if b.kind == .Fence_Body {runs_into(&nodes, &stack, b.runs)}
			if b.kind == .Fence_Close {pop_to(&stack, len(stack) - 2)}
		case .Table:
			if len(stack) == 0 || stack[len(stack) - 1].role != 9 {
				push(&nodes, &stack, "table", "", 9)
				trow = 0
			}
			row := trow
			trow += 1
			if b.is_sep {continue}
			tdepth := len(stack)
			tr := push(&nodes, &stack, "tr", "", 10)
			nodes[tr].x, nodes[tr].y, nodes[tr].h = b.x, b.y, b.h
			nodes[tr].w = md_table_extent(b.tcols)
			Cell :: struct {
				lo, hi: f32,
			}
			for c in b.tcols {
				cell := push(&nodes, &stack, "th" if b.tbl_first else "td", "", 10)
				block_css(&nodes[cell], b)
				nodes[cell].x, nodes[cell].w = b.x + c.x, c.w
				// md_block_draw's table quads: rules on every cell, the header fill on
				// the first row, the band on md_zebra_row's rows, nothing elsewhere.
				nodes[cell].deco, nodes[cell].border = true, pal.table_rule
				if b.tbl_first {
					nodes[cell].bg = pal.table_head
				} else if md_zebra_row(row) {
					nodes[cell].bg = pal.table_zebra
				}
				span := Cell{b.x + c.x, b.x + c.x + c.w}
				in_cell :: proc(r: Md_Dump_Run, data: rawptr) -> []Md_Dump_Box {
					s := (^Cell)(data)
					out := make([dynamic]Md_Dump_Box, 0, 1, context.temp_allocator)
					for bx in r.boxes {if bx.x >= s.lo - 0.5 && bx.x < s.hi {append(&out, bx)}}
					return out[:]
				}
				runs_into(&nodes, &stack, b.runs, in_cell, &span)
				pop_to(&stack, tdepth + 1)
			}
			pop_to(&stack, tdepth)
		case .Rule:
			n := Md_Dump_Node{tag = "hr"}
			block_css(&n, b)
			n.x, n.w = d.cx + content, d.column - content - outer_rpad
			n.deco, n.border = true, pal.rule
			leaf(&nodes, &stack, n)
		case .Front_Matter:
			n := Md_Dump_Node{tag = "div", cls = "metadata-container"}
			block_css(&n, b)
			leaf(&nodes, &stack, n)
		case .Heading, .Para, .Quote:
			if b.fnote > 0 {
				// section.footnotes > hr + ol > li > p (the section is transparent to
				// the comparer, so it is not emitted).
				if !fn_open {
					hr := Md_Dump_Node{tag = "hr"}
					hr.x, hr.y, hr.w, hr.h = d.cx, b.y - md_fn_rule_dy(&d.m), d.column, sx(2)
					hr.deco, hr.border = true, pal.rule
					leaf(&nodes, &stack, hr)
					push(&nodes, &stack, "ol", "", 0, Md_Container{kind = .Ordered, mark = 'f'})
				}
				push(&nodes, &stack, "li", "", 1)
				n := Md_Dump_Node{tag = "p"}
				block_css(&n, b)
				// The li's padding is the li's, not the p's: Obsidian's p is the text's own
				// height, inset by it at both edges.
				n.y, n.h = n.y + b.lpad, max(0, n.h - b.lpad)
				idx := leaf(&nodes, &stack, n)
				append(&stack, Md_Dump_Frame{tag = "p", node = idx, role = 7})
				runs_into(&nodes, &stack, b.runs)
				pop_to(&stack, 1)
				continue
			}
			if b.label == "math" {
				// P10: a `$$` block is Obsidian's div.math-block (MathJax inside); here
				// the labeled TeX source. One box, no runs.
				n := Md_Dump_Node{tag = "div", cls = "math math-block"}
				block_css(&n, b)
				leaf(&nodes, &stack, n)
				continue
			}
			tag := "p"
			if b.kind == .Heading {tag = fmt.aprintf("h%d", clamp(b.level, 1, 6), allocator = context.temp_allocator)}
			n := Md_Dump_Node{tag = tag}
			block_css(&n, b)
			if b.kind == .Heading {n.weight = md_heading_weight(b.level)}
			idx := leaf(&nodes, &stack, n)
			append(&stack, Md_Dump_Frame{tag = tag, node = idx, role = 7})
			runs_into(&nodes, &stack, b.runs, weight = n.weight)
			pop_to(&stack, len(stack) - 1)
		case .List:
			li := stack[len(stack) - 1].node if len(stack) > 0 && stack[len(stack) - 1].role == 1 else -1
			if li < 0 {
				li = push(&nodes, &stack, "li", "", 1)
			}
			cls := ""
			if b.task {cls = "is-checked task-list-item" if b.done else "task-list-item"}
			nodes[li].cls = cls
			block_css(&nodes[li], b)
			// A loose item's bullet is not dumped: its li then holds only the p, as
			// Obsidian's does, and the li is not a leaf of its own (a task keeps its
			// checkbox, which Obsidian's li holds too).
			if b.marker[2] > 0 && (!in_loose || b.task) {
				mk := Md_Dump_Node{tag = "input" if b.task else "span", cls = "task-list-item-checkbox" if b.task else "list-bullet"}
				mk.x, mk.y, mk.w, mk.h = b.marker[0], b.marker[1], b.marker[2], b.marker[3]
				// md_block_draw's marker colors: a done box filled with its tick
				// knocked out, an open box outlined, a bullet or number as text.
				mk.deco = true
				if !b.task {
					mk.fg = pal.marker
				} else if b.done {
					mk.border, mk.bg, mk.tick = pal.box_fill, pal.box_fill, pal.box_tick
				} else {
					mk.border = pal.box_border
				}
				leaf(&nodes, &stack, mk)
			}
			if in_loose {
				n := Md_Dump_Node{tag = "p"}
				block_css(&n, b)
				// The li's padding is the li's, not the p's: Obsidian's p is the text's own
				// height, inset by it at both edges.
				n.y, n.h = n.y + b.lpad, max(0, n.h - b.lpad)
				idx := leaf(&nodes, &stack, n)
				append(&stack, Md_Dump_Frame{tag = "p", node = idx, role = 7})
				runs_into(&nodes, &stack, b.runs)
				pop_to(&stack, len(stack) - 1)
			} else {
				runs_into(&nodes, &stack, b.runs)
			}
		}
	}
	// Containers that were given no rect of their own take the union of their
	// children's; walked backwards so a child is final before its parent reads it.
	has := make([]bool, len(nodes), context.temp_allocator)
	for n, i in nodes {has[i] = n.w > 0 || n.h > 0 || n.tag == "#text"}
	for i := len(nodes) - 1; i >= 0; i -= 1 {
		// An li's bottom padding sits below everything it holds (md_walk adds it where
		// the item closes, as gap): its children are final here, so add it now, before
		// the li grows its own parent.
		if nodes[i].tag == "li" && has[i] {nodes[i].h += d.m.list_pad}
		n := nodes[i]
		r := [4]f32{n.x, n.y, n.x + n.w, n.y + n.h}
		if n.tag == "#text" {
			if len(n.lines) == 0 {continue}
			r = {1e9, 1e9, -1e9, -1e9}
			for l in n.lines {r = {min(r[0], l.x), min(r[1], l.y), max(r[2], l.x + l.w), max(r[3], l.y + l.h)}}
		} else if !has[i] {continue}
		p := n.parent
		if p < 0 {continue}
		pt := nodes[p].tag
		grows := pt == "li" || pt == "ul" || pt == "ol" || pt == "blockquote" || pt == "table" || (pt == "div" && nodes[p].cls == "callout-content")
		if has[p] && !grows {continue}
		q := &nodes[p]
		if q.w <= 0 && q.h <= 0 {
			q.x, q.y, q.w, q.h = r[0], r[1], r[2] - r[0], r[3] - r[1]
		} else {
			x0, y0 := min(q.x, r[0]), min(q.y, r[1])
			x1, y1 := max(q.x + q.w, r[2]), max(q.y + q.h, r[3])
			q.x, q.y, q.w, q.h = x0, y0, x1 - x0, y1 - y0
		}
		has[p] = true
	}
	return nodes[:]
}

// The inline element each run style is dumped as, outermost first.
MD_DUMP_INLINE_ORDER := [?]Md_Style{.Sup, .HSup, .Sub, .Tag, .Wiki, .Link, .Highlight, .Bold, .Italic, .Under, .Strike, .Kbd, .Math, .Code}
MD_DUMP_INLINE_TAG := [Md_Style]string {
	.Link      = "a",
	.Bold      = "strong",
	.Italic    = "em",
	.Strike    = "del",
	.Code      = "code",
	.Highlight = "mark",
	.Tag       = "a",
	.Sup       = "sup",
	.Wiki      = "a",
	.Under     = "u",
	.Kbd       = "kbd",
	.Sub       = "sub",
	.Math      = "span",
	.Ext       = "a",
	.HSup      = "sup",
	.Label     = "",
	.Pill      = "", // inside the properties panel, which the comparer treats as one leaf
	.Allow     = "", // the HTML reader's placeholder action; never in a Markdown note
}
MD_DUMP_INLINE_CLS := #partial [Md_Style]string {
	.Link = "external-link",
	.Tag  = "tag",
	.Sup  = "footnote-ref",
	.Wiki = "internal-link",
	.Math = "math math-inline",
}

// --- Obsidian's inline syntax (look only) --------------------------------------------
//
// Post-processes md_inline's runs; code and link runs pass through untouched, so
// none of this reaches inside `code` or a link label. What Obsidian's reading view
// does, from the obsidian-syntax, tags, comments and footnotes references:
//   %%comment%%    removed (a paragraph that is nothing but a comment is not drawn)
//   ==highlight==  <mark>: same face, a yellow band behind it
//   #tag           <a class="tag">: 0.875 em, accent, a pill behind it. A tag starts
//                  at the start or after whitespace and runs over letters, digits,
//                  `_`, `-` and `/`; all-digit `#123` and a bare `#` are not tags.
//   [^label]       <sup><a>[n]</a></sup>: n is the label's order of FIRST REFERENCE
//                  in the document (md_cont_fn_number).
// The pill's 9.1 px side padding is reserved in the line (Shape_Span.pad_l/pad_r,
// batch 4), so the text after a tag sits where Obsidian's does.

md_tag_pad :: proc(m: ^Md_Metrics) -> f32 {return md_scale(m.s, 0.57)} // 0.65 em of the tag's 14 px: 9.1 at 16
MD_WIKI_UNRESOLVED_ALPHA :: f32(0.7) // `.is-unresolved { opacity: 0.7 }`

md_cont_inline :: proc(runs: []Md_Run, doc: ^Document) -> []Md_Run {
	out := make([dynamic]Md_Run, 0, len(runs) + 4, context.temp_allocator)
	in_comment, in_mark := false, false
	// H1: the HTML reader's shadow has no Obsidian syntax -- its `%%`, `==`, `#tag`,
	// `[[` and `[^` are the page's text, which escapes cannot protect here (this runs
	// after md_inline removed them). Its runs pass unchanged, and still get the
	// leading-space trim below.
	shadow := is_shadow(doc)
	for r in runs {
		if r.code || r.link || shadow {
			if !in_comment {append(&out, r)}
			continue
		}
		s := r.text
		start := 0
		flush :: proc(out: ^[dynamic]Md_Run, base: Md_Run, text: string, mark: bool) {
			if len(text) == 0 {return}
			v := base
			v.text = text
			v.mark = mark || base.mark
			append(out, v)
		}
		i := 0
		for i < len(s) {
			if i + 1 < len(s) && s[i] == '%' && s[i + 1] == '%' {
				if !in_comment {flush(&out, r, s[start:i], in_mark)}
				in_comment = !in_comment
				i += 2
				start = i
				continue
			}
			if in_comment {
				i += 1
				start = i
				continue
			}
			if i + 1 < len(s) && s[i] == '=' && s[i + 1] == '=' {
				// Opens only if a closer follows in this run (Obsidian needs a pair).
				if in_mark || strings.contains(s[i + 2:], "==") {
					flush(&out, r, s[start:i], in_mark)
					in_mark = !in_mark
					i += 2
					start = i
					continue
				}
			}
			if s[i] == '#' && (i == 0 || s[i - 1] == ' ' || s[i - 1] == '\t') {
				j := i + 1
				digits := true
				for j < len(s) {
					c := s[j]
					ok := c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '_' || c == '-' || c == '/' || c >= 0x80
					if !ok {break}
					if !(c >= '0' && c <= '9') {digits = false}
					j += 1
				}
				if j > i + 1 && !digits {
					flush(&out, r, s[start:i], in_mark)
					t := r
					t.text = s[i:j]
					t.tag = true
					append(&out, t)
					i = j
					start = i
					continue
				}
			}
			if i + 3 < len(s) && s[i] == '[' && s[i + 1] == '[' {
				// [[target|alias]] draws as the alias, else the target.
				k := strings.index(s[i + 2:], "]]")
				if k > 0 && base.find_byte(s[i + 2:i + 2 + k], '\n') < 0 {
					inner := s[i + 2:i + 2 + k]
					target := inner
					if bar := base.find_byte(inner, '|'); bar >= 0 {
						target, inner = inner[:bar], inner[bar + 1:]
					} else {
						inner = md_wiki_label(inner) // [[x#h]] reads "x > h", as Obsidian shows it
					}
					flush(&out, r, s[start:i], in_mark)
					t := r
					t.text = inner
					t.wiki = true
					t.url = target // what Ctrl+click opens (P1)
					t.unresolved = !md_sibling_resolves(doc, target)
					append(&out, t)
					i += 2 + k + 2
					start = i
					continue
				}
			}
			if i + 2 < len(s) && s[i] == '[' && s[i + 1] == '^' {
				k := base.find_byte(s[i + 2:], ']')
				if k > 0 {
					label := s[i + 2:i + 2 + k]
					if n, ok := md_cont_fn_number(doc, label); ok {
						flush(&out, r, s[start:i], in_mark)
						t := r
						t.text = fmt.tprintf("[%d]", n)
						t.sup = true
						append(&out, t)
						i += 2 + k + 1
						start = i
						continue
					}
				}
			}
			i += 1
		}
		if !in_comment {flush(&out, r, s[start:], in_mark)}
	}
	// A block's leading white space collapses (a comment removed from the front of
	// a paragraph leaves none behind).
	for len(out) > 0 && !out[0].code {
		out[0].text = strings.trim_left(out[0].text, " \t")
		if len(out[0].text) > 0 {break}
		ordered_remove(&out, 0)
	}
	return out[:]
}

// The styles and face the Obsidian syntax adds to one draft span (the hook in
// md_layout_build's run loop).
md_cont_span :: proc(d: ^Md_Draft_Span, run: Md_Run, m: ^Md_Metrics) {
	if run.mark {d.style += {.Highlight}}
	if run.tag {
		d.style += {.Tag}
		d.px = md_scale(m.s, 0.875)
		d.color = g_theme[.Link] // --link-color: tags, internal links, footnote refs (ref dumps)
		// The pill's side padding is the TAG's (`.tag { padding: 0.25em 0.65em }`): the
		// text after a tag moves by it, and md_cont_draw paints the pill from it.
		d.pad_l, d.pad_r = md_tag_pad(m), md_tag_pad(m)
	}
	if run.wiki {
		d.style += {.Wiki}
		d.color = g_theme[.Link] // --link-color: tags, internal links, footnote refs (ref dumps)
		// P1: an [[x]] with no the project notes beside the file is `.is-unresolved`, opacity 0.7.
		if run.unresolved {d.color.a *= MD_WIKI_UNRESOLVED_ALPHA}
	}
	if run.sup {
		// <sup>: font-size `smaller` (1/1.2), raised by CSS's `super` -- Chrome's
		// parent font size / 3 + 1px (6.33 px at 16) -- in an inline box of the
		// paragraph's own line-height ratio, which grows the line 3.3 px at 16 as
		// Obsidian's does.
		d.style += {.Sup}
		d.px = m.s / 1.2
		d.rise = m.s / 3 + m.s / 16
		d.box = d.px * (m.body_lead / m.body)
		d.color = g_theme[.Link] // --link-color: tags, internal links, footnote refs (ref dumps)
	}
}

// Is this paragraph text nothing but %%comments%% (and space)? Obsidian draws no
// block for it.
md_cont_all_comment :: proc(s: string) -> bool {
	t := strings.trim_space(s)
	// An HTML comment block (`<!-- ... -->`, batch 4) is hidden the same way.
	if strings.has_prefix(t, "<!--") {
		for strings.has_prefix(t, "<!--") {
			k := strings.index(t, "-->")
			if k < 0 {return false}
			t = strings.trim_space(t[k + 3:])
		}
		return len(t) == 0
	}
	if !strings.has_prefix(t, "%%") {return false}
	in_c := false
	i := 0
	for i < len(t) {
		if i + 1 < len(t) && t[i] == '%' && t[i + 1] == '%' {
			in_c = !in_c
			i += 2
			continue
		}
		if !in_c && t[i] != ' ' && t[i] != '\t' && t[i] != '\n' {return false}
		i += 1
	}
	return true
}

// --- footnotes ----------------------------------------------------------------------

MD_FN_SCAN_MAX :: 4 * 1024 * 1024 // a document larger than this shows labels, not numbers

@(private = "file")
Md_Fn_Cache :: struct {
	doc:    ^Document,
	rev:    u64,
	length: int,
	labels: map[string]int,
}
@(private = "file")
g_md_fn: Md_Fn_Cache

// A `[^label]` reference's number: its order of first reference in the document,
// definitions (`[^label]:` at a line start) not counting as references. Rebuilt
// once per document revision; `ok` is false for a document over MD_FN_SCAN_MAX or
// a label nothing references.
md_cont_fn_number :: proc(doc: ^Document, label: string) -> (n: int, ok: bool) {
	if doc == nil || len(label) == 0 {return}
	if g_md_fn.doc != doc || g_md_fn.rev != doc.revision || g_md_fn.length != doc.pt.length {
		for k in g_md_fn.labels {delete(k)}
		clear(&g_md_fn.labels)
		g_md_fn.doc, g_md_fn.rev, g_md_fn.length = doc, doc.revision, doc.pt.length
		if doc.pt.length <= MD_FN_SCAN_MAX {
			buf := make([]u8, doc.pt.length, context.temp_allocator)
			got := base.pt_read(&doc.pt, 0, buf)
			s := string(buf[:got])
			next := 1
			for i := 0; i + 2 < len(s); i += 1 {
				if s[i] != '[' || s[i + 1] != '^' {continue}
				k := base.find_byte(s[i + 2:min(len(s), i + 2 + 128)], ']')
				if k <= 0 {continue}
				lab := s[i + 2:i + 2 + k]
				if strings.index_any(lab, " \t\n") >= 0 {continue}
				line_start := i == 0 || s[i - 1] == '\n'
				def := line_start && i + 2 + k + 1 < len(s) && s[i + 2 + k + 1] == ':'
				if def {continue}
				if lab in g_md_fn.labels {continue}
				g_md_fn.labels[strings.clone(lab)] = next
				next += 1
			}
		}
	}
	n, ok = g_md_fn.labels[label]
	return
}

// A footnote definition line, `[^label]: text`: its label and text.
md_cont_fn_def :: proc(line: string) -> (label, text: string, ok: bool) {
	if !strings.has_prefix(line, "[^") {return}
	k := strings.index(line, "]:")
	if k <= 2 {return}
	return line[2:k], strings.trim_left(line[k + 2:], " \t"), true
}

// --- the task toggle (P3) -------------------------------------------------------------
//
// A click on a preview checkbox, or Md_Toggle_Task from the palette at the caret's
// line, flips the item's `[ ]`/`[x]` IN THE BUFFER: one byte through
// doc_replace_range, so one undo step. The click resolves through md_preview_task_at,
// which runs the same md_pass the draw runs and reads the checkbox rectangle the
// parity dump captures (the seam mdconttest checks against drawn pixels).
//
// SAFETY: the layout a click was resolved against may be stale (an edit, a reload
// from disk, a background change between the frame that was drawn and the click),
// so the write re-derives the box from the BUFFER: the line's container path from
// md_ctx_seed + md_ctx_step, the item must be a task opened on that very line, and
// the three bytes there must be `[`, the state the click saw, `]`. Anything else is
// refused with a note and nothing is written. The table and filter views refuse in
// md_task_toggle_dispatch itself (the command is NOT on command_mutates_doc, which
// the Preview refuses wholesale). The palette route acts on the caret's line and
// is refused in the full Preview, where no caret is drawn. The pending click is
// consumed by command_dispatch on entry, so a refused click cannot linger.

// The pending click: the line start of the clicked task and the state drawn. -1
// when the command comes from the palette (the caret's line, either state). Read
// and reset by command_dispatch on entry.
g_md_task_click := -1
g_md_task_done := false

// The task checkbox under (mx, my) in the preview pane, if any. A few pixels of
// slack around the box, never beyond half the gap to the text.
@(optimization_mode = "favor_size")
md_preview_task_at :: proc(gfx: ^plat.Gfx, text: ^plat.Text, doc: ^Document, px, winw, winh, split_frac, mx, my: f32) -> (line_start: int, done, ok: bool) {
	// The HTML reader's shadow is read-only: its line starts are
	// shadow offsets, and the toggle would write them into the HTML source.
	if is_shadow(doc) {return}
	x0, x1, ytop, ybot, pok := md_pane_box(doc, winw, winh, split_frac)
	if !pok || my < ytop || my >= ybot || mx < x0 || mx >= x1 {return}
	d := Md_Dump {
		blocks      = make([dynamic]Md_Dump_Block, 0, 64, context.temp_allocator),
		places_only = true,
	}
	md_pass(gfx, nil, text, doc, px, x0, x1, ytop, ybot, doc.md_top, nil, nil, &d)
	slack := sx(3)
	for b in d.blocks {
		if b.kind != .List || !b.task || b.marker[2] <= 0 {continue}
		r := b.marker
		if mx >= r[0] - slack && mx < r[0] + r[2] + slack && my >= r[1] - slack && my < r[1] + r[3] + slack {
			// Clickable only where a toggle would be accepted: no hand cursor and no
			// click on a box whose line md_task_box_at refuses (a guessed fence state,
			// an inexact seed). The box still draws -- the preview's reading is a
			// best guess -- but it never promises a write it will not make.
			if _, _, ok := md_task_box_at(doc, b.start); !ok {return}
			return b.start, b.done, true
		}
	}
	return
}

// The foldable callout title under a preview point: the title line's offset (the
// key md_fold_toggle takes). From the SAME pass the draw runs (md_pass's dump), over
// the title block less its closing air -- the box's top padding and the title row,
// as wide as the callout.
@(optimization_mode = "favor_size")
md_preview_fold_at :: proc(gfx: ^plat.Gfx, text: ^plat.Text, doc: ^Document, px, winw, winh, split_frac, mx, my: f32) -> (at: int, ok: bool) {
	x0, x1, ytop, ybot, pok := md_pane_box(doc, winw, winh, split_frac)
	if !pok || my < ytop || my >= ybot || mx < x0 || mx >= x1 {return}
	d := Md_Dump {
		blocks      = make([dynamic]Md_Dump_Block, 0, 64, context.temp_allocator),
		places_only = true,
	}
	md_pass(gfx, nil, text, doc, px, x0, x1, ytop, ybot, doc.md_top, nil, nil, &d)
	for b in d.blocks {
		if !b.ctitle || b.path.n == 0 {continue}
		e := b.path.e[b.path.n - 1]
		if e.kind != .Callout || e.fold == 0 {continue}
		xs, _, _ := md_cont_layout(&d.m, b.path)
		bx := d.cx + xs[b.path.n - 1]
		if mx >= bx && mx < d.cx + d.column && my >= b.y && my < b.y + b.h - b.ctail {
			return b.start, true
		}
	}
	return
}

// Where the `[` of the task opened on the line at `ls` is, from the buffer alone.
// Refuses (ok = false) whenever it cannot be SURE: `ls` that is not a line start
// (an offset captured before an edit moved the line), a context seed that hit its
// look-back bound (the line is then read locally, and a local reading is a guess
// about nesting and about a fence opened further up -- fine for drawing, not for
// writing), a fence, a capped line.
md_task_box_at :: proc(doc: ^Document, ls: int) -> (at: int, done, ok: bool) {
	if doc == nil || ls < 0 || ls >= doc.pt.length {return}
	if ls > 0 {
		prev: [1]u8
		if base.pt_read(&doc.pt, ls - 1, prev[:]) != 1 || prev[0] != '\n' {return}
	}
	// The draw's own fence answer first (md_walk seeds the same way); the container
	// seed overrides it only when exact.
	f, _ := md_fence_seed(doc, ls)
	known := false
	ctx := md_ctx_seed(doc, ls, &f, &known)
	if !ctx.exact {return}
	// The fence state is a GUESS (md_fence_known: a file-backed file, or no lex index yet
	// past the resync window): "not in a fence" guessed wrong would write the tick
	// into a code block. Refused, as an inexact container seed is.
	if !known {return}
	if f.n > 0 {return} // inside a fence: not a task
	buf: [RENDER_LINE_CAP]u8
	line, _, capped := md_line_at(doc, ls, buf[:])
	if capped {return}
	if len(line) > 0 && line[len(line) - 1] == '\r' {line = line[:len(line) - 1]}
	path, off, _ := md_ctx_step(ctx, line, false)
	if path.n == 0 {return}
	inner := path.e[path.n - 1]
	if inner.kind != .Task || !inner.first {return}
	rest := line[off:]
	if len(rest) < 3 || rest[0] != '[' || rest[2] != ']' {return}
	switch rest[1] {
	case ' ':
		return ls + off, false, true
	case 'x', 'X':
		return ls + off, true, true
	}
	return
}

@(optimization_mode = "favor_size")
md_task_toggle_dispatch :: proc(app: ^App, doc: ^Document, click: int, want: bool) {
	// NOT on command_mutates_doc: that list is refused in every read-only VIEW, and
	// the Preview is one -- the very view a checkbox is clicked in. So the guards
	// are here: a non-text document (hex, binary) has no tasks; the grid and the
	// filter view are refused, as their own writers are.
	if doc == nil || doc.kind != .Text {return}
	// H7: an HTML tab is read-only from its reader, and the
	// palette route would act on the caret's line of the HTML SOURCE, where a
	// `- [ ]` may be text. Refused for the shadow and for the tab alike -- also in
	// Write, where the command is a Markdown command on a page that is not one.
	if HTML_VIEW && (is_shadow(doc) || doc_reader(doc) == .Html) {
		app_note(app, "The task was not changed. An HTML file has no tasks to change.")
		return
	}
	if doc.table || doc.filter {
		app_note(app, "The task was not changed. This does not work from the table or the filter view.")
		return
	}
	ls := click
	if ls < 0 {
		// The palette route acts on the CARET's line, so only where the caret is
		// drawn. The full Preview draws none: the caret there is left over from the
		// editor, on a line the user may not be able to see, and toggling it would
		// be a write the user never pointed at. In the Preview the click is the
		// only route.
		if doc.md_mode == .Preview {
			app_note(app, "No task here. Click a checkbox in Read, or use Split.")
			return
		}
		exact: bool
		ls, exact = base.pt_line_start_cap(&doc.pt, doc.cursor, RENDER_LINE_CAP)
		if !exact {
			app_note(app, "No task here. The line is not a task item.")
			return
		}
	}
	at, done, ok := md_task_box_at(doc, ls)
	if !ok {
		app_note(app, "No task here. The line is not a task item." if click < 0 else "The task was not changed. The preview was out of date, so try again.")
		return
	}
	if click >= 0 && done != want {
		app_note(app, "The task was not changed. The preview was out of date, so try again.")
		return
	}
	cur, anc := doc.cursor, doc.anchor
	nb := [1]u8{' ' if done else 'x'}
	doc_replace_range(doc, at + 1, 1, nb[:])
	// Same length, so the caret and selection the user had are still valid bytes.
	doc.cursor, doc.anchor = min(cur, doc.pt.length), min(anc, doc.pt.length)
}

// The fence state after a line, where the line's container markers end at `off`:
// an open fence closes only on a run of its own character at least as long
// (md_fence_closes); a closed one opens on any fence run.
md_cont_fence_next :: proc(f: Md_Fence, line: string, off: int) -> Md_Fence {
	rest := line[off:] if off <= len(line) else ""
	if f.n > 0 {
		if md_fence_closes(line, f) || md_fence_closes(rest, f) {return {}}
		return f
	}
	if o := md_fence_of(rest); o.n > 0 {return o}
	return md_fence_of(line)
}

// One part of a box that several blocks make together: a callout's, a code block's. `first`
// has the round corners at the top, `last` those at the bottom. Whole pixels from top to bot.
//
// A quad with a round corner is soft on ALL its edges, so where it met the next part a row
// of the page shone through: a fine line across the box. The corners are a small quad of
// their own, and the rest lies over its soft end with hard edges. `col` is opaque.
md_box_part :: proc(gfx: ^plat.Gfx, qp: ^plat.Quad_Pipeline, x, top, w, bot, r: f32, first, last: bool, col: [4]f32) {
	h := bot - top
	if h <= 0 || w <= 0 {return}
	c := f32(int(r + 0.999)) + 1 // the rows with a corner in them
	if first == last || h <= c {
		k := r if first || last else 0
		plat.quads_draw(gfx, qp, []plat.Quad{{pos = {x, top}, size = {w, h}, color = col, radius = {k, k, k, k}}})
		return
	}
	round := min(h, 2 * c)
	plat.quads_draw(gfx, qp, []plat.Quad {
		{pos = {x, top if first else bot - round}, size = {w, round}, color = col, radius = {r, r, r, r}},
		{pos = {x, top + c if first else top}, size = {w, h - c}, color = col},
	})
}

md_cont_px :: #force_inline proc(v: f32) -> f32 {
	return f32(int(v + 0.5)) if v >= 0 else -f32(int(-v + 0.5))
}

// --- wikilinks and embeds: sibling resolution --------------------

// `[[x#h]]` reads "x > h" in Obsidian's preview; `[[#h]]` reads "h".
@(optimization_mode = "favor_size")
md_wiki_label :: proc(target: string) -> string {
	h := base.find_byte(target, '#')
	if h < 0 {return target}
	if h == 0 {return target[1:]}
	return strings.concatenate({target[:h], " > ", target[h + 1:]}, context.temp_allocator)
}

// The file a wikilink or embed target names beside the document: `x` -> `the project notes`,
// `x.png` stays itself, `x#h` and `x|alias` drop their suffix. "" for a
// same-note link (`[[#h]]`), which always resolves.
@(optimization_mode = "favor_size")
md_wiki_file :: proc(target: string) -> string {
	t := target
	if k := strings.index_any(t, "#|^"); k >= 0 {t = t[:k]}
	t = strings.trim_space(t)
	if len(t) == 0 {return ""}
	dot := base.find_last_byte(t, '.')
	sep := strings.last_index_any(t, "\\/")
	if dot > sep && dot > 0 {return t}
	return strings.concatenate({t, ".md"}, context.temp_allocator)
}

// Is the target's file beside this document? (P1: Obsidian searches the whole
// vault; Newtpad has no vault, so "beside the file" is the honest subset.)
//
// A stat, so it goes through link_stat (the single door, which refuses a
// non-local volume WITHOUT a syscall) and a bounded cache, dropped whole when the
// document, its path or its revision changes -- a note created beside the file
// shows as resolved on the next edit. Layout is cached per block, so this runs
// when a block is (re)built, not per frame.
@(private = "file")
Md_Wiki_Cache :: struct {
	doc:      rawptr,
	revision: u64,
	anchor:   string, // OWNED copy of doc.path
	entries:  map[string]bool, // owned keys: the absolute path -> exists
}
@(private = "file")
md_wiki_cache: Md_Wiki_Cache
MD_WIKI_CACHE_CAP :: 256

md_wiki_cache_reset :: proc() {
	for k in md_wiki_cache.entries {delete(k)}
	delete(md_wiki_cache.entries)
	delete(md_wiki_cache.anchor)
	md_wiki_cache = {}
}

when NEWTPAD_TESTS {
	// htmlshadowtest's ABA check: would the footnote or the wikilink cache, as the
	// last lookup left it, answer for `doc`? Each key is compared exactly as its
	// lookup compares it.
	md_caches_would_hit_for_test :: proc(doc: ^Document) -> (fn, wiki: bool) {
		fn = g_md_fn.doc == doc && g_md_fn.rev == doc.revision && g_md_fn.length == doc.pt.length
		c := &md_wiki_cache
		wiki = c.doc == rawptr(doc) && c.revision == doc.revision && c.anchor == doc.path
		return
	}
}

// The absolute path of the target's file and whether it exists, or ok=false when
// there is no anchor (an unsaved document) or the target is not a sibling name.
@(optimization_mode = "favor_size")
md_wiki_abs :: proc(doc: ^Document, target: string) -> (abs: string, exists: bool, ok: bool) {
	f := md_wiki_file(target)
	if f == "" || doc == nil {return}
	abs, ok = link_target_path(doc, f)
	if !ok {return}
	c := &md_wiki_cache
	if c.doc != rawptr(doc) || c.revision != doc.revision || c.anchor != doc.path {
		md_wiki_cache_reset()
		c.doc, c.revision, c.anchor = rawptr(doc), doc.revision, strings.clone(doc.path)
	}
	if v, hit := c.entries[abs]; hit {return abs, v, true}
	// link_resolve's own door: link_stat, which refuses a non-local path without a syscall.
	// A network note resolves by its shape with no stat: its existence is not
	// known, so it is not claimed (as before: "not created yet").
	tgt, rok := link_resolve(doc, abs, Link{len = len(abs), kind = .Path, target_len = len(abs)})
	exists = rok && !tgt.net
	if len(c.entries) < MD_WIKI_CACHE_CAP {c.entries[strings.clone(abs)] = exists}
	return abs, exists, true
}

md_sibling_resolves :: proc(doc: ^Document, target: string) -> bool {
	if md_wiki_file(target) == "" {return true} // [[#heading]]: this note
	_, exists, _ := md_wiki_abs(doc, target)
	return exists
}

// The preview's link hit for a wikilink or embed: a .Path link over the sibling's
// absolute path when it exists (link_follow opens it as a tab), else `missing`
// set to the name -- main.odin notes "No note named x beside this file" rather
// than opening anything.
md_wiki_hit :: proc(doc: ^Document, target: string, rect: plat.Quad, base_y: f32) -> Md_Link_Hit {
	h := Md_Link_Hit{rect = rect, base_y = base_y, url = target}
	abs, exists, ok := md_wiki_abs(doc, target)
	if ok && exists {
		h.text = abs
		h.link = Link{start = 0, len = len(abs), kind = .Path, target_len = len(abs)}
		return h
	}
	name := target
	if k := strings.index_any(name, "#|^"); k >= 0 {name = name[:k]}
	h.missing = name if len(name) > 0 else target
	return h
}
