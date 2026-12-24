// Layer: program — a markdown renderer + preview, toggled per document (Ctrl+M
// cycles Off -> Preview -> Split). Like the table view, the underlying text is
// untouched; this lays the source out with headings, emphasis, code, lists,
// quotes, rules, links and simple tables. Bounded like every viewport pass:
// rendering walks source lines from a scroll offset and stops when the pane
// fills, so a huge markdown file previews without parsing all of it.
//
// Line-based CLASSIFICATION, deliberately: a block's kind comes from its own
// prefix (md_classify is pure -- one line in, one class out, no lookback) and its
// inline content is soft-wrapped to the pane. A block's EXTENT is not line-based:
// md_para_bounds joins a run of prose lines into one CommonMark paragraph and
// absorbs an unmarked line into the list item or blockquote above it. Two
// consequences this header used to list are gone with it -- adjacent lines ARE
// joined now, and a link inside a TABLE cell is clickable again since the cells
// went through the shaper. Emphasis, inline code and tables went the same way in
// batch 17: real bold and italic body faces, a rounded Md_Code_Bg box behind an
// inline code span, and md_table_ensure aligning a table's columns across rows.
package main

import fmt "src:say"
import "core:strings"
import "core:unicode/utf8"
import base "src:base"
import plat "src:platform"
import "src:ui"

// Self-test for the pure parsing (block classifiers + inline runs); the rendering
// itself needs a live eye. Returns the failure count. Driven by `newtpad mdtest`.
md_selftest :: proc() -> (bad: int) {
	chk :: proc(bad: ^int, ok: bool, msg: string) {
		fmt.printfln("  %-40s %s", msg, "OK" if ok else "FAIL")
		if !ok {bad^ += 1}
	}
	// --- fenced code picks a lexer from its tag ---
	//
	// The mapping goes through file_type_for_ext, so this also asserts the
	// fence and the file extension share one table rather than drifting.
	{
		chk(&bad, md_fence_lexer("```json") != nil, "```json -> a lexer")
		chk(&bad, md_fence_lexer("```cs") != nil, "```cs -> a lexer")
		chk(&bad, md_fence_lexer("~~~yaml") != nil, "~~~yaml -> a lexer")
		// Aliases that are not their own extension.
		chk(&bad, md_fence_lexer("```yml") != nil, "```yml -> a lexer (alias of yaml)")
		chk(&bad, md_fence_lexer("```csharp") != nil, "```csharp -> a lexer (alias of cs)")
		chk(&bad, md_fence_lexer("```bash") != nil, "```bash -> a lexer (alias of sh)")
		// Info strings carry more than the tag in real documents.
		chk(&bad, md_fence_lexer("```js title=\"x\"") != nil, "an info string past the tag is ignored")
		// And the negative cases, or "returns non-nil" proves nothing.
		chk(&bad, md_fence_lexer("```") == nil, "a bare fence has no lexer")
		chk(&bad, md_fence_lexer("```notalanguage") == nil, "an unknown tag has no lexer")
	}

	// --- nested blockquotes, front matter ---
	{
		q1, c1, d1 := md_quote_depth("> one")
		q2, c2, d2 := md_quote_depth(">> two")
		q3, c3, d3 := md_quote_depth("> > spaced")
		q4, _, d4 := md_quote_depth("plain")
		chk(&bad, q1 && d1 == 1 && c1 == "one", "> one -> depth 1")
		// The one that was broken: the second marker used to land in the TEXT.
		chk(&bad, q2 && d2 == 2 && c2 == "two", ">> two -> depth 2, marker not in the text")
		chk(&bad, q3 && d3 == 2 && c3 == "spaced", "> > spaced -> depth 2")
		chk(&bad, !q4 && d4 == 0, "plain -> not a quote")
	}

	// --- GFM strikethrough, escapes, task lists ---
	//
	// Each of these is a construct md_inline silently mis-parsed rather than
	// ignored, which is the worse failure: an unescaped asterisk did not render
	// as an asterisk, it toggled italics and restyled the rest of the line.
	{
		runs := md_inline("a ~~gone~~ b")
		hit := false
		for r in runs {
			if r.strike && r.text == "gone" {hit = true}
		}
		chk(&bad, hit, "~~gone~~ -> a struck run")
		// And the text either side is NOT struck, or the toggle never closed.
		clean := true
		for r in runs {
			if r.strike && r.text != "gone" {clean = false}
		}
		chk(&bad, clean, "...and nothing else on the line is struck")
	}
	{
		// The escape has to survive as a literal AND not toggle the style.
		runs := md_inline("literal \\* star")
		joined := ""
		ital := false
		for r in runs {
			joined = strings.concatenate({joined, r.text}, context.temp_allocator)
			if r.ital {ital = true}
		}
		chk(&bad, joined == "literal * star", "\\* -> a literal asterisk")
		chk(&bad, !ital, "...and it does not open italics")
	}
	{
		// A backslash before a letter is not an escape -- it is a path.
		runs := md_inline("C:\\temp\\file.txt")
		joined := ""
		for r in runs {joined = strings.concatenate({joined, r.text}, context.temp_allocator)}
		chk(&bad, joined == "C:\\temp\\file.txt", "a path keeps its backslashes")
	}

	// --- `_` cannot open/close emphasis intraword; `*` still can (found
	// 2026-07-30 in the project notes itself: the source's
	// "(stb_sprintf aside)" drew as "(stbsprintf aside)" with everything after
	// it italicized, because md_inline treated every `_` as a toggle). These
	// assert on the RENDERED RUNS (Md_Run, what markdown_draw actually draws),
	// not just that classification changed, so a fix that reclassifies but
	// still eats the byte would still fail here.
	{
		// The reported defect itself, first: the underscore must survive
		// AND nothing past it may end up italicized.
		runs := md_inline("(stb_sprintf aside)")
		joined := ""
		any_ital := false
		for r in runs {
			joined = strings.concatenate({joined, r.text}, context.temp_allocator)
			if r.ital {any_ital = true}
		}
		chk(&bad, joined == "(stb_sprintf aside)", "stb_sprintf keeps its underscore")
		chk(&bad, !any_ital, "...and nothing after it is italicized")
	}
	{
		// Multiple intraword underscores on one identifier: every one of them
		// is a toggle candidate under the old code, so this is the case that
		// showed the damage scales with underscore count.
		runs := md_inline("snake_case_with_many_underscores")
		joined := ""
		any_style := false
		for r in runs {
			joined = strings.concatenate({joined, r.text}, context.temp_allocator)
			if r.ital || r.bold {any_style = true}
		}
		chk(&bad, joined == "snake_case_with_many_underscores", "snake_case_with_many_underscores survives whole")
		chk(&bad, !any_style, "...and none of it is styled")
	}
	{
		// A standalone `_word_` is still real emphasis -- the fix must not
		// disable `_` entirely, only intraword use of it.
		runs := md_inline("_italic_")
		chk(&bad, len(runs) == 1 && runs[0].text == "italic" && runs[0].ital, "_italic_ -> one italic run, no underscores")
	}
	{
		// One-sided intraword: `_leading` is left-flanking-only (can open,
		// can't close) and `trailing_` is right-flanking-only (can close,
		// can't open). Neither has a partner in its own string, which is
		// exactly the case the single-pass toggle used to get wrong: `_leading`
		// opened italics with nothing to close it. MD-10 (2026-12-09) gave every
		// opener a closer lookahead, so an unmatched delimiter is literal, as
		// CommonMark and Obsidian leave it.
		{
			runs := md_inline("_leading")
			chk(&bad, len(runs) == 1 && runs[0].text == "_leading" && !runs[0].ital,
				"_leading (unmatched opener) stays literal (MD-10)")
		}
		// MD-10's other delimiters. Each was a toggle that styled the rest of the line.
		flat :: proc(runs: []Md_Run) -> (s: string, code, ital, strike, bold: int) {
			for r in runs {
				s = strings.concatenate({s, r.text}, context.temp_allocator)
				if r.code {code += 1}
				if r.ital {ital += 1}
				if r.strike {strike += 1}
				if r.bold {bold += 1}
			}
			return
		}
		{
			s, code, _, _, _ := flat(md_inline("Unclosed `backtick here"))
			chk(&bad, s == "Unclosed `backtick here" && code == 0, "an unclosed ` is a literal backtick (MD-10)")
		}
		{
			// Obsidian italicizes " 3 = 6 and 4 " here (no flanking for `*`), and
			// the preview matches Obsidian, not CommonMark. One `*` alone stays.
			s, _, ital, _, _ := flat(md_inline("2 * 3 = 6 and 4 * 5 = 20"))
			chk(&bad, s == "2  3 = 6 and 4  5 = 20" && ital == 1, "2 * 3 ... 4 * 5 italicizes the middle, as Obsidian does")
			s2, _, ital2, _, _ := flat(md_inline("a lone * star"))
			chk(&bad, s2 == "a lone * star" && ital2 == 0, "an unclosed * is literal (MD-10)")
		}
		{
			runs := md_inline("x ``a`b`` y")
			hit := false
			for r in runs {if r.code && r.text == "a`b" {hit = true}}
			chk(&bad, hit, "``a`b`` is ONE code span holding a`b (MD-10)")
		}
		{
			s, _, _, strike, _ := flat(md_inline("a ~~ never closed"))
			chk(&bad, s == "a ~~ never closed" && strike == 0, "an unclosed ~~ is literal (MD-10)")
		}
		{
			_, _, ital, _, bold := flat(md_inline("**b** and *i* and a*b*c"))
			chk(&bad, bold == 1 && ital == 2, "**b**, *i* and intraword a*b*c still style (MD-10 kept them)")
		}
		{
			// `trailing_` alone: right-flanking only, and we are not already
			// in italics, so it cannot close what was never opened -- stays
			// literal. This is the case that must NOT regress to eating the
			// underscore the way stb_sprintf did.
			runs := md_inline("trailing_")
			joined := ""
			any_ital := false
			for r in runs {
				joined = strings.concatenate({joined, r.text}, context.temp_allocator)
				if r.ital {any_ital = true}
			}
			chk(&bad, joined == "trailing_", "trailing_ (unmatched closer) keeps its underscore literal")
			chk(&bad, !any_ital, "...and does not open italics")
		}
	}
	{
		// Regression guard: `*` intraword is UNCHANGED by the `_` fix.
		// **bold** and *italic* still toggle mid-word, since `*` has no
		// intraword restriction in CommonMark (only `_` does).
		runs := md_inline("wo*rd* mid**bo**ld")
		joined := ""
		saw_ital, saw_bold := false, false
		for r in runs {
			joined = strings.concatenate({joined, r.text}, context.temp_allocator)
			if r.ital {saw_ital = true}
			if r.bold {saw_bold = true}
		}
		chk(&bad, joined == "word midbold", "*/** still toggle intraword (asterisks consumed)")
		chk(&bad, saw_ital, "...*rd* still italicized")
		chk(&bad, saw_bold, "...**bo** still bold")
	}
	{
		// An escaped underscore is untouched by any of this -- md_escapable
		// wins before the flanking test is even reached.
		runs := md_inline("snake\\_case")
		joined := ""
		any_ital := false
		for r in runs {
			joined = strings.concatenate({joined, r.text}, context.temp_allocator)
			if r.ital {any_ital = true}
		}
		chk(&bad, joined == "snake_case", "\\_ -> a literal underscore")
		chk(&bad, !any_ital, "...and it does not open italics")
	}

	{
		r1, d1, t1 := md_task("[ ] todo")
		r2, d2, t2 := md_task("[x] done")
		r3, _, t3 := md_task("[y] neither")
		r4, _, t4 := md_task("not a task")
		chk(&bad, t1 && !d1 && r1 == "todo", "[ ] todo -> unticked task")
		chk(&bad, t2 && d2 && r2 == "done", "[x] done -> ticked task")
		chk(&bad, !t3 && r3 == "[y] neither", "[y] is not a task box")
		chk(&bad, !t4 && r4 == "not a task", "plain text is not a task")
	}
	// --- front matter: md_fm_parse, what the properties panel shows (P7) ---
	//
	// One row per key, in order; lists from both YAML spellings; quotes removed;
	// tags without their `#`; comments and nested lines not rows.
	{
		props := md_fm_parse([]string{
			"title: My note # a comment",
			"aliases: [First alias, 'Sec''ond']",
			"authors:",
			"  - Ada Lovelace",
			"  - \"Alan Turing\"",
			"# a comment line",
			"tags: '#project, idea'",
			"empty:",
			"nested:",
			"  inner: not a row",
			"quoted: \"a: quoted value\"",
		})
		keys := make([dynamic]string, 0, 8, context.temp_allocator)
		for p in props {append(&keys, p.key)}
		chk(&bad, len(props) == 7, fmt.tprintf("front matter -> 7 rows, comments and a nested line are not rows (%s)", strings.join(keys[:], " | ", context.temp_allocator)))
		if len(props) == 7 {
			chk(&bad, !props[0].list && len(props[0].vals) == 1 && props[0].vals[0] == "My note", fmt.tprintf("a plain scalar, trailing comment dropped (%s)", strings.join(props[0].vals[:], " | ", context.temp_allocator)))
			chk(&bad, props[1].list && len(props[1].vals) == 2 && props[1].vals[0] == "First alias" && props[1].vals[1] == "Sec'ond", fmt.tprintf("an inline list, quotes removed (%s)", strings.join(props[1].vals[:], " | ", context.temp_allocator)))
			chk(&bad, props[2].list && len(props[2].vals) == 2 && props[2].vals[1] == "Alan Turing", fmt.tprintf("a block list under its key (%s)", strings.join(props[2].vals[:], " | ", context.temp_allocator)))
			chk(&bad, props[3].tags && props[3].list && len(props[3].vals) == 2 && props[3].vals[0] == "project" && props[3].vals[1] == "idea", fmt.tprintf("a tags string is tags, without the # (%s)", strings.join(props[3].vals[:], " | ", context.temp_allocator)))
			chk(&bad, props[4].key == "empty" && len(props[4].vals) == 0, "an empty value is a row with no value")
			chk(&bad, props[5].key == "nested" && len(props[5].vals) == 0, "a mapping's own key is a row; its nested line is not")
			chk(&bad, props[6].vals[0] == "a: quoted value", fmt.tprintf("a quoted value keeps its colon (%s)", strings.join(props[6].vals[:], " | ", context.temp_allocator)))
		}
		chk(&bad, len(md_fm_parse([]string{"# only a comment"})) == 0, "front matter of only comments -> no rows (drawn as nothing)")
		// md_front_matter_end decides where the panel's block ends, so it is
		// checked against real documents too.
		//
		// Its own procedure so md_selftest's frame does not also carry a
		// Document; `content` is DEFAULT-allocated on purpose, since
		// doc_from_content sets owned_orig and doc_close frees it.
		md_fm_probe :: proc(src: string) -> (end, inner: int) {
			content := make([]u8, len(src))
			copy(content, src)
			doc: Document
			doc_from_content_into(&doc, content, "fm.md", .UTF8)
			defer doc_close(&doc)
			return md_front_matter_end(&doc)
		}
		{
			e1, i1 := md_fm_probe("---\ntitle: x\ntags: y\n---\nbody\n")
			chk(&bad, e1 == len("---\ntitle: x\ntags: y\n---\n") && i1 == 2, fmt.tprintf("two keys between the fences -> end %d, inner %d", e1, i1))
			e2, i2 := md_fm_probe("---\n...\nbody\n")
			chk(&bad, e2 == len("---\n...\n") && i2 == 0, fmt.tprintf("an empty block closed by ... -> end %d, inner %d", e2, i2))
			e3, i3 := md_fm_probe("---\ntitle: x\nnever closed\n")
			chk(&bad, e3 == 0 && i3 == 0, fmt.tprintf("an unclosed opener is not front matter (end %d, inner %d)", e3, i3))
			e4, i4 := md_fm_probe("# heading\n---\nnot front matter\n")
			chk(&bad, e4 == 0 && i4 == 0, fmt.tprintf("a `---` that is not on line 1 is a rule (end %d, inner %d)", e4, i4))
		}
	}

	// --- a done task item mutes EVERY color, not just the prose (live pass 0.27) ---
	//
	// Two halves, and only the second one is about the defect.
	//
	// (a) MD_DONE_MUTE reproduces each theme's own muted tier -- roughly. This is
	// what makes 0.26 a derived placeholder rather than a number picked by eye,
	// but it is explicitly marked PLACEHOLDER in its own comment (see
	// MD_DONE_MUTE) precisely because it is the owner's to eye-tune on the next live
	// pass. A prior version of this test bound the miss to 0.05 per channel,
	// which is tight enough that the two built-ins' own disagreement (Dark wants
	// ~0.298, Light ~0.220) leaves an intersection of roughly [0.232, 0.264] --
	// 0.003 from the shipped 0.26, not the "[0.19, 0.33]" that comment claimed. A plausible eye-tune (0.30) already fails it.
	//
	// So this asserts DIRECTION AND ORDERING instead of pinning a tier -- the
	// property that has to hold whatever the owner retunes MD_DONE_MUTE to, not just
	// at today's 0.26: muting must move STRICTLY toward the page (rules out
	// k <= 0, "no mute happened") and must not overshoot past Bg_Base (rules out
	// k >= 1, "muted all the way to invisible"). The "lands near Text_Muted"
	// reading is kept too, widened to 0.10 -- comfortably past both themes' own
	// spread AND past a same-ballpark future retune -- so it still catches "the
	// constant regressed to something unreasonable" without being a tripwire on
	// "the constant moved". If a retune DOES trip this, the message says why.
	{
		old_theme := g_theme
		defer g_theme = old_theme
		for th, ti in ([]Theme{theme_dark(), theme_light()}) {
			g_theme = th
			name := "dark" if ti == 0 else "light"
			bg := g_theme[.Bg_Base]
			primary := g_theme[.Md_Text]
			got := md_mute(primary, MD_DONE_MUTE)
			toward := true
			for i in 0 ..< 3 {
				if abs(got[i] - bg[i]) >= abs(primary[i] - bg[i]) {toward = false}
			}
			chk(&bad, toward, fmt.tprintf("%s: mute(Text_Primary, MD_DONE_MUTE) moves strictly toward Bg_Base", name))
			want := g_theme[.Md_Muted]
			worst := f32(0)
			for i in 0 ..< 3 {worst = max(worst, abs(got[i] - want[i]))}
			chk(
				&bad,
				worst <= 0.10,
				fmt.tprintf(
					"%s: mute(Text_Primary, MD_DONE_MUTE) is in the ballpark of Text_Muted (worst %.3f) -- MD_DONE_MUTE is a documented PLACEHOLDER; if retuning it trips this, widen THIS bound, it is not a regression",
					name, worst,
				),
			)
			// Alpha is a compositing decision, not a tone: it must survive.
			chk(&bad, got.a == g_theme[.Md_Text].a, fmt.tprintf("%s: muting leaves alpha alone", name))
		}
		g_theme = theme_dark()
		bg := g_theme[.Bg_Base]
		// One line exercising every role md_run_color can pick: bold
		// (Text_Bright), code (Md_Code), a link (Link) and italics (Md_Italic).
		runs := md_inline("plain **bold** `code` [label](http://u) *ital*")
		styled := 0
		for run in runs {
			lit := md_run_color(run, g_theme[.Md_Muted], 0)
			dim := md_run_color(run, g_theme[.Md_Muted], MD_DONE_MUTE)
			if !(run.bold || run.code || run.link || run.ital) {continue}
			styled += 1
			// It moved at all -- this is the assertion the old code fails: it
			// returned `lit` for every themed run regardless of the mute.
			moved := lit != dim
			// ...and it moved TOWARD the page, not to some unrelated color.
			toward := true
			for i in 0 ..< 3 {
				if abs(dim[i] - bg[i]) > abs(lit[i] - bg[i]) {toward = false}
			}
			chk(&bad, moved && toward, fmt.tprintf("styled run %q mutes toward the page", run.text))
		}
		chk(&bad, styled == 4, fmt.tprintf("...and the fixture really produced 4 themed runs (%d)", styled))
		// The DEFAULT run -- plain prose carrying no role of its own -- is what
		// Finding 1 got wrong and the block above cannot catch,
		// since it only walks STYLED runs. Driven through md_task_prose_style,
		// the exact procedure markdown_draw's task branch calls: the bug was
		// task_col = Text_Muted (an already-muted base), so a plain run muted
		// TWICE and landed well past Text_Muted toward Bg_Base, not on it.
		plain_col, plain_mute := md_task_prose_style(true)
		plain_checked := false
		for run in runs {
			if run.bold || run.code || run.link || run.ital || run.strike {continue}
			got := md_run_color(run, plain_col, plain_mute)
			want := g_theme[.Md_Muted]
			worst := f32(0)
			for i in 0 ..< 3 {worst = max(worst, abs(got[i] - want[i]))}
			chk(&bad, worst <= 0.10, fmt.tprintf("done item's plain run %q mutes to Text_Muted's own tier, not past it (worst %.3f)", run.text, worst))
			plain_checked = true
		}
		chk(&bad, plain_checked, "...and the fixture produced a plain run to check")
	}

	// --- the ticked checkbox's tick is centered on the BOX (live pass 0.27) ---
	//
	// the owner: "the X is at the bottom right of the box, not in the center". The
	// tick is now geometry, so its placement is measurable without a device:
	// take the union bounding box of the quads md_tick_quads emits and compare
	// its center against the box's. Run at three UI scales, because the
	// stroke width is hairline() (scale-dependent) while the box size is not,
	// and an off-by-one-stroke centering error only shows up when they differ.
	{
		old_scale := UI_SCALE
		defer UI_SCALE = old_scale
		for scale in ([]f32{1.0, 1.5, 2.0}) {
			UI_SCALE = scale
			bx, by := f32(100), f32(200)
			bs := f32(11.2) * scale
			tq: [MD_TICK_STEPS * 2]plat.Quad
			n := md_tick_quads(bx, by, bs, {1, 1, 1, 1}, tq[:])
			chk(&bad, n >= 4, fmt.tprintf("scale %.1f: the tick draws at all (%d quads)", scale, n))
			if n == 0 {continue}
			lo, hi := tq[0].pos, tq[0].pos + tq[0].size
			for q in tq[1:n] {
				lo = {min(lo.x, q.pos.x), min(lo.y, q.pos.y)}
				hi = {max(hi.x, q.pos.x + q.size.x), max(hi.y, q.pos.y + q.size.y)}
			}
			cx, cy := (lo.x + hi.x) * 0.5, (lo.y + hi.y) * 0.5
			bcx, bcy := bx + bs * 0.5, by + bs * 0.5
			// The tolerance is 0.05px, not the "within one pixel" the task
			// asked for, and deliberately: md_tick_quads centers EXACTLY by
			// construction (each diagonal's f runs 0 ..= arm-st and a step is
			// st wide, so the union spans exactly arm), leaving only float
			// error. A 1px tolerance was measured to ADMIT the defect -- the
			// shipped `bx + bs*0.28` origin offset is 0.34px off center at
			// scale 1, so it passed a 1px bound and the assertion proved
			// nothing. A bound that cannot reject the bug is not a test.
			chk(&bad, abs(cx - bcx) <= 0.05 && abs(cy - bcy) <= 0.05, fmt.tprintf("scale %.1f: tick center (%.2f,%.2f) is the box center (%.2f,%.2f)", scale, cx, cy, bcx, bcy))
			// ...and it stays inside the box, or "centered" could be satisfied by
			// a tick that overhangs symmetrically.
			chk(&bad, lo.x >= bx && lo.y >= by && hi.x <= bx + bs && hi.y <= by + bs, fmt.tprintf("scale %.1f: tick stays inside the box", scale))
		}
		// --- the degenerate case: a box smaller than 4*st ---
		//
		// Every case above uses `bs = 11.2*scale`, which never gets close to
		// `st*2` (the OTHER side of `arm`'s max), so the clamp this exercises was
		// never reached by the fixture above -- `chk`'s own "stays inside the
		// box" assertion could not have caught the bug it was meant to catch.
		// Unclamped, `arm := max(st*2, bs*0.5)` picks `st*2` here and OVERSHOOTS
		// `bs`, pushing the tick's origin (`bx + (bs-arm)*0.5`) past `bx` itself.
		{
			UI_SCALE = 1
			bx, by := f32(300), f32(400)
			bs := f32(1.5) // < 4*st (st=1 at UI_SCALE 1)
			tq: [MD_TICK_STEPS * 2]plat.Quad
			n := md_tick_quads(bx, by, bs, {1, 1, 1, 1}, tq[:])
			chk(&bad, n >= 4, fmt.tprintf("degenerate box (bs=%.1f < 4*st): the tick draws at all (%d quads)", bs, n))
			if n > 0 {
				lo, hi := tq[0].pos, tq[0].pos + tq[0].size
				for q in tq[1:n] {
					lo = {min(lo.x, q.pos.x), min(lo.y, q.pos.y)}
					hi = {max(hi.x, q.pos.x + q.size.x), max(hi.y, q.pos.y + q.size.y)}
				}
				chk(
					&bad, lo.x >= bx && lo.y >= by && hi.x <= bx + bs && hi.y <= by + bs,
					fmt.tprintf("degenerate box (bs=%.1f): tick stays inside it (got [%.2f,%.2f]-[%.2f,%.2f], box [%.2f,%.2f]-[%.2f,%.2f])", bs, lo.x, lo.y, hi.x, hi.y, bx, by, bx + bs, by + bs),
				)
			}
		}
	}
	chk(&bad, md_heading_level("# H") == 1, "# H -> h1")
	chk(&bad, md_heading_level("### H") == 3, "### H -> h3")
	chk(&bad, md_heading_level("####### H") == 0, "7 hashes -> not a heading")
	chk(&bad, md_heading_level("#nospace") == 0, "no space -> not a heading")
	chk(&bad, md_heading_level("plain") == 0, "plain -> not a heading")
	chk(&bad, md_is_rule("---"), "--- is a rule")
	chk(&bad, md_is_rule("***"), "*** is a rule")
	chk(&bad, !md_is_rule("- item"), "- item is not a rule")
	// md_setext_level, and the rows that matter are the ones where it must DIVERGE
	// from md_is_rule -- `***` and `- - -` are thematic breaks that can never
	// underline anything, and `-` and `--` are underlines md_is_rule's three-character
	// minimum rejects.
	chk(&bad, md_setext_level("===") == 1, "=== underlines an h1")
	chk(&bad, md_setext_level("=") == 1, "a single = does too")
	chk(&bad, md_setext_level("---") == 2, "--- underlines an h2")
	chk(&bad, md_setext_level("-") == 2, "a single - does too")
	chk(&bad, md_setext_level("--") == 2, "and so does --")
	chk(&bad, md_setext_level("   ---  ") == 2, "3 spaces of indent and trailing space are allowed")
	chk(&bad, md_setext_level("    ---") == 0, "4 spaces are not")
	chk(&bad, md_setext_level("***") == 0, "*** underlines nothing")
	chk(&bad, md_setext_level("___") == 0, "___ underlines nothing")
	chk(&bad, md_setext_level("- - -") == 0, "a spaced-out rule underlines nothing")
	chk(&bad, md_setext_level("=-=") == 0, "mixed characters underline nothing")
	chk(&bad, md_setext_level("") == 0, "an empty line underlines nothing")
	chk(&bad, md_setext_level("   ") == 0, "a blank line underlines nothing")
	chk(&bad, md_setext_level("- item") == 0, "a list item underlines nothing")
	{
		q, c := md_quote("> hi there")
		chk(&bad, q && c == "hi there", "> hi -> quote 'hi there'")
	}
	{
		b, c, d := md_list("- item")
		chk(&bad, b == "•" && c == "item" && d == 0, "- item -> bullet depth 0")
	}
	{
		b, c, d := md_list("    - nested")
		chk(&bad, b == "•" && c == "nested" && d == 2, "4-space - nested -> depth 2")
	}
	{
		b, c, _ := md_list("3. third")
		chk(&bad, b == "3." && c == "third", "3. third -> ordered")
	}
	{
		runs := md_inline("a **b** c")
		ok := len(runs) == 3 && runs[0].text == "a " && runs[1].text == "b" && runs[1].bold && runs[2].text == " c"
		chk(&bad, ok, "a **b** c -> [a ][B:b][ c]")
	}
	{
		runs := md_inline("x `code` y")
		ok := len(runs) == 3 && runs[1].text == "code" && runs[1].code
		chk(&bad, ok, "x `code` y -> code run")
	}
	{
		runs := md_inline("see [label](http://u)")
		ok := len(runs) >= 2 && runs[len(runs) - 1].link && runs[len(runs) - 1].text == "label" && runs[len(runs) - 1].url == "http://u"
		chk(&bad, ok, "[label](url) -> link run")
	}
	return
}

Md_Mode :: enum u8 {
	Off,
	Preview, // full-window rendered view (read-only)
	Split, // editor left, live preview right
}

// Column widths depend on the whole table block, so measuring them from the
// visible rows only would make them a function of scroll position — columns that
// shift as you scroll. The measure is therefore hoisted out of the draw and
// cached per block, keyed on the buffer revision. Within a block the widths are
// constant by construction, which is what makes shift-free scrolling a property
// of the design rather than something to test for.
//
// A block is bounded by content (it ends at the first non-table line), so the
// normal measure is O(block), not O(file). Past MD_TABLE_BUDGET the block skips
// measurement entirely and draws on fixed columns instead — O(1), not O(block):
// deterministic per row, so still shift-free, just not content-sized.
// Content-sizing an arbitrarily large block would need a background worker; see
// the batch-1 spec for why that is deferred.
MD_TABLE_BUDGET :: 1 * 1024 * 1024
MD_TABLE_MAX_COLS :: 32
// One tab per possible column boundary: Md_Span.after slices it (md_layout_build).
MD_TABS :: "\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t"
#assert(len(MD_TABS) == MD_TABLE_MAX_COLS)
md_tabs := MD_TABS // a variable, so a copy separator can slice it
MD_TABLE_FIXED_CELLS :: 16 // fixed column width past the budget
MD_TABLE_PAD :: 2 // cells of gap between columns
// Cells of breathing room INSIDE the card, at each end of a row.
//
// MD_TABLE_PAD is the gap BETWEEN columns, with the rule down its middle -- so it
// already keeps text off the rules. It does nothing at the two ends, because
// column 0 started at x=0 and the last column's right edge WAS the card's border:
// the first and last cells in every row sat flush against it. The owner, live use
// 2026-08-05: "we need a little in each direction just to make it a little
// readable and separate from the edges".
//
// One cell, not the design's 10px: the measure is denominated in cells here and a pixel
// constant would stop being one cell at another zoom or font size.
MD_TABLE_INSET :: 1

// Extra leading on a table row, so a cell's text is not flush against the card's
// top and bottom borders. The owner asked for "a little in each direction"; this is
// the vertical half, and MD_TABLE_INSET is the horizontal one.
MD_TABLE_LEAD_96 :: f32(4)

// A table row's line height, leading included. ONE PRODUCER: the layout shapes
// rows to this and mdtest's probes compare against it. They used to both spell
// `line_height(m.table)` independently, so adding the leading made the layout and
// every probe disagree by exactly the leading -- two expressions for one number,
// which is the shape of every seam bug in this codebase.
md_table_lead :: proc(m: ^Md_Metrics) -> f32 {
	// Obsidian's row (reference: table-align): a 1.3 em line, 4 px of cell padding
	// top and bottom, and the 1 px border between rows -- 29.8 px at 16 px.
	return md_table_line(m) + sx(2 * MD_TABLE_LEAD_96 + 1)
}

// The pitch of a wrapped cell's lines: Obsidian's --line-height-tight, 1.3 em. A
// row is one of these per line plus md_table_lead's padding and border ONCE.
md_table_line :: proc(m: ^Md_Metrics) -> f32 {return m.s * 1.3}

// Obsidian's cell: 8 px of padding each side of the text, inside a 1 px border
// that collapses with its neighbor's (--table-cell-padding, --table-border-width).
MD_TABLE_CELL_PAD_96 :: f32(8)
md_table_cell_pad :: #force_inline proc() -> f32 {return sx(MD_TABLE_CELL_PAD_96)}
md_table_border :: #force_inline proc() -> f32 {return sx(1)}

// Obsidian's --table-column-min-width (6ch), as the text room it leaves inside a
// cell's padding and border: the structure reference's narrow "Left" column is a
// 53.3 px cell at 16 px around 27.9 px of text. Measured, in em, because the ch
// Chrome resolves comes from the first family in Obsidian's stack, not the face
// the text is drawn in.
MD_TABLE_MIN_COL_EM :: f32(53.3 / 16)
md_table_min_text :: proc(m: ^Md_Metrics) -> f32 {
	return max(1, m.body * MD_TABLE_MIN_COL_EM - 2 * md_table_cell_pad() - md_table_border())
}

// THE face of one run in a table cell: what the row drafts its spans in AND what
// md_table_px measures the columns in, so a column fitted to its natural width
// holds its text exactly. Obsidian sets a table in the body face at the body size,
// the header row at --table-header-weight (600) and inline code as it is in prose.
md_table_face :: proc(t: ^plat.Text, m: ^Md_Metrics, run: Md_Run, header: bool) -> (px: f32, set: plat.Font_Set) {
	st := md_run_styles(run)
	if header {st += {.Bold}}
	px = m.code if run.code else m.body
	return px, md_run_set(t, st)
}

// Fill `c.pxw` -- each column's widest cell, in pixels, in md_table_face's faces --
// once per type scale and face generation. One scan of the block, like
// md_table_measure's: the rows are bounded by the same budget.
md_table_px :: proc(doc: ^Document, gfx: ^plat.Gfx, t: ^plat.Text, m: ^Md_Metrics, c: ^Md_Table_Cache) {
	if c == nil || c.oversize {return}
	gen := plat.text_face_gen(t)
	if c.px_s == m.s && c.px_gen == gen {return}
	c.pxw = {}
	c.px_s, c.px_gen = m.s, gen
	buf: [RENDER_LINE_CAP]u8
	row := 0
	for p := c.start; p <= c.end && p < doc.pt.length; {
		line, lend, _ := md_line_at(doc, p, buf[:])
		if len(line) > 0 && line[len(line) - 1] == '\r' {line = line[:len(line) - 1]}
		if !md_is_table_row(line) {break}
		if !md_row_is_sep(line) {
			cells := md_split_cells(line, context.temp_allocator)
			for cell, i in cells {
				if i >= MD_TABLE_MAX_COLS {break}
				w := f32(0)
				for run in md_inline(cell, is_shadow(doc)) {
					px, set := md_table_face(t, m, run, row == 0)
					it := base.char_iter(run.text)
					for r in base.char_next(&it) {w += plat.text_advance(gfx, t, r, px, set)}
					if len(run.text) > 0 {
						pl, pr := md_inline_pads(md_run_styles(run), px, m)
						w += pl + pr
					}
				}
				c.pxw[i] = max(c.pxw[i], w)
			}
			row += 1
		}
		if lend >= doc.pt.length {break}
		p = lend + 1
	}
}

// The clamps md_table_fit_cells fits a table's natural columns to the measure
// with. The UI design gives the TABLE VIEW's rule -- "measure the first 200 rows,
// clamp each column to 8-40 characters, distribute leftover width proportionally"
// -- and the shape of it applies here even though the design governs a different surface:
// the natural widths are already measured per block (md_table_measure), the upper
// clamp is reused verbatim, and the leftover distribution is the same
// water-filling.
//
// The LOWER clamp is where this deliberately diverges0's 8. A CSV grid's
// columns are all data, so eight characters is a sensible floor; a markdown table
// routinely has a one-character column (`| x |`, a tick, an index) and clamping
// that up to eight would spend a third of a 3-column measure on it and take the
// width from the prose column that needed it. The floor here is only what keeps a
// column from collapsing to nothing under pressure, and it is SOFT: md_table_fit_
// cells lowers it toward 1 rather than dropping a column, because a dropped column
// is lost data and the design's own "malformed rows are marked, not hidden" is the same
// instinct.
MD_TABLE_MIN_CELLS :: 4
MD_TABLE_MAX_CELLS :: 40 // The design's upper clamp, reused

// The byte budget alone does not bound the WORK of finding a block's edges: a
// renamed CSV with 20-byte rows and the 1 MB budget is ~50k short rows in each
// direction, each costing a capped line-start scan plus a capped line-end scan
// (two 4 KB pt_reads and a treap descent apiece) before the byte guard ever
// trips. This caps the row COUNT per direction the same way MD_TABLE_BUDGET
// caps the byte span per direction, so the expensive scan itself is bounded
// even on pathologically short rows.
//
// The per-row cost is a FIXED 4 KB pt_read in each capped helper regardless of
// how short the row actually is (pt_line_start_cap and pt_line_end_cap both
// read in 4 KB chunks against RENDER_LINE_CAP), so the row cap's true worst
// case at the original 4096 was roughly 4096 rows * 2 reads backward + 4096 *
// 1 read forward + up to 4096 * 1 read in the (non-oversize) measure pass over
// the same span - about 50-67 MB copied and ~12k pt_reads on the single frame
// that enters an ordinary pipe-delimited log file, repeating on every revision
// bump, i.e. every keystroke in Split mode. 1024 is still far more rows than
// any screenful or any hand-authored table (a real table is a few dozen rows
// at most), cuts that worst case ~4x, and the fallback past it is the O(1)
// fixed-column path, not a correctness loss.
MD_TABLE_MAX_ROWS :: 1024

// md_table_bounds derives `oversize` from the byte budget and MD_TABLE_MAX_ROWS
// together (see the entry-dependence comment in md_table_bounds). If the budget
// were not comfortably larger than one capped line, the forward scan's very
// first guard check (against the entry row's own length) could trip before a
// single neighbor row is examined, collapsing the cache window to one row
// regardless of the true block size.
#assert(MD_TABLE_BUDGET > RENDER_LINE_CAP)

// Runtime copy of MD_TABLE_BUDGET. Production code never changes it; mdtabletest
// lowers it to drive md_table_bounds into the oversize path on a normal-sized
// fixture instead of needing a real >1 MB buffer to build and scan.
md_table_budget := MD_TABLE_BUDGET

// Runtime copy of MD_TABLE_MAX_ROWS, mirroring md_table_budget: production code
// never changes it; mdtabletest lowers it to drive the row-count guard on a
// normal-sized fixture instead of needing thousands of rows built and scanned.
md_table_max_rows := MD_TABLE_MAX_ROWS

// A paragraph's join budget, in bytes, and its line-count analog. Mirrors
// MD_TABLE_BUDGET/MD_TABLE_MAX_ROWS and exists for the same reason: joining
// stops at the first blank or non-Para line, so a file with no blank line in it
// would otherwise be walked to EOF on the UI thread by the first block.
//
// 256 KB rather than the table's 1 MB because a paragraph is prose: at ~100
// columns a 256 KB run is ~2,600 source lines, which no document has, while a
// CSV that is one enormous table is an ordinary file.
MD_PARA_BUDGET :: 256 * 1024
MD_PARA_MAX_LINES :: 4096

// Required by the forward scan's guard, exactly as MD_TABLE_BUDGET's own assert
// requires: without it the first check could trip on the entry line's length
// alone, before a single neighbor line is examined, collapsing every paragraph
// to one line and making the whole join invisible.
#assert(MD_PARA_BUDGET > RENDER_LINE_CAP)

// Runtime copies, mirroring md_table_budget/md_table_max_rows: production code
// never changes them; mdjointest lowers them to drive the truncation path on a
// small fixture instead of building a 256 KB one.
md_para_budget := MD_PARA_BUDGET
md_para_max_lines := MD_PARA_MAX_LINES

// Four slots, not one: rows draw top-to-bottom, so with two table blocks on
// screen a single slot ends every frame holding the lower block and misses on
// the upper one the next frame — two full block measures per frame, in steady
// state, forever. Fixed-size array, so still no allocation.
MD_TABLE_SLOTS :: 4

Md_Align :: enum u8 {
	Left,
	Center,
	Right,
}

Md_Table_Cache :: struct {
	valid:    bool,
	start:    int, // byte offset of the block's first row
	end:      int, // offset of the last row's newline (pt_line_end_cap semantics)
	revision: u64,
	// The bounds this entry was MEASURED under, and part of its key -- see
	// md_table_ensure. Md_Para_Cache carries the same two fields for the same
	// reason; this struct did not, and the difference was a live defect.
	budget:   int,
	max_rows: int,
	oversize: bool, // block exceeded MD_TABLE_BUDGET: fixed columns
	ncols:    int,
	widths:   [MD_TABLE_MAX_COLS]int, // cells, excluding padding
	align:    [MD_TABLE_MAX_COLS]Md_Align,
	// Natural column widths in PIXELS, in the faces the cells are drawn in
	// (md_table_face), filled lazily by md_table_px for one type scale and face
	// generation. What md_table_cols fits; `widths` above is the mono count the
	// oversize fallback and the cell-arithmetic tests still read.
	pxw:      [MD_TABLE_MAX_COLS]f32,
	px_s:     f32,
	px_gen:   u64,
}

// A line that COULD be a table row: two or more unescaped pipes. Whether it IS one
// is md_table_has_delim's question -- GFM needs a delimiter row under the header
// (MD-07), and that is what keeps prose like `a || b`, or a code span holding
// `ls | wc`, out of tables. Pipes inside a code span deliberately still count: GFM
// splits table cells on them too (a cell keeps one only as `\|`).
md_is_table_row :: proc(line: string) -> bool {
	if strings.count(line, "|") < 2 {return false}
	n, i := 0, 0
	for i < len(line) {
		if line[i] == '\\' {i += 2;continue}
		if line[i] == '|' {n += 1}
		i += 1
	}
	return n >= 2
}

// Does the table block holding `p` have a GFM delimiter row as its SECOND row,
// with as many cells as its header? A run of piped prose has none and draws as
// text, which is what Obsidian does. An oversize block (the bounds scan gave up)
// is trusted: its head is out of reach and a 256 KB run of piped lines is a table.
md_table_has_delim :: proc(doc: ^Document, p: int) -> bool {
	start, end, oversize, ok := md_table_bounds(doc, p)
	if !ok {return false}
	return md_table_head_ok(doc, start, end, oversize)
}

// The second half of md_table_has_delim, for a pipe run whose bounds are known.
// A quote's `>` markers are not cells (md_cont_strip): `> | a |` over `> | --- |`
// is a table inside a quote, which the preview draws as text but which is still
// a table and not a paragraph's line (md_line_sig_at). Every line that reaches
// the layout's demotion is unquoted (md_classify reads `>` first), so for it the
// strip is the identity.
@(private = "file")
md_table_head_ok :: proc(doc: ^Document, start, end: int, oversize: bool) -> bool {
	if oversize {return true}
	buf: [RENDER_LINE_CAP]u8
	head, hend, _ := md_line_at(doc, start, buf[:])
	hcells := len(md_split_cells(md_cont_strip(head), context.temp_allocator))
	if hend >= end || hend + 1 > doc.pt.length {return false}
	sep, _, _ := md_line_at(doc, hend + 1, buf[:]) // the header is counted; reuse
	sep = md_cont_strip(sep)
	return md_row_is_sep(sep) && len(md_split_cells(sep, context.temp_allocator)) == hcells
}

// One pipe run's answer, kept across ONE md_para_bounds call so a run of piped
// prose costs one md_table_bounds scan, not one per line.
@(private = "file")
Md_Pipe_Memo :: struct {
	valid:  bool,
	lo, hi: int, // the run's bounds (md_table_bounds), inclusive
	table:  bool,
}

// Is the pipe line starting at `p` a row of a real table (its run has a delimiter
// row under its header, md_table_head_ok)? Asked only of a line md_classify calls
// a table row.
@(private = "file")
md_pipe_is_table :: proc(doc: ^Document, p: int, memo: ^Md_Pipe_Memo) -> bool {
	if memo.valid && p >= memo.lo && p <= memo.hi {return memo.table}
	start, end, oversize, ok := md_table_bounds(doc, p)
	if !ok {
		// Not a pipe line to the raw scan (a quote line whose pipes are all
		// escaped there): a table needs a run, so this is text.
		memo^ = {valid = true, lo = p, hi = p}
		return false
	}
	memo^ = {valid = true, lo = start, hi = end, table = md_table_head_ok(doc, start, end, oversize)}
	return memo.table
}

// md_line_sig with GFM's table rule: a line whose text md_classify
// calls a table row (two unescaped pipes) is paragraph text unless its pipe run is
// a table. Before this, `two `a|b|c` three` was a block of its own and split the
// paragraph around it -- found by htmlfuzztest, whose shadow writes code spans
// and URLs with pipes in them. md_line_sig stays pure (one line in); this is
// the one place the neighboring lines are asked, and md_para_bounds is its only
// caller, so every entry into a run asks the same question of the same lines.
@(private = "file")
md_line_sig_at :: proc(doc: ^Document, p: int, line: string, memo: ^Md_Pipe_Memo) -> Md_Line_Sig {
	s := md_line_sig(line)
	if s.pipe && !md_pipe_is_table(doc, p, memo) {
		s.para = true
		s.plain = s.qdepth == 0 && !s.marker
	}
	return s
}

// Split a row into cells, keeping empty ones. At most one leading and one trailing pipe
// go: the old strings.trim(line, "| ") ate empty leading cells outright.
//
// GFM's rule, a cell ends at an UNESCAPED pipe, and `\|` is a pipe inside it -- in a code
// span too, which is why it becomes `|` here, before md_inline sees it (md_inline would
// keep the backslash inside a code span). A pipe in a code span with no backslash ends the
// cell. Every other backslash pair stays as it is, for md_inline.
@(optimization_mode = "favor_size")
md_split_cells :: proc(line: string, allocator := context.temp_allocator) -> []string {
	s := strings.trim_right(line, " \t")
	if strings.has_prefix(s, "|") {s = s[1:]}
	parts := make([dynamic]string, 0, 8, allocator)
	cell := make([dynamic]u8, 0, len(s), allocator)
	i := 0
	for i < len(s) {
		c := s[i]
		if c == '\\' && i + 1 < len(s) {
			if s[i + 1] != '|' {append(&cell, c)}
			append(&cell, s[i + 1])
			i += 2
			continue
		}
		if c == '|' {
			append(&parts, strings.trim_space(string(cell[:])))
			cell = make([dynamic]u8, 0, len(s) - i, allocator)
		} else {
			append(&cell, c)
		}
		i += 1
	}
	// A trailing unescaped pipe closes the row and opens no cell: the cell is empty
	// after a pipe only, since `s` has no trailing white space.
	if len(cell) > 0 || len(parts) == 0 {
		append(&parts, strings.trim_space(string(cell[:])))
	}
	return parts[:]
}

// Alignment markers on a separator cell: :--- / :--: / ---: / ---
@(private = "file")
md_cell_align :: proc(cell: string) -> Md_Align {
	c := strings.trim_space(cell)
	left := strings.has_prefix(c, ":")
	right := strings.has_suffix(c, ":")
	switch {
	case left && right:
		return .Center
	case right:
		return .Right
	}
	return .Left
}

// Read one line at `p` into `buf`, trailing CR removed. Returns the line, the
// offset of its end (at the newline, or the buffer end), and whether that end
// is a synthetic RENDER_LINE_CAP break rather than a real newline or EOF — a
// single row longer than the cap, which the caller must treat as a truncation
// of its own scan, not a real line boundary.
md_line_at :: proc(doc: ^Document, p: int, buf: []u8) -> (line: string, end: int, capped: bool) {
	end = base.pt_line_end_cap(&doc.pt, p, RENDER_LINE_CAP)
	capped = end < doc.pt.length && end - p >= RENDER_LINE_CAP
	n := base.pt_read(&doc.pt, p, buf[:min(end - p, len(buf))])
	if n > 0 && buf[n - 1] == '\r' {n -= 1}
	return string(buf[:n]), end, capped
}

// The contiguous run of table rows containing `p`. Scans backward to the block's
// true start and forward to its end, both bounded by md_table_budget so a file
// that is one enormous table cannot stall a frame.
//
// `p` need NOT be a line start. markdown_draw walks a line longer than
// RENDER_LINE_CAP in capped segments (`p = end + 1` where `end` came from
// `pt_line_end_cap`), so the second and later segments of such a line hand this
// function a mid-line offset as the entry point — `doc.top` can be one too, if
// the viewport happens to be scrolled there. A mid-line `p` cannot establish the
// block's real start (`start = p` below would be a lie), so it is deliberately
// forced oversize by the pt_line_start_cap seed just below rather than measuring
// a partial line and disagreeing with the segment drawn above it.
@(private = "file")
md_table_bounds :: proc(doc: ^Document, p: int) -> (start, end: int, oversize, ok: bool) {
	buf: [RENDER_LINE_CAP]u8
	line, lend, entry_capped := md_line_at(doc, p, buf[:])
	if !md_is_table_row(line) {return 0, 0, false, false}
	start, end = p, lend

	// Is `p` itself a real line start? Feeds trunc_back's seed value below (see
	// the doc comment above the invariant this checks).
	entry_line_start, entry_line_start_exact := base.pt_line_start_cap(&doc.pt, p, RENDER_LINE_CAP)
	entry_is_line_start := entry_line_start_exact && entry_line_start == p

	// Both bounds are measured from the ENTRY POINT `p`, never from the moving
	// `start`. Two traps here, both of which shipped once:
	//   - `start - q` is invariantly 0 (the loop assigns both from `ps`), so a guard
	//     written that way is dead code and the backward walk runs to byte 0 — on a
	//     renamed CSV that is the whole file, on the UI thread.
	//   - `r - start` in the forward loop is already past the budget the moment the
	//     backward walk moved `start`, so it trips on the first iteration and leaves
	//     `end` at the entry row. The cache window is then one row wide, every
	//     subsequent row misses, and the fallback becomes the most expensive path.
	// A window measured from `p` gives at least a budget's worth of cached rows
	// ahead of the viewport in both directions.
	//
	// A third trap, found after those two: `oversize` must NOT be "did a guard
	// fire while scanning", because which guard fires depends on `x = p - S`, the
	// entry offset within the block. For a block of size K < B <= 2K (K the
	// budget), entering near the top trips only the backward guard, entering near
	// the bottom trips only the forward one, and entering mid-block can trip
	// NEITHER — same block, three different answers depending on where the
	// viewport happened to land, which is exactly the scroll-dependent shift this
	// cache exists to prevent. So each direction only records that it was
	// truncated (`trunc_back` / `trunc_fwd`); `oversize` is derived once, after
	// both scans finish, from the window they produced — entry-independent by
	// construction (see the callers' case analysis over B in the batch-1 report).
	// trunc_back starts seeded from the mid-line-entry check above: a `p` that
	// isn't a real line start means `start = p` (set above) is not trustworthy,
	// so the block is forced oversize even if both scans below would otherwise
	// complete within budget.
	trunc_back, trunc_fwd := !entry_is_line_start, entry_capped
	q := p
	back_rows := 0
	for q > 0 {
		if p - q > md_table_budget {trunc_back = true;break}
		// pt_line_start is UNCAPPED: on a file with one enormous line containing
		// pipes it scans to byte 0 by itself. A non-exact result means the cap was
		// reached, which is a block boundary for our purposes.
		ps, exact := base.pt_line_start_cap(&doc.pt, q - 1, RENDER_LINE_CAP)
		if !exact {trunc_back = true;break}
		// md_line_at's own cap: `ps` is a real line start (exact, above), but the
		// line it starts may still run past RENDER_LINE_CAP before its own
		// newline — a single row longer than the cap, the same failure this
		// fixes on the forward side below.
		pl, _, pl_capped := md_line_at(doc, ps, buf[:])
		if !md_is_table_row(pl) {break}
		if pl_capped {trunc_back = true}
		back_rows += 1
		start = ps
		q = ps
		if back_rows > md_table_max_rows {trunc_back = true;break}
	}

	// Forward. Requires MD_TABLE_BUDGET > RENDER_LINE_CAP (asserted at the
	// constant) — otherwise this first check could trip on the entry row's own
	// length alone, before a single neighbor row is scanned, reproducing the
	// one-row cache window the comment above already names.
	r := lend
	fwd_rows := 0
	for r < doc.pt.length {
		if r - p > md_table_budget {trunc_fwd = true;break}
		ns := r + 1
		if ns > doc.pt.length {break}
		nl, ne, ne_capped := md_line_at(doc, ns, buf[:])
		if !md_is_table_row(nl) {break}
		if ne_capped {trunc_fwd = true}
		fwd_rows += 1
		end = ne
		r = ne
		if fwd_rows > md_table_max_rows {trunc_fwd = true;break}
	}

	// A row-count analog of the same entry-dependence trap: if neither
	// direction's row cap trips, both scans ran to the block's true edges, so
	// `back_rows + fwd_rows + 1` IS the block's real total row count — entry-
	// independent — and must be checked against the cap too. Without this, a
	// block with, say, 200 short rows and a row cap of 120 would report oversize
	// when entered near either edge (one direction's own count exceeds 120) but
	// NOT when entered near the middle (each direction sees ~100, under the cap,
	// even though the block has 200 rows total) — the identical flip Important 1
	// fixes, one level down.
	total_rows := back_rows + fwd_rows + 1
	oversize = trunc_back || trunc_fwd || (end - start) > md_table_budget || total_rows > md_table_max_rows
	return start, end, oversize, true
}

// Is this line a paragraph line?
//
// NOT the predicate the run scans use -- that is md_is_run_line, which is this
// minus the setext underlines. This one answers only "would md_classify call this
// `.Para`", which is what the OWNER ENTRY needs (a marker line is not one) and
// what md_is_run_line is built on.
//
// Asks md_classify rather than testing anything itself, so there is exactly one
// definition of what a paragraph line is. Everything that already terminates a
// paragraph (blank, fence, rule, heading, quote, list, table row) keeps
// terminating it for free, because md_classify tests all of them ahead of the
// .Para fallthrough.
//
// No `in_fence` parameter, unlike md_classify itself: see md_para_bounds' doc
// comment, which states the fence contract for BOTH of its production callers
// -- one of which cannot be inside a fence and one of which can.
@(private = "file")
md_is_para_line :: proc(line: string) -> bool {
	trimmed := strings.trim_left(line, " \t")
	return md_classify(line, trimmed, {}).kind == .Para
}

// The setext heading level this line UNDERLINES: 1 for a run of `=`, 2 for a run
// of `-`, 0 for everything else.
//
// PURE -- one line in, one number out -- and deliberately NOT part of
// md_classify, for the reason lazy continuation is not either. CommonMark makes
// `Title` over `===` an h1 and `Title` over `---` an h2, but a `---` line on its
// own is a thematic break, so the reading depends on the line ABOVE. md_classify
// never looks back and does not start now; the predecessor dependency lives in
// md_para_bounds, the layer that was already looking backward.
//
// Not md_is_rule with a fourth character, and the differences are all real:
//   * md_is_rule accepts `*` and `_`, which are never setext underlines;
//   * md_is_rule accepts internal spaces (`- - -` is a thematic break), which an
//     underline may not contain;
//   * md_is_rule requires three characters, while a single `-` is a valid h2
//     underline.
// The two overlap only on a bare run of three or more `-`, and there the
// promotion in md_para_bounds is what decides which reading applies.
//
// Up to three leading spaces, per CommonMark; a fourth would make the line
// indented code. Trailing spaces and tabs are insignificant.
@(private = "file")
md_setext_level :: proc(line: string) -> int {
	t := strings.trim_right(line, " \t")
	n := 0
	for n < len(t) && t[n] == ' ' {n += 1}
	if n > 3 {return 0}
	t = t[n:]
	if len(t) == 0 {return 0}
	c := t[0]
	if c != '=' && c != '-' {return 0}
	for i in 0 ..< len(t) {
		if t[i] != c {return 0}
	}
	return 1 if c == '=' else 2
}

// Is this a line an ordinary paragraph run may absorb as PROSE?
//
// md_is_para_line minus the setext underlines, and that subtraction is what makes
// an underline a run TERMINATOR rather than a line of the run's text.
//
// It matters for `=` and not for `-`, which is worth stating because the two look
// symmetric and are not. md_classify has no rule for `=` at all, so `===` falls
// through to `.Para` and a run would otherwise swallow it -- and then keep going
// into whatever prose followed it, which is the wrong block boundary, not merely
// the wrong text. A `---` is already `.Rule` and already stops both scans. This
// predicate makes the two characters behave the same way, which is what lets ONE
// promotion step in md_para_bounds handle both.
md_is_run_line :: proc(line: string) -> bool {
	return md_setext_level(line) == 0 && md_is_para_line(line)
}

// Is this a line a LAZY CONTINUATION may hang off -- a list item or a
// blockquote?
//
// CommonMark's rule: an unmarked prose line directly below a list item or a
// blockquote continues THAT block, inheriting its marker and its indent, rather
// than opening a paragraph of its own. Nothing else on md_classify's list
// continues that way -- a heading, a rule and a table row are each finished at
// their own line's end -- so this is deliberately two kinds and not "everything
// that is not .Para".
//
// Asks md_classify, for the same single-definition reason md_is_para_line does:
// what counts as a list item is md_list's business and what counts as a quote is
// md_quote_depth's, and neither is re-tested here. md_classify itself stays PURE
// -- one line in, one class out -- which is why the predecessor dependency this
// procedure serves lives in md_para_bounds, the layer that was already looking
// backward, and not in the classifier.
//
// `in_fence` is false here for the same reason it is in md_is_para_line; see
// md_para_bounds' fence contract, which covers this procedure too.
@(private = "file")
md_is_continuable :: proc(line: string) -> bool {
	trimmed := strings.trim_left(line, " \t")
	k := md_classify(line, trimmed, {}).kind
	return k == .List || k == .Quote
}

// The contiguous run of paragraph lines containing `p`, PLUS the list item or
// blockquote it lazily continues and PLUS the setext underline that terminates it,
// if there is either. Scans backward to the run's true start and forward to its
// end, both bounded by md_para_budget, and reports the setext level the underline
// gives the run (0 when there is none).
//
// THE SINGLE PRODUCER of a paragraph's extent. It exists because a joined
// paragraph STARTS ABOVE ITS OWN LINE, which makes it the third construct with
// that property (a collapsed blank run and front matter are the other two) --
// and unlike those it occurs in every document. TWO production sites ask where
// the block containing byte B starts, and they must never disagree:
//
//   * md_join_run, called from md_layout_build's `.Para`, `.List`, `.Quote` and
//     promoted-`.Heading` cases, which joins the run this names into one block;
//   * md_block_start_at, which snaps an arbitrary byte back to that same start
//     before any resolver may hand it to a walk as a block key.
//
// Neither reaches this procedure directly. Both go through md_para_run, which
// memoizes it and, more importantly, applies the `capped` refusal once on their
// behalf -- so the snap and the join agree by construction rather than by two
// readings of the same flag that have to be kept matching.
//
// Fence contract: md_is_run_line takes no `in_fence` parameter, unlike
// md_classify beneath it, and the two sites reach here differently.
// md_join_run is only reached from a switch on `e.cls = md_classify(e.src,
// trimmed, in_fence)`, and while `in_fence` is true md_classify returns
// `.Fence_Close` on a fence line and `.Fence_Body` on every other line -- never
// `.Para`, `.List` or `.Quote` (`.Fence_Open` is returned only when `in_fence` is
// FALSE, on the line that opens one -- it cannot occur while already inside a
// fence). So that caller is structurally unreachable inside a fence, and so is the
// setext promotion, which md_layout_build gates on `.Para`.
//
// md_block_start_at is NOT. It snaps a raw byte and holds no fence state, so it
// does run this over fence-body lines that read as prose. That is safe, not
// merely tolerated: inside a fence every line is its own block, so any line
// start it returns IS a block start, and md_is_run_line is false for both
// delimiters, so neither scan can cross out of the fence it started in (or into
// one from below). The overshoot costs run-up, never correctness.
//
// What DID move inside a fence, MEASURED against the parent commit with a
// md_block_start_at probe rather than reasoned about -- this
// comment's first draft named the wrong character and the wrong mechanism:
//
//	```\nTitle\n---\n```           the `---` (byte 10):  10 -> 4
//	```\nTitle\n===\nafter\n```    the `===` (byte 10):   4 -> 4
//	                              `after`  (byte 14):    4 -> 14
//
// The `---` row is NOT this scan changing its mind: md_is_para_line was already
// false for a `.Rule`, so it stops at the same line as before. That move comes
// from the new UNDERLINE ENTRY walking up out of the `---`. The character
// md_is_run_line actually changes here is `=`, and its effect shows one row
// down, on the line BELOW a fenced `===`. All three answers are real line starts
// inside the fence, so the conclusion above holds for every one of them.
//
// The OWNER lookup below inherits that contract unchanged. Inside a fence a body
// line reading `- x` classifies as `.List`, so this can name it the owner of the
// prose line beneath it and answer that line's start -- still a fence body line
// start, still a real block start inside a fence, still an overshoot bounded by
// the delimiters md_is_run_line refuses. And the JOIN side cannot reach it at
// all: md_layout_build's `.List` / `.Quote` cases are only entered when
// md_classify returned those kinds, which it never does while `in_fence`.
//
// LAZY CONTINUATION, and why it is here rather than in md_classify. A wrapped
// list item's second line carries no bullet and a wrapped blockquote's carries no
// `>`, so md_classify -- one line in, one class out, no lookback, and it stays
// that way -- calls both `.Para`. CommonMark says such a line continues the block
// above it. It is expressed as an EXTENT here instead: the run absorbs the owner's
// own line, so the block a walk builds at the resulting `start` is entered on the
// marker line and md_classify gives it the right kind, level and bullet with no
// inheritance step at all. Consequently nothing needs an `owner` return value:
// md_block_start_at wants only `start`, and md_layout_build reads the kind off the
// line it was entered at.
//
// SETEXT is the second construct whose KIND depends on a neighbor, and it is the
// one case where the extent alone is not enough -- the deciding line is BELOW the
// run, not above it, so entering at `start` cannot see it. Hence the `setext`
// return: the extent and the level come out of this one answer together, and
// md_layout_build promotes off it rather than looking again.
//
// THREE ENTRIES, ONE ANSWER. A run can be entered on its own prose, on the owner
// line above it, or on the setext underline below it, and all three must produce
// the same triple or md_para_run's window memo (which answers for line starts it
// has never been asked about) serves a different block to different scroll
// positions:
//
//   * entered on a PROSE line, both scans run; the lookup after them reads the
//     line above the settled `start` -- a pure function of `start`, not of `p` --
//     and extends `start` over it when it is continuable, and the promotion below
//     reads the line after the settled `end` on the same terms;
//   * entered on the OWNER's line, there is no backward scan (a marker line is a
//     block start in its own right); the run is seeded with the prose line
//     directly below and the forward scan continues from there;
//   * entered on the SETEXT UNDERLINE, there is no forward scan (the underline is
//     the run's last line by construction); `start` is seeded with the prose line
//     directly above and the backward scan continues from there.
//
// All three count the owner and the underline in `total_lines` and all three
// include their bytes in `end - start`, so the final, entry-independent cap checks
// see the same numbers from every entry.
//
// SETEXT, and why it is an EXTENT here rather than a kind in md_classify. `Title`
// over `===` is an h1 and over `---` an h2, and the underline BELONGS TO THE
// HEADING BLOCK -- it is markup that decided the level, not a block of its own. So
// the run must cover it, or a walk skips past the heading straight onto the
// underline and draws a thematic rule underneath it. Expressing it as an extent is
// what makes the underline byte snap back to the heading's own start
// (md_block_start_at), which is what stops the preview rendering a heading or a
// rule depending on where the pane happens to be scrolled.
//
// The promotion is refused when the run has an OWNER: a `---` under a list item or
// a blockquote is a thematic break, which is CommonMark and is also the only
// reading the two directions can agree on. From a prose entry that is simply no
// promotion; from the underline entry it means the underline is in no run at all,
// so that entry returns `ok = false` and the underline becomes its own block --
// which is exactly the block the prose entry's extent left room for.
//
// A CAPPED run is not promoted either, in the sense that matters: `capped` is
// derived after the promotion and md_para_run refuses the whole answer, so
// md_join_end reports no join and md_block_start_at falls back to the line start.
// The paragraph then renders line by line and the underline renders as whatever
// md_classify calls it in isolation -- a `.Rule` for `---`, a one-line `.Para` for
// `===`. The snap and the builder agree because they agree for every capped run,
// through the one refusal in md_para_run, and nothing about setext is special-cased
// into that.
//
// The three traps are md_table_bounds', in the same order, and each shipped once:
//   1. Both bounds measured from the ENTRY POINT `p`, never from the moving
//      `start`. `start - q` is invariantly 0 if written the other way, so the
//      guard is dead code and the backward walk runs to byte 0 on the UI thread.
//   2. The forward guard measured from `p` too, or it is already past budget the
//      moment the backward walk moved `start`, and every paragraph collapses to
//      its entry line.
//   3. `capped` derived ONCE, after both scans, from the window they produced --
//      never "did a guard fire while scanning". Which guard fires depends on
//      where within the run the entry landed, so an entry-dependent flag gives
//      one paragraph three different answers depending on scroll position.
@(private = "file")
md_para_bounds :: proc(doc: ^Document, p: int) -> (start, end: int, setext: int, capped, ok: bool) {
	buf: [RENDER_LINE_CAP]u8
	line, lend, entry_capped := md_line_at(doc, p, buf[:])
	start, end = p, lend

	// A `p` that is not a real line start cannot establish the run's start, so
	// `start = p` above is not trustworthy and the block is forced capped even if
	// both scans complete within budget. markdown_draw walks a line longer than
	// RENDER_LINE_CAP in capped segments, and doc.top can land mid-line.
	entry_line_start, entry_line_start_exact := base.pt_line_start_cap(&doc.pt, p, RENDER_LINE_CAP)
	entry_is_line_start := entry_line_start_exact && entry_line_start == p

	trunc_back, trunc_fwd := !entry_is_line_start, entry_capped
	back_lines, fwd_lines := 0, 0
	q, r := p, lend
	// The underline entry sets this false: an underline is the run's LAST line, so
	// there is nothing below it to scan for.
	scan_fwd := true
	// THE JOIN RULE IS PAIRWISE (batch 2, markdown_containers.odin): a line joins
	// the line above it when md_cont_joins says so, and nothing else decides it.
	// That one predicate covers what this procedure used to spell as three things
	// -- a prose run, the ONE list item or blockquote it lazily continues (the
	// "owner"), and now consecutive `>` lines, which are one paragraph in ONE
	// quote. Because it is a pure function of two adjacent lines, the maximal run
	// containing a line is the same run from every entry, which is the property
	// "THREE ENTRIES, ONE ANSWER" above is about. `head` is the signature of the
	// line at `start`, `tail` of the line at `end`.
	pipes: Md_Pipe_Memo
	entry := md_line_sig_at(doc, p, line, &pipes)
	head, tail := entry, entry

	if under := md_setext_level(line); under > 0 {
		// THE UNDERLINE ENTRY, the mirror of the owner entry below. An underline is
		// only an underline when a plain paragraph line sits directly above it; with
		// anything else above (a blank, a list item, another underline, the top of the
		// file) it is a thematic break or a stray line of `=`, so this refuses and the
		// line becomes its own block.
		//
		// The line above is found from `entry_line_start`, not from `p - 1`: for a `p`
		// in the middle of the underline `p - 1` is still inside it and would find the
		// underline's own start. Such an entry is forced capped by
		// `entry_is_line_start` regardless, but the scan should walk the document, not
		// a mis-derived position.
		if !entry_line_start_exact || entry_line_start <= 0 {return 0, 0, 0, false, false}
		ps, exact := base.pt_line_start_cap(&doc.pt, entry_line_start - 1, RENDER_LINE_CAP)
		if !exact {return 0, 0, 0, false, false}
		pl, _, pl_capped := md_line_at(doc, ps, buf[:])
		head = md_line_sig_at(doc, ps, pl, &pipes)
		// md_is_run_line, or a pipe line that is prose (md_line_sig_at): the prose
		// entry's promotion reads only the line after its run, so it would underline
		// such a run, and this entry must agree.
		if !md_is_run_line(pl) && !(head.pipe && head.plain) {return 0, 0, 0, false, false}
		if pl_capped {trunc_back = true}
		setext = under
		back_lines = 1
		start, q = ps, ps
		scan_fwd = false
	} else if !entry.para {
		// Not paragraph text at all (a heading, a rule, a fence, a table row, a blank,
		// an empty `>`): no run.
		return 0, 0, 0, false, false
	}

	for q > 0 {
		if p - q > md_para_budget {trunc_back = true;break}
		ps, exact := base.pt_line_start_cap(&doc.pt, q - 1, RENDER_LINE_CAP)
		if !exact {trunc_back = true;break}
		pl, _, pl_capped := md_line_at(doc, ps, buf[:])
		ps_sig := md_line_sig_at(doc, ps, pl, &pipes)
		if !md_cont_joins(ps_sig, head) {break}
		if pl_capped {trunc_back = true}
		back_lines += 1
		start = ps
		q = ps
		head = ps_sig
		if back_lines > md_para_max_lines {trunc_back = true;break}
	}

	for scan_fwd && r < doc.pt.length {
		if r - p > md_para_budget {trunc_fwd = true;break}
		ns := r + 1
		if ns > doc.pt.length {break}
		nl, ne, ne_capped := md_line_at(doc, ns, buf[:])
		ns_sig := md_line_sig_at(doc, ns, nl, &pipes)
		if !md_cont_joins(tail, ns_sig) {break}
		if ne_capped {trunc_fwd = true}
		fwd_lines += 1
		end = ne
		r = ne
		tail = ns_sig
		if fwd_lines > md_para_max_lines {trunc_fwd = true;break}
	}

	// THE OWNER: the run's first line is not plain prose -- a list item, a quote or
	// a callout line -- and the rest hang off it. A marker line that continues
	// nothing is an ordinary one-line block and must stay one, so it holds no run.
	owner := !head.plain
	if owner && back_lines + fwd_lines == 0 {return 0, 0, 0, false, false}

	// THE SETEXT PROMOTION, the only place it is decided. It reads the line after the
	// SETTLED `end`, never after `p`, so it is a pure function of the run's extent
	// and every entry into the run finds the same underline (or none).
	if owner {
		// A `---` under a list item or a blockquote is a thematic break, not that
		// block's underline. Entered on the underline (setext already set), this
		// entry therefore holds no run at all.
		if setext > 0 {return 0, 0, 0, false, false}
	} else if setext == 0 && !trunc_fwd {
		// `!trunc_fwd`: with the forward scan truncated, `end` is not the run's edge
		// and the line after it is not the run's terminator, so there is nothing here
		// to read. NO TEST GUARDS THIS TERM (2026-08-01 review, verified by deletion):
		// the answer is refused for being capped either way.
		ns := end + 1
		if ns <= doc.pt.length {
			ul, ue, ue_capped := md_line_at(doc, ns, buf[:])
			if lvl := md_setext_level(ul); lvl > 0 {
				setext = lvl
				end = ue
				fwd_lines += 1
				if ue_capped {trunc_fwd = true}
			}
		}
	}

	// The line-count analog of trap 3: if neither direction's cap tripped, both
	// scans reached the run's true edges, so back+fwd+1 IS the run's real line count
	// and must be checked too. The owner is one of those lines now (it is the run's
	// head), and the underline is counted in `fwd_lines` from a prose entry and as
	// the `+1` entry line from the underline entry.
	total_lines := back_lines + fwd_lines + 1
	capped = trunc_back || trunc_fwd || (end - start) > md_para_budget || total_lines > md_para_max_lines
	return start, end, setext, capped, true
}

// Package-visible so mdjointest can drive the bounds function directly.
// md_para_bounds is `private = "file"`, so this shim is the only way outside
// this file to call it directly -- but it is not the only CALLER: md_para_run
// below memoizes it for the two production call sites, so this shim and those
// two all bottom out in the same single producer.
//
// It DROPS the `setext` return rather than widening the 34 call sites that
// only ever wanted the extent. The level is asserted through
// md_para_run_for_test, which is what production reads anyway; the extent -- the
// half of the promotion this shim does carry -- covers the underline here exactly
// as it does there.
md_para_bounds_for_test :: proc(doc: ^Document, p: int) -> (start, end: int, capped, ok: bool) {
	s, e, _, c, o := md_para_bounds(doc, p)
	return s, e, c, o
}

// Four slots, mirroring MD_TABLE_SLOTS -- but note the difference, because the
// two comments should not be read as making the same kind of claim.
// MD_TABLE_SLOTS' count answers a MEASURED thrash. This one does not: rebuilt at
// MD_PARA_SLOTS :: 1, every mdperftest fixture is unchanged within noise
// (4.450 / 5.155 / 1.606 / 1.654 ms against 4.402 / 5.124 / 1.584 / 1.604) and
// mdjointest stays green, so on every document that exists today one slot is
// indistinguishable from four.
//
// Four is kept anyway because the reasoning it was chosen for is sound and the
// cost is four structs on Document: a scroll frame asks about several blocks, and
// a single slot is evicted by the next block and missed on the one after. What is
// NOT claimed is that anything has been observed to need it.
MD_PARA_SLOTS :: 4

// One remembered md_para_bounds answer, keyed on a BYTE WINDOW rather than on the
// entry byte. See md_para_run for why the window is sound.
Md_Para_Cache :: struct {
	valid:     bool,
	revision:  u64, // the buffer this was measured against (doc.revision)
	budget:    int, // md_para_budget / md_para_max_lines as they were at measure
	max_lines: int, // time; mdjointest lowers both, so they are part of the key
	lo, hi:    int, // the window this answer covers, inclusive at both ends
	setext:    int, // 1 or 2 if the run's last line is a setext underline, else 0
	joinable:  bool, // lo/hi ARE the run's true bounds; false = capped, no bounds
}

// THE production question: is there a JOINABLE run containing `p` -- a paragraph
// run, or one lazily continuing the list item or blockquote above it -- and where
// does it begin and end? Memoized over md_para_bounds.
//
// Two things happen here, and both are the point.
//
// 1. The `capped` decision is made ONCE, here, instead of at two call sites that
//    have to keep agreeing. md_join_run and md_block_start_at
//    both refuse a capped run -- the join because a truncated run's bounds are
//    not the run's, the snap because it must land where the join will start --
//    and a review found each of them justifying the rule by the other's failure.
//    Folding it in here makes the agreement structural: there is no longer a
//    `capped` flag at either call site to get out of step. md_para_bounds still
//    returns it, for md_para_bounds_for_test and for mdjointest's trap rows.
//
// 2. The scans are skipped when a previous answer already covers `p`. Without
//    this every resolver call walks the whole run. Measured on mdperftest's
//    `hardwrap 1x2000` fixture, debug build, 2026-08-01: md_scroll_px 4.015 ms
//    with this lookup disabled, 0.005 ms with it, and the whole scroll frame
//    13.849 -> 1.633 ms. The 4000-line fixture, where the run is capped and
//    NOTHING joins, went 39.783 -> 1.615 ms -- the join's cost there was never
//    the joining, it was asking this question once per block per frame.
//
// WHY A WINDOW IS SOUND. For an entry that is a real line start, the answer is a
// property of the RUN, not of the entry -- md_para_bounds' trap 3 and the
// line-count check under it exist to make `capped` entry-independent, and
// mdjointest asserts it directly ("one answer per paragraph, whatever byte you
// enter at"). So:
//
//   * joinable: [lo, hi] are the run's true edges, every line start between them
//     is a line of that run, and md_para_bounds would return the same triple from
//     each of them. That includes a SETEXT UNDERLINE, whose bytes are inside the
//     window because the run covers it -- which is the whole point of putting the
//     promotion in the bounds layer. `setext` rides along in the slot for the same
//     reason `lo`/`hi` do: it is a property of the run, so serving it out of a
//     window measured from one entry cannot give another entry a different level.
//   * not joinable: [lo, hi] is the truncated window the scans reached. It is a
//     SUBSET of the same contiguous run, so every line start in it is in that run
//     -- and the run is capped from every entry, so the answer is `false` for all
//     of them. The truncated bounds themselves are entry-dependent and are
//     deliberately NOT handed back; nothing needs them.
//
// THE TRAP, and why the line-start test guards both the lookup and the store: a
// `p` that is not a line start is forced capped by md_para_bounds' own
// `entry_is_line_start` check EVEN WHEN the run is small and joins fine from
// every real line start in it. Caching that answer would poison the whole window
// with a verdict that was about the entry and not about the run. So a mid-line
// entry neither reads the cache nor writes it; it pays the scan and gets the
// unmemoized answer, which is what it asked for.
@(private = "file")
md_para_run :: proc(doc: ^Document, p: int) -> (start, end: int, setext: int, ok: bool) {
	ls, exact := base.pt_line_start_cap(&doc.pt, p, RENDER_LINE_CAP)
	line_start := exact && ls == p
	if line_start {
		for &e in doc.md_para {
			if !e.valid || e.revision != doc.revision {continue}
			if e.budget != md_para_budget || e.max_lines != md_para_max_lines {continue}
			if p < e.lo || p > e.hi {continue}
			if e.joinable {return e.lo, e.hi, e.setext, true}
			return 0, 0, 0, false
		}
	}
	s, en, lvl, capped, pok := md_para_bounds(doc, p)
	if !pok {return 0, 0, 0, false}
	if line_start {
		slot := &doc.md_para[doc.md_para_next]
		doc.md_para_next = (doc.md_para_next + 1) % MD_PARA_SLOTS
		slot^ = {
			valid     = true,
			revision  = doc.revision,
			budget    = md_para_budget,
			max_lines = md_para_max_lines,
			lo        = s,
			hi        = en,
			setext    = lvl,
			joinable  = !capped,
		}
	}
	if capped {return 0, 0, 0, false}
	return s, en, lvl, true
}

// Package-visible so mdjointest can assert on the MEMO -- that it answers the
// same as md_para_bounds from every line start of a run, and that an edit
// retires it -- rather than only on the producer underneath.
//
// The `setext` return is dropped here for the same reason
// md_para_bounds_for_test drops it: the eight existing call sites ask about the
// extent. md_para_setext_for_test below is the one that carries it.
md_para_run_for_test :: proc(doc: ^Document, p: int) -> (start, end: int, ok: bool) {
	s, e, _, o := md_para_run(doc, p)
	return s, e, o
}

// The memo's WHOLE answer, promotion included, so mdjointest can assert that the
// setext level is a property of the run and not of the byte it was asked about.
// Entry independence for the extent is only half the claim; a level that differed
// between the prose entry and the underline entry would render the same block as
// an h1 from above and an h2 from below.
md_para_setext_for_test :: proc(doc: ^Document, p: int) -> (start, end, setext: int, ok: bool) {
	return md_para_run(doc, p)
}

// Per-column maxima across the whole block, plus the separator row's alignments.
// Returns the populated cache; caller owns storage.
//
// Package-visible rather than file-private so the mdtabletest mode can drive the
// O(1) oversized branch directly with `oversize=true`, without needing a real
// >1 MB fixture. That direct call bypasses md_table_bounds entirely, so it does
// NOT exercise how `oversize` gets set — two Criticals hid for a round behind
// exactly that gap. The bounds drive-through (lowering md_table_budget so a
// normal-sized fixture trips the real guards) is what actually tests oversize
// detection; this export is only for the measurement branch below it.
md_table_measure :: proc(doc: ^Document, t: ^plat.Text, start, end: int, oversize: bool) -> Md_Table_Cache {
	c := Md_Table_Cache {
		valid    = true,
		start    = start,
		end      = end,
		revision = doc.revision,
		budget   = md_table_budget,
		max_rows = md_table_max_rows,
		oversize = oversize,
	}
	// Past the budget: fixed columns, and NO SCAN AT ALL. Every column is the same
	// width and every row draws at i*(width+pad), which depends on nothing outside
	// the row being drawn — so it is shift-free without measuring anything, and the
	// fallback is O(1) instead of O(block). Scanning the span here just to collect
	// ncols would reintroduce the per-row cost the budget exists to avoid, and the
	// draw already clips at x1, so a generous ncols costs nothing.
	if oversize {
		c.ncols = MD_TABLE_MAX_COLS
		for i in 0 ..< MD_TABLE_MAX_COLS {c.widths[i] = MD_TABLE_FIXED_CELLS}
		return c
	}

	buf: [RENDER_LINE_CAP]u8
	for p := start; p <= end && p < doc.pt.length; {
		line, lend, _ := md_line_at(doc, p, buf[:])
		if !md_is_table_row(line) {break}
		cells := md_split_cells(line, context.temp_allocator)
		if len(cells) > c.ncols {c.ncols = min(len(cells), MD_TABLE_MAX_COLS)}
		if md_row_is_sep(line) {
			for cell, i in cells {
				if i >= MD_TABLE_MAX_COLS {break}
				c.align[i] = md_cell_align(cell)
			}
		} else {
			// The separator row is excluded, so its dashes never inflate a column.
			for cell, i in cells {
				if i >= MD_TABLE_MAX_COLS {break}
				// Measure what will be DRAWN, not the raw cell. md_layout_build shapes
				// `md_inline(cell)`'s runs (see its .Table case above), which strips
				// markdown syntax -- "[label](url)" draws as "label". Measuring the raw
				// cell here counted the brackets and the whole URL as visible width, so
				// a link column's natural width had nothing to do with what it actually
				// rendered as, and the water-fill in md_table_fit_cells starved other
				// columns to feed a link column that only needed a few cells.
				// col0 = 0: a table cell's rendered text is measured from its own start,
				// matching where the shaper starts it.
				rb := strings.builder_make(context.temp_allocator)
				for run in md_inline(cell, is_shadow(doc)) {
					strings.write_string(&rb, run.text)
				}
				w := plat.text_cells(t, transmute([]u8)strings.to_string(rb), 0, .Doc)
				if w > c.widths[i] {c.widths[i] = w}
			}
		}
		if lend >= doc.pt.length {break}
		p = lend + 1
	}
	return c
}

// Cached measure for the block containing `p`, or nil if `p` is not a table row.
// The per-frame cost is the containment test over MD_TABLE_SLOTS entries; a scan
// happens only when the viewport enters a block none of the slots cover, or the
// buffer changed.
// `md_table_budget` and `md_table_max_rows` are part of the key, not just inputs
// to the scan. They are runtime variables so a test can drive md_table_bounds
// into the oversize path on a small fixture, and without them here a lowered
// budget reads back an entry measured at the production one: same revision, same
// containing range, wrong bounds. Measured -- dropping this check returns
// `oversize=false, window=9313` where the lowered budget's answer is a bounded
// ~4.9 KB window, so an oversize assertion passes on a block that was never
// measured as oversize.
//
// mdtabletest used to defend against this by hand, clearing `doc.md_table`
// before every budget change. That worked and could not scale: the guarantee
// lived in seven copies at the call sites instead of in the cache, so a future
// case that forgot one would silently assert against stale numbers. Md_Para_Cache
// keyed on its own budget from the start (md_para_run); this is that fix, one
// cache later.
@(optimization_mode = "favor_size")
md_table_ensure :: proc(doc: ^Document, t: ^plat.Text, p: int) -> ^Md_Table_Cache {
	for &c in doc.md_table {
		if !c.valid || c.revision != doc.revision {continue}
		if c.budget != md_table_budget || c.max_rows != md_table_max_rows {continue}
		if p >= c.start && p < c.end {
			return &c
		}
	}
	start, end, oversize, ok := md_table_bounds(doc, p)
	if !ok {return nil}
	slot := &doc.md_table[doc.md_table_next]
	doc.md_table_next = (doc.md_table_next + 1) % MD_TABLE_SLOTS
	slot^ = md_table_measure(doc, t, start, end, oversize)
	return slot
}

// One fitted column of a table block: where it starts and how wide it is, in
// pixels from the block's own origin.
//
// THE column geometry, produced once per table block by md_table_cols and stored
// on the block's layout. The shaper wraps each cell inside `w` and places it at
// `x`; the draw's column rules and the separator row's rule read the same two
// numbers back. There is no second expression of a column's position anywhere --
// md_col_x, which computed one from cell counts at the draw site while
// md_table_measure computed the widths those counts came from, is gone.
Md_Table_Col :: struct {
	x, w: f32,
}

// Fit a table's NATURAL column widths (in character cells, as md_table_measure
// derived them) into `avail` cells of measure. Returns how many columns survived
// and writes their fitted cell widths into `out`.
//
// Pure integer arithmetic on purpose: it is the whole of the measure-fit decision,
// it needs no device and no font, and a test can drive every branch of it directly.
// Cells rather than pixels because the mono face is what makes a table's columns
// line up (the design, "always mono: columns align") -- a column boundary on a whole
// character cell keeps that true, where a proportional fraction of the measure
// would not.
//
// The rule, which is the design's with the divergence documented at MD_TABLE_MIN_CELLS:
//
//  1. Clamp each natural width to [1, MD_TABLE_MAX_CELLS]. The design's upper clamp,
//     reused: one 300-character cell must not claim the entire measure.
//  2. If the clamped widths plus the gutters already fit, use them. A table
//     narrower than the measure is therefore laid out exactly as it was before
//     this existed -- which is why the fit cannot regress the common case.
//  3. Otherwise water-fill: a column wanting no more than its equal share of what
//     is left KEEPS its natural width, and the width it did not want goes back
//     into the pool for the columns that did. Repeat until no column is under the
//     share, then give every remaining column the soft floor and split what's
//     left of the budget PROPORTIONALLY to how much each still wants beyond that
//     floor -- the design's rule, reused: two greedy columns wanting 50 and 300 cells do
//     not end up the same width. The integer remainder is handed out one cell at
//     a time so the fitted widths sum to the budget EXACTLY and no rounding
//     drift leaks past the measure.
//
// Under real pressure (many columns in a narrow pane) the floor is lowered toward
// 1 cell before any column is dropped, and a column is dropped only when even one
// cell each plus the gutters cannot fit -- 32 columns in a pane a dozen characters
// wide. Dropping is the last resort rather than the first because there is no
// scissor rect in this renderer: a column past the measure does not clip, it paints
// over the scrollbar and the other split half.
md_table_fit_cells :: proc(natural: []int, avail: int, out: []int) -> (ncols: int) {
	n := min(len(natural), len(out))
	if n <= 0 {return 0}
	// The soft floor, then the column count. Both loops shrink monotonically and
	// stop at 1, so neither can spin.
	minc := MD_TABLE_MIN_CELLS
	for minc > 1 && n * minc + (n - 1) * MD_TABLE_PAD > avail {minc -= 1}
	for n > 1 && n * minc + (n - 1) * MD_TABLE_PAD > avail {n -= 1}
	budget := max(n * minc, avail - (n - 1) * MD_TABLE_PAD)

	want: [MD_TABLE_MAX_COLS]int
	sum := 0
	for i in 0 ..< n {
		want[i] = clamp(natural[i], 1, MD_TABLE_MAX_CELLS)
		sum += want[i]
	}
	if sum <= budget {
		for i in 0 ..< n {out[i] = want[i]}
		return n
	}

	fixed: [MD_TABLE_MAX_COLS]bool
	remaining, free := budget, n
	for free > 0 {
		share := remaining / free
		changed := false
		for i in 0 ..< n {
			if fixed[i] || want[i] > share {continue}
			fixed[i], out[i] = true, want[i]
			remaining -= want[i]
			free -= 1
			changed = true
		}
		if !changed {break}
	}
	if free > 0 {
		// Every remaining column gets the floor first, then the rest of the
		// budget splits PROPORTIONALLY to how much each still wants beyond that
		// floor -- the design's rule ("distribute leftover width proportionally"),
		// reused rather than diverged from. Basing the weight on want[i]-minc
		// rather than want[i] itself is what keeps out[i] >= minc by
		// construction: a column whose want IS the floor gets none of the
		// leftover and stays exactly at minc, instead of an even split pushing
		// it above its own natural want.
		leftover := max(0, remaining - free * minc)
		extra_sum := 0
		for i in 0 ..< n {
			if fixed[i] {continue}
			extra_sum += max(0, want[i] - minc)
		}
		assigned := 0
		for i in 0 ..< n {
			if fixed[i] {continue}
			add := 0
			if extra_sum > 0 {add = leftover * max(0, want[i] - minc) / extra_sum}
			out[i] = minc + add
			assigned += add
		}
		// The proportional split's integer division rounds down, so up to
		// (free - 1) cells of leftover go unassigned above; hand them out one
		// at a time, same as the even split used to, so the fitted widths
		// still sum to the budget EXACTLY.
		extra := leftover - assigned
		for i in 0 ..< n {
			if fixed[i] {continue}
			if extra <= 0 {break}
			out[i] += 1
			extra -= 1
		}
	}
	return n
}

// THE advance a table's column arithmetic is denominated in.
//
// One producer, because there are two candidates and they are not the same pixel.
// The cell COUNTS come from plat.text_cells; the cell TEXT is laid out by the
// proportional shaper, which advances by the font's real advance. So the number
// that turns a count into a pixel width has to be the shaper's, or a column
// fitted to its content's own natural width is not wide enough to hold it.
//
// NOT plat.text_char_width, which is what this used to be: that ROUNDS to a whole
// pixel, and has to -- the editor's grid needs an integral cell because text_draw
// advances its pen by the same number, so the glyphs and every rect positioned
// against column n*cell_w cannot drift. The preview's table is not on that grid.
//
// The cost of the mix-up, live: at the default 16px document size m.table is 15px,
// where the rounded cell is 8.0000 and the real advance 8.2471. A table narrower
// than the measure is fitted at its NATURAL widths, so a 6-cell column came out
// 48.0px while its 6-character cell shapes to 49.48px -- the shaper's greedy break
// then fired on the cell's last glyph and every such cell dropped its last word
// (or, with no space in it, its last character) onto a second line. That is the owner's
// "it looks like it's not respecting the spaces all the time" on a table
// (2026-07-29): the break lands on the space, so the space is what appears to go
// missing. The sign flips with the size -- at 24px the rounded 13.0000 exceeds the
// real 12.6455, columns come out too wide instead and nothing wraps early, which
// is why mdtest's px_=24 table sections were all green while the shipped default
// size was broken. md_table_fit_selftest sweeps sizes for exactly that reason.
md_table_char_w :: proc(gfx: ^plat.Gfx, t: ^plat.Text, m: ^Md_Metrics) -> f32 {
	return plat.text_advance(gfx, t, '0', m.table, .Doc)
}

// The fitted pixel geometry of one table block's columns, for a pane whose content
// column is `measure` pixels wide at a mono advance of `char_w` (md_table_char_w --
// the shaper's advance, not the editor grid's rounded cell).
//
// The one production call site is md_layout_build, which stores the result on the
// block's layout and lets the draw read it back. Package-visible rather than
// file-private for the same reason md_table_measure is: mdtest asks it the
// identical question the layout asked, so a pixel assertion about a column can be
// written against the geometry the layout actually used instead of a copy of it.
md_table_cols :: proc(c: ^Md_Table_Cache, measure: f32, m: ^Md_Metrics, allocator := context.allocator) -> []Md_Table_Col {
	if c == nil || c.ncols <= 0 {return nil}
	pad, bw := md_table_cell_pad(), md_table_border()
	cell := 2 * pad + bw // what a column costs beyond its text: padding and its left border
	n := min(c.ncols, MD_TABLE_MAX_COLS)
	w: [MD_TABLE_MAX_COLS]f32
	if c.oversize {
		// Past the budget nothing was scanned (md_table_measure): fixed columns, as
		// many as the measure holds.
		fixed := m.body * 8
		k := 0
		for k < n && f32(k + 1) * (fixed + cell) + bw <= measure {k += 1}
		n = max(1, k)
		for i in 0 ..< n {w[i] = fixed}
	} else {
		// The text room once every column's padding and border are paid for. Under
		// pressure the softest floor is one em of text; a column is dropped only when
		// even that does not fit (there is no scissor here: a column past the
		// measure would paint over the scrollbar).
		floor := m.body
		for n > 1 && f32(n) * (floor + cell) + bw > measure {n -= 1}
		room := max(f32(n) * 1, measure - f32(n) * cell - bw)
		// The natural widths, a hair over the measured advance sum so the shaper's
		// own sum of the same advances can never break the cell's last glyph.
		want: [MD_TABLE_MAX_COLS]f32
		sum := f32(0)
		for i in 0 ..< n {
			want[i] = max(md_table_min_text(m), c.pxw[i] + 0.01)
			sum += want[i]
		}
		if sum <= room {
			for i in 0 ..< n {w[i] = want[i]}
		} else {
			// Water-fill (md_table_fit_cells' rule, in pixels): a column wanting no
			// more than its share keeps its natural width; the rest split what is left
			// in proportion to what each still wants beyond the floor.
			fixed: [MD_TABLE_MAX_COLS]bool
			remaining, free := room, n
			for free > 0 {
				share := remaining / f32(free)
				changed := false
				for i in 0 ..< n {
					if fixed[i] || want[i] > share {continue}
					fixed[i], w[i] = true, want[i]
					remaining -= want[i]
					free -= 1
					changed = true
				}
				if !changed {break}
			}
			if free > 0 {
				fl := min(floor, remaining / f32(free))
				leftover := max(0, remaining - f32(free) * fl)
				extra := f32(0)
				for i in 0 ..< n {if !fixed[i] {extra += max(0, want[i] - fl)}}
				for i in 0 ..< n {
					if fixed[i] {continue}
					w[i] = fl + (leftover * max(0, want[i] - fl) / extra if extra > 0 else leftover / f32(free))
				}
			}
		}
	}
	out := make([]Md_Table_Col, n, allocator)
	left := f32(0)
	for i in 0 ..< n {
		out[i] = {x = left + bw + pad, w = w[i]}
		left += w[i] + cell
	}
	return out
}

// The pixel extent of a fitted row: its last column's right border. Derived from
// the stored geometry, so the card, the zebra band and the dump cannot be a
// different width from the columns they sit around.
md_table_extent :: proc(cols: []Md_Table_Col) -> f32 {
	if len(cols) == 0 {return 0}
	last := cols[len(cols) - 1]
	return last.x + last.w + md_table_cell_pad() + md_table_border()
}

// One styled run of a line's inline content.
Md_Run :: struct {
	text:                    string,
	bold, ital, code, link:  bool,
	strike:                  bool, // ~~text~~ (GFM)
	url:                     string,
	mark, tag, sup, wiki:    bool, // Obsidian ==x==, #tag, [^n], [[x]] (md_cont_inline)
	// Batch 4 (P1, P8, P10): an [[x]] with no the project notes beside the file; the inline-HTML
	// whitelist's <u> <kbd> <sub>; a tag outside the whitelist, drawn as muted
	// source; an inline $math$ chip (labeled source, P10: a renderer may replace
	// it later, so it stays a kind of its own rather than becoming code).
	unresolved, under, kbd:  bool,
	sub, html_src, math:     bool,
	hsup:                    bool, // <sup> (raised, in the text's own color; `sup` is a footnote ref)
}

// --- the UI design 9.3, the preview type scale ------------------------------------
//
// Every size is a multiple of the base document size S, so Ctrl+= scales the
// whole preview for free, and every one of them is `round(k * S)` computed ONCE
// into this struct.
//
// The rounding USED to be load-bearing: Glyph_Key.px was a u16 that glyph_get
// truncated into, so two fractional sizes that truncated alike shared one cache
// entry, advance and bitmap both. The key is 1/64 px now (glyph_key_px, 6dr), so
// a fractional size is safe, and the heading sizes are exact to match Obsidian's.
// The rest stay rounded because Obsidian's own computed sizes for them are whole.
//
// So: nothing in the preview may multiply S by a ratio at a draw site. It reads
// a field of this struct, which was rounded when the struct was built.
// Where the preview's readable column sits in its pane, and whether there is one.
//
// CENTER IS THE DEFAULT since 6dr, because it is OBSIDIAN'S default
// (readableLineLength: true, a 700px column centered in the pane) and the preview
// now matches Obsidian as it ships. It used to be .Full, because the owner's own vault
// turns readable line length off; the setting is persisted, so an existing
// settings.txt keeps whatever it says and only a fresh install sees the change.
//
// FULL AND LEFT SHARE AN ORIGIN AND DIFFER IN WIDTH. Full stretches the column to
// the pane; Left caps it at `measure` and pins it to the left. They are not the
// same state, and any test that distinguishes them has to compare the WIDTH --
// comparing origins alone cannot tell them apart.
//
// Named Md_Column, not Md_Align: Md_Align is taken, by a table cell's text
// alignment, and one of the two would have had to be read in context forever.
Md_Column :: enum u8 {
	Full, // no readable-width cap: the column IS the pane
	Left,
	Center,
	Right,
}

// The preview's column state, sampled by md_metrics the way UI_SCALE and the
// theme are. A global for the same reason those are: md_metrics is the single
// point at which a pass samples the world, and threading a setting through every
// caller of every layout entry point to reach it would be a parameter on a dozen
// signatures that only one line reads.
g_md_column: Md_Column = .Full

Md_Metrics :: struct {
	s:            f32, // the base document size S, as handed in
	// Sizes, round(k * S) -- except head, exact (6dr). head[0] is unused so head[level] indexes directly.
	head:         [7]f32,
	// Per-level heading leading, from Obsidian's --h1-line-height … --h6-line-height
	// (1.2 / 1.2 / 1.3 / 1.4 / 1.5 / 1.5). Indexed like `head`, head_lead[0] unused.
	//
	// NOT line_height(). That is LINE_SPACING -- the editor GRID's 1.5 (doc.odin:43),
	// shared by every row of the document surface -- and a heading is not on that
	// grid. Using it gave every heading one leading, which is most of why our
	// headings read as loose beside Obsidian's: a 1.618 S h1 wants 1.2, not 1.5.
	//
	// NOT rounded (6dr): Obsidian's are fractional, and see md_metrics.
	head_lead:    [7]f32,
	body:         f32, // 1.00 S
	code:         f32, // 0.875 S -- inline and fenced (6dr)
	table:        f32, // 0.95 S
	// 0.88 S. RESERVED, and deliberately still computed: 9.3 gives the preview a
	// caption row, but every construct that would use one -- image captions,
	// table captions, footnote text -- is in 9.2's unimplemented list, so nothing
	// reads this today. Kept because the row is part of the type scale and the
	// metrics test asserts the whole scale is round(k * S) in one place; dropping
	// it would mean re-deriving 0.88 S at whichever draw site first needs it,
	// which is the ratio-at-a-draw-site this struct's header forbids. Marked
	// rather than deleted so "nothing reads it" reads as a decision (L6).
	caption:      f32,
	// Requested leading for body prose (1.65 S). NOT the leading you get: a face
	// whose ascent + descent exceeds it is clamped up per line by the shaper, and
	// Georgia's is 1.136 em, so this is a floor. Read Shaped.line_h /
	// Shaped.line_boxes[l].h back for what actually happened.
	body_lead:    f32,
	// Vertical rhythm, all round(k * S). Adjacent margins COLLAPSE (the gap
	// between two blocks is max(prev.below, next.above)), which is what browsers
	// do and what the spec's own numbers assume -- a paragraph's 0.8 S below and
	// an h2's 1.6 S above are not meant to sum to 2.4 S.
	head_above:   [7]f32,
	head_below:   [7]f32,
	// 2.5 S -- Obsidian's --heading-spacing, the space above a heading that FOLLOWS
	// CONTENT. A pair rule, not a block's own property, so it is applied by the
	// walk's collapse and never by md_layout_build: a cached entry cannot see its
	// predecessor, and baking a neighbor into one is how a cache serves the wrong
	// geometry after an edit above it. A heading after another heading, and the
	// document's first block, do not get it.
	head_pair:    f32,
	para_below:   f32, // 0.8 S
	// 0.075 S INSIDE a list item, top and bottom: Obsidian's `li { padding-block:
	// var(--list-spacing) }`. Padding, not a gap: items touch, 26.4 px each at 16 px
	// (6dr). It used to be a 0.15 S gap below every item, which put the text 1.2 px
	// high in a box 2.4 px short.
	list_pad:     f32,
	quote_above:  f32, // 0.8 S
	quote_below:  f32, // 0.8 S
	fence_above:  f32, // 1.0 S
	fence_below:  f32, // 1.0 S
	// Fixed pixel quantities, DPI-scaled rather than S-scaled: they are
	// decorations, not type. Values from Obsidian's own tokens under C7, with
	// what the design asked for noted where the two differ.
	rule_gap:     f32, // 32px above and below a thematic break (Obsidian; 9.2 item 10 said 24)
	rule_h:       f32, // 2px -- --hr-thickness. Was a bare hairline() at the draw.
	fence_pad:    f32, // 12px VERTICAL inside a fenced block -- --size-4-3
	fence_pad_x:  f32, // 16px HORIZONTAL -- --size-4-4. Obsidian's fence padding
	// is not square (`padding: var(--size-4-3) var(--size-4-4)`) and ours used one
	// number for both axes.
	code_radius:  f32, // 4px behind an inline code span -- --radius-s. Was 3.
	// 0.3 em of the CODE size, from `code { padding: 0.15em 0.3em }`. S-derived
	// rather than DPI-derived because it is a property of the TEXT it sits behind:
	// a code span at 0.8 S wants proportionally less air than one at 2 S.
	code_pad_x:   f32,
	fence_radius: f32, // 4px on the fenced block -- the SAME --radius-s token. Was
	// 6, which read as the rounder, softer corner of the two and is most of why a
	// fence looked unlike Obsidian's at a glance.
	quote_inset:  f32, // 24px per blockquote level -- --size-4-6. Was 16 (9.2 item 7).
	quote_bar_w:  f32, // 2px -- --blockquote-border-thickness. Was max(sx(2), 2)
	// spelled at the draw, which is the same number with no name.
	task_box:     f32, // 14px checkbox (9.2 item 9)
	// 20px HORIZONTALLY, both sides -- Obsidian's --file-margins (--size-4-5).
	// The design's measure line gave 40px on the left and nothing on the right, so the
	// preview's text ran into the scrollbar.
	//
	// The vertical margins are NOT this and are not owed: `ytop` comes from
	// doc_content_box, which already insets by TEXT_MARGIN_Y. This field's first
	// comment claimed "every side" and gave the top margin as its motivation, which
	// was wrong twice over -- three readers, all horizontal, and a top inset that
	// already existed. Fixed after the whole-branch review; the project rules standing
	// complaint is that audits cite comments as though they describe the code, and
	// this was a fresh instance of exactly that.
	pad:          f32,
	// LIST INDENTATION IS S-DERIVED, NOT DPI-DERIVED, and that is a fix rather
	// than a port. The design item 5 said "24px per list level" and sx(24) scales with
	// the MONITOR, so a reader who raised the preview font size got the same 24px
	// indent under twice the text -- the marker crowded the prose it belongs to.
	// Obsidian denominates both in text: `ul > li { margin-inline-start: 3ch }`
	// for the first level and --list-indent (--indent-unit 0.5625em x
	// --indent-size 4 = 2.25em) for each level under it.
	list_indent:  f32, // FIRST level: 3ch of the body face
	list_step:    f32, // each level below the first: 2.25 S
	// 0.8 em, the bullet's hang: `.list-bullet { margin-inline-start: -0.8em }`.
	// The marker sits this far LEFT of its item's prose, rather than the prose
	// sitting a whole indent step right of the marker, which is what put a
	// bullet's text almost a tab away from it.
	list_hang:    f32,
	// THE READABLE COLUMN WIDTH, when one is asked for: 43.75 S.
	//
	// Obsidian's --file-line-width is 700px at its own 16px base, and 700/16 is
	// 43.75 -- so this is that number expressed as a RATIO rather than as a pixel
	// constant, which is what keeps it right when the reader changes the preview
	// font size. A hardcoded 700px would be a narrower column in characters at
	// every size but 16.
	//
	// It replaces the design's "72ch". Two reasons, and the second is the real one: 72ch
	// is 72 advances of `0` in a PROPORTIONAL face, which is not 72 characters of
	// anything anyone reads; and C7 measures this preview against Obsidian, whose
	// own answer is this one.
	//
	// Whether it BINDS is `column` below. Under .Full it is not consulted at all.
	measure:      f32,
	// Where the readable column sits in the pane, and whether there is one.
	//
	// .Full is the default and means NO column: the text runs the whole pane, which
	// is what the owner's Obsidian does (his app.json has readableLineLength false) and
	// so is the thing the preview is being compared against. The other three apply
	// `measure` and place it.
	//
	// It reaches here through a global, the same way ui_scale and the theme do,
	// because md_metrics is the one place that samples the world for a pass.
	column:       Md_Column,
	// Not type at all: the state OUTSIDE this struct that a block's layout also
	// depends on, sampled ONCE per pass here because this struct is already the
	// thing md_pass builds once and hands to every block. All three are cache-key
	// terms (see MD_LAYOUT_SLOTS); nothing draws with them.
	ui_scale:     f32,
	theme:        u64,
	// Which faces are loaded (plat.text_face_gen). Sits in exactly the position
	// `theme` does and for the same mechanism -- a layout bakes something that a
	// global can move underneath it -- but what it protects is GEOMETRY, not
	// color: every glyph position, every soft-wrap point and every block height
	// in a cached entry came out of the shaper at the advances of whichever
	// families were loaded when it was built. Settings > Font reloads the .Doc
	// chain (settings_apply_font), which is what inline code and fenced blocks
	// draw on, and text_reset_atlas alone does not touch a laid-out entry: the
	// atlas rasterizes the new family while the cache keeps the old family's
	// spacing, wrap points, inline-code backgrounds and link rects. Note that
	// `measure` cannot stand in for this -- it is 72 advances of the BODY face,
	// invariant under a .Doc change.
	faces:        u64,
}

// The theme's identity as one number, for the layout cache key.
//
// A HASH of g_theme rather than a generation counter bumped at each assignment
// site. The global is assigned from main.odin's startup, the Settings theme
// cycle, theme_edit_current, theme_reapply_if_active and a dozen test modes, and
// "every future assignment remembers to bump the counter" is exactly the promise
// the project rules one-producer rule exists to stop making -- a missed site is a
// silent stale-color bug, not a compile error.
//
// It also makes the test honest. A probe switches themes by assigning g_theme,
// which is what the reviewer's probe did and what every existing themetest does;
// under a counter the probe would have to bump the counter itself, and would
// then be asserting that the cache reads a number the test just set rather than
// that a theme switch invalidates.
//
// 40 roles x 4 channels, once per md_pass (at most three passes a frame): 160
// multiply-xors against a pass that shapes text.
@(private = "file")
md_theme_gen :: proc() -> u64 {
	h := u64(0xcbf29ce484222325) // FNV-1a
	// The language definitions are part of what a fence's colors were baked
	// from: a reload keeps every fence lexer's POINTER and changes what it does
	// (langs.odin), so it must change this key too.
	h = (h ~ g_lang_gen) * 0x100000001b3
	for role in g_theme {
		for c in role {
			h = (h ~ u64(transmute(u32)c)) * 0x100000001b3
		}
	}
	return h
}

// round(k * S), floored at 1 so a degenerate S cannot produce a 0 px face.
md_scale :: #force_inline proc(s, k: f32) -> f32 {return max(1, f32(int(s * k + 0.5)))}

// The whole type scale for base size `s`. Built once per pass, never per block
// and never per draw call.
//
// `t` is needed only for the `ch` measure, which is a property of the body face.
@(optimization_mode = "favor_size")
md_metrics :: proc(t: ^plat.Text, s: f32) -> (m: Md_Metrics) {
	m.s = s
	// THE SCALE IS OBSIDIAN'S, and that is decision C7 rather than a tweak: the
	// preview is measured against Obsidian and Obsidian wins where it and the design
	// conflict (the project notes). Read out of its own app.css --
	// --h1-size: 1.618em and so down -- not eyeballed from a screenshot. Ours was
	// far more contrasty: 1.85 at the top and 1.00 by h5, against a near-geometric
	// ladder where each step is about 1.10x the next.
	//
	// UNROUNDED since 6dr, sizes and leading both. Chromium lays an h1 out at
	// 25.888 px in a 31.07 px box, and rounding each to whole pixels put every
	// heading up to half a pixel off in size and the blocks below it off by the
	// sum. The drift the rounding guarded against is real on the editor GRID
	// (doc.odin:224), where thousands of rows stack; a document has a handful of
	// headings, and Obsidian's own positions are fractional the same way.
	m.head = {0, max(1, s * 1.618), max(1, s * 1.462), max(1, s * 1.318), max(1, s * 1.188), max(1, s * 1.076), max(1, s * 1.000)}
	m.head_lead = {0, m.head[1] * 1.2, m.head[2] * 1.2, m.head[3] * 1.3, m.head[4] * 1.4, m.head[5] * 1.5, m.head[6] * 1.5}
	m.body = md_scale(s, 1.00)
	m.code = md_scale(s, 0.875) // Obsidian's computed code size: 14px at 16 (6dr). Was 0.80, a wrong reading of --code-size.
	m.table = md_scale(s, 1.00) // --table-text-size IS --font-text-size. Was 0.95.
	m.caption = md_scale(s, 0.88)
	m.body_lead = md_scale(s, 1.50) // --line-height-normal. Was 1.65, 10% looser.
	// OBSIDIAN'S RHYTHM DOES NOT VARY BY LEVEL, and ours did. Its two rules are
	//   h1..h6 { margin-block-start: 1rem; margin-block-end: 1rem }
	//   :is(p,pre,table,ul,ol) + :is(h1..h6) { margin-top: 2.5rem }
	// so what a heading carries ON ITS OWN is 1.0 S either side, and the 2.5 S is a
	// property of the PAIR (content, then heading). The pair half is applied in
	// md_walk's collapse, where the previous block is known -- a cached layout must
	// not bake in a neighbor it cannot see.
	//
	// h1's space-above used to be 0 here, commented "it is the document's opening
	// element". That intent is right and is now expressed properly: Obsidian's
	// `.markdown-rendered > :first-child { margin-top: 0 }` zeroes the FIRST BLOCK
	// whatever its kind, which md_walk applies. A document opening with a paragraph
	// got no such treatment before, and an h1 in the MIDDLE of a document -- where
	// it wants the full gap -- was given none.
	m.head_above = {0, md_scale(s, 1.00), md_scale(s, 1.00), md_scale(s, 1.00), md_scale(s, 1.00), md_scale(s, 1.00), md_scale(s, 1.00)}
	m.head_below = {0, md_scale(s, 1.00), md_scale(s, 1.00), md_scale(s, 1.00), md_scale(s, 1.00), md_scale(s, 1.00), md_scale(s, 1.00)}
	m.head_pair = md_scale(s, 2.50) // --heading-spacing: calc(--p-spacing * 2.5)
	m.para_below = md_scale(s, 1.00) // --p-spacing: 1rem. Was 0.80.
	m.list_pad = s * 0.075 // --list-spacing: 0.075em, as padding on both edges
	m.quote_above, m.quote_below = md_scale(s, 1.00), md_scale(s, 1.00)
	m.fence_above, m.fence_below = md_scale(s, 1.00), md_scale(s, 1.00)
	m.rule_gap = sx(32) // Obsidian's hr margin, measured 32/32 (6dr). Was 24 (9.2 item 10).
	m.rule_h = sx(2)
	m.fence_pad = sx(12)
	m.fence_pad_x = sx(16)
	m.code_radius = sx(4)
	m.code_pad_x = m.code * 0.30 // 4.2px at 14: Chromium does not round padding
	m.fence_radius = sx(4)
	m.quote_inset = sx(24)
	m.quote_bar_w = sx(2)
	// 1 em, Obsidian's --checkbox-size (--font-text-size), so S-derived (6dr). Was
	// a fixed 14px from 9.2 item 9.
	m.task_box = md_scale(s, 1.00)
	m.pad = sx(20) // --file-margins: var(--size-4-5), all four sides
	m.column = g_md_column
	// A `ch` is the body face's advance for '0' -- CSS's own definition, and the
	// same one m.measure below uses. Read once: text_advance is a cache lookup,
	// but two call sites for one quantity is the thing the one-producer rule is
	// about, not the cost.
	ch := plat.text_advance(nil, t, '0', m.body, .Body)
	m.list_indent = 3 * ch // `ul > li { margin-inline-start: 3ch }`
	m.list_step = md_scale(s, 2.25) // --indent-unit 0.5625em * --indent-size 4
	m.list_hang = md_scale(s, 0.80) // .list-bullet's -0.8em
	m.measure = md_scale(s, 43.75) // --file-line-width: 700px at a 16px base
	m.ui_scale, m.theme, m.faces = UI_SCALE, md_theme_gen(), plat.text_face_gen(t)
	return
}

// NO HEADING CARRIES A RULE UNDER IT. C7 (the project notes) measures
// the preview against Obsidian, and Obsidian's reading view draws no heading
// border at all -- `.code-block-flair` aside, there is no border-bottom on any
// h1..h6 rule in its app.css. 9.2 item 1 and 9.3's "+ md_rule" asked for one on
// h1 and h2; Obsidian wins where they conflict, and the owner chose it directly
// (2026-09-03) with the two put side by side.
//
// The PROCEDURE stays, returning false, rather than the two call sites losing
// their branch. It is the single producer of "does this heading have a rule",
// read by the height (md_layout_build) and by the draw (md_block_draw), and
// those two must never be able to disagree -- which is exactly what deleting it
// and hand-editing both sites invites. It also keeps the decision in one place
// to reverse if the rule ever comes back.
//
// The 2.5 S above a heading that follows content (m.head_pair) is what separates
// sections now, which is what Obsidian uses and is why the rule is not missed.
@(private = "file")
md_head_rules :: #force_inline proc(level: int) -> bool {return false}

@(private = "file")
is_space :: proc(b: u8) -> bool {return b == ' ' || b == '\t'}

// CommonMark's ASCII punctuation set, used only by the `_` flanking test
// below. `*` doesn't need it -- `*` is allowed to open/close emphasis
// mid-word, only `_` has the intraword restriction.
@(private = "file")
md_is_ascii_punct :: proc(b: u8) -> bool {
	switch b {
	case '!', '"', '#', '$', '%', '&', '\'', '(', ')', '*', '+', ',', '-', '.', '/',
	     ':', ';', '<', '=', '>', '?', '@', '[', '\\', ']', '^', '_', '`', '{', '|', '}', '~':
		return true
	}
	return false
}

// Whether the delimiter run s[start:end] (a run of `_` or `__`) can open
// and/or can close emphasis, per CommonMark's left-/right-flanking rules. String boundaries count as whitespace. This is a single test,
// not the full delimiter-stack algorithm -- see md_inline's `_` cases for
// what that means in practice.
@(private = "file")
md_delim_flanks :: proc(s: string, start, end: int) -> (can_open, can_close: bool) {
	before_ws := start == 0 || is_space(s[start - 1])
	after_ws := end >= len(s) || is_space(s[end])
	before_punct := !before_ws && start > 0 && md_is_ascii_punct(s[start - 1])
	after_punct := !after_ws && end < len(s) && md_is_ascii_punct(s[end])
	left_flank := !after_ws && (!after_punct || before_ws || before_punct)
	right_flank := !before_ws && (!before_punct || after_ws || after_punct)
	// _ can open only if left-flanking and (not right-flanking, or preceded
	// by punctuation). _ can close only if right-flanking and (not
	// left-flanking, or followed by punctuation). That asymmetric guard is
	// exactly what keeps `_` out of the middle of a word like stb_sprintf
	// while still letting `_italic_` and `snake_case_` (one-sided) work.
	can_open = left_flank && (!right_flank || before_punct)
	can_close = right_flank && (!left_flank || after_punct)
	return
}

// Parse a line's inline content into styled runs. Small state machine: ** / __
// bold, * / _ italic, ` code, [text](url) links (base.md_link_read). Non-nested (a
// link's label is plain), which is enough for a preview.
//
// `plain_links`: the text is the HTML reader's shadow (is_shadow). Its
// converter writes a label as it is, `[`, `\` and all, and an address that needs
// no reading; both end at their first closing mark. The four callers pass it, so
// a table's columns are measured by the reading they are drawn by.
@(private = "file")
md_inline :: proc(s: string, plain_links := false, allocator := context.temp_allocator) -> []Md_Run {
	out := make([dynamic]Md_Run, 0, 8, allocator)
	ends: base.Md_Link_Ends
	ends_known := false
	bold, ital, strike := false, false, false
	// The inline-HTML whitelist's own toggles (P8): <u>, <mark>, <kbd>, <sub>, <sup>.
	// Bold, italic and strike are shared with the markdown delimiters, as in HTML.
	hs: Md_Run
	sb := strings.builder_make(allocator)
	flush := proc(out: ^[dynamic]Md_Run, sb: ^strings.Builder, bold, ital, code, strike: bool, hs: Md_Run = {}) {
		if strings.builder_len(sb^) == 0 {return}
		r := hs
		r.text = strings.clone(strings.to_string(sb^), context.temp_allocator)
		r.bold, r.ital, r.code, r.strike = bold, ital, code, strike
		append(out, r)
		strings.builder_reset(sb)
	}
	// MD-10: every delimiter OPENS only when a closer exists
	// later on the line, so an unclosed ` or ~~ or * is a literal character rather
	// than a style for the rest of the line. Still not the full delimiter stack --
	// a lookahead per opener, line-local and cheap.
	//
	// `*` deliberately has NO flanking test, and that is Obsidian, not CommonMark:
	// the audit asked for one (`2 * 3 = 6 and 4 * 5` italicizes), but Obsidian's
	// reading view italicizes exactly that span (tools/obsidian-ref inline-mix), and
	// parity is the bar. `_` keeps its intraword rule, which Obsidian also keeps.
	i, n := 0, len(s)
	for i < n {
		c := s[i]
		switch {
		// A backslash escape takes the NEXT byte literally. Without this, a
		// path like C:\*.txt or a literal asterisk toggled italics and the rest
		// of the line changed style -- CommonMark's escapes are not optional
		// once a document contains any punctuation at all.
		case c == '\\' && i + 1 < n && base.md_escapable(s[i + 1]):
			strings.write_byte(&sb, s[i + 1])
			i += 2
		case c == '`':
			// A run of k backticks opens a code span only if a run of EXACTLY k
			// closes it (CommonMark 6.1), so ``a`b`` is one span holding a`b.
			k := 0
			for i + k < n && s[i + k] == '`' {k += 1}
			close := md_tick_close(s, i + k, k)
			if close < 0 {
				for _ in 0 ..< k {strings.write_byte(&sb, '`')}
				i += k
				continue
			}
			flush(&out, &sb, bold, ital, false, strike, hs)
			body := s[i + k:close]
			if len(body) >= 2 && body[0] == ' ' && body[len(body) - 1] == ' ' && strings.trim_space(body) != "" {
				body = body[1:len(body) - 1]
			}
			if len(body) > 0 {
				append(&out, Md_Run{text = strings.clone(body, context.temp_allocator), bold = bold, ital = ital, code = true, strike = strike})
			}
			i = close + k
		case c == '~' && i + 1 < n && s[i + 1] == '~':
			if strike || strings.contains(s[i + 2:], "~~") {
				flush(&out, &sb, bold, ital, false, strike, hs)
				strike = !strike
			} else {
				strings.write_string(&sb, "~~")
			}
			i += 2
		case c == '*' && i + 1 < n && s[i + 1] == '*':
			if bold || strings.contains(s[i + 2:], "**") {
				flush(&out, &sb, bold, ital, false, strike, hs)
				bold = !bold
			} else {
				strings.write_string(&sb, "**")
			}
			i += 2
		case c == '_' && i + 1 < n && s[i + 1] == '_':
			// `*` may toggle emphasis mid-word; `_` may not (CommonMark's
			// intraword exception applies only to `_`). Without this test,
			// any `_` in a snake_case identifier eats a character and flips
			// every later `_` on the line into an emphasis toggle.
			can_open, can_close := md_delim_flanks(s, i, i + 2)
			if (bold && can_close) || (!bold && can_open && md_has_closer(s, i + 2, "__")) {
				flush(&out, &sb, bold, ital, false, strike, hs)
				bold = !bold
				i += 2
			} else {
				strings.write_byte(&sb, c)
				strings.write_byte(&sb, s[i + 1])
				i += 2
			}
		case c == '*':
			if ital || strings.contains(s[i + 1:], "*") {
				flush(&out, &sb, bold, ital, false, strike, hs)
				ital = !ital
			} else {
				strings.write_byte(&sb, c)
			}
			i += 1
		case c == '_':
			can_open, can_close := md_delim_flanks(s, i, i + 1)
			if (ital && can_close) || (!ital && can_open && md_has_closer(s, i + 1, "_")) {
				flush(&out, &sb, bold, ital, false, strike, hs)
				ital = !ital
				i += 1
			} else {
				strings.write_byte(&sb, c)
				i += 1
			}
		case c == '<':
			// Autolinks, HTML comments and the inline-HTML whitelist.
			if k, ok := md_html_comment_end(s, i); ok {
				i = k // <!-- ... --> is hidden, as Obsidian hides it
				continue
			}
			if url, k, ok := md_autolink(s, i); ok {
				flush(&out, &sb, bold, ital, false, strike, hs)
				append(&out, Md_Run{text = url, bold = bold, ital = ital, strike = strike, link = true, url = url})
				i = k
				continue
			}
			if name, closing, k, ok := md_html_tag(s, i); ok {
				if name == "code" && !closing {
					// <code>: everything up to </code> is code, as a backtick span is.
					if ce := strings.index(s[k:], "</code>"); ce >= 0 {
						flush(&out, &sb, bold, ital, false, strike, hs)
						if ce > 0 {append(&out, Md_Run{text = s[k:k + ce], bold = bold, ital = ital, code = true, strike = strike})}
						i = k + ce + len("</code>")
						continue
					}
				}
				if md_html_toggle(name, closing, &bold, &ital, &strike, &hs, &sb, &out) {
					i = k
					continue
				}
				// Outside the whitelist (P8): the tag itself is drawn as muted SOURCE,
				// and whatever it encloses is ordinary text.
				flush(&out, &sb, bold, ital, false, strike, hs)
				src := hs
				src.text, src.bold, src.ital, src.strike, src.html_src = s[i:k], bold, ital, strike, true
				append(&out, src)
				i = k
				continue
			}
			strings.write_byte(&sb, c)
			i += 1
		case c == '$' && i + 1 < n && s[i + 1] != '$' && s[i + 1] != ' ':
			// Inline math (P10): `$x$` -- Obsidian's rule: no space just inside either
			// dollar, and the closer is not followed by a digit. Shown as a mono chip
			// of its source; the kind is kept (Md_Style.Math) so a renderer can take it.
			if k := md_math_close(s, i + 1); k > 0 {
				flush(&out, &sb, bold, ital, false, strike, hs)
				append(&out, Md_Run{text = s[i + 1:k], bold = bold, ital = ital, strike = strike, math = true})
				i = k + 1
				continue
			}
			strings.write_byte(&sb, c)
			i += 1
		case c == '!' && i + 1 < n && s[i + 1] == '[' && !(i + 2 < n && s[i + 2] == '['):
			// ![alt](src) INSIDE a line of text: the image is drawn only as a block of
			// its own (md_embed_of); here it is its alt text as a link to its source.
			i += 1
		case c == '[' && !plain_links:
			// [label](address "title")
			if !ends_known {ends, ends_known = base.md_link_ends(s), true}
			if l, ok := base.md_link_read(s, i, &ends); ok {
				flush(&out, &sb, bold, ital, false, strike, hs)
				append(&out, Md_Run{text = base.md_link_label(s, l), bold = bold, ital = ital, strike = strike, link = true, url = base.md_link_address(s, l)})
				i = l.next
				continue
			}
			strings.write_byte(&sb, c)
			i += 1
		case c == '[':
			// The shadow's [label](nwt:N)
			rb := base.find_byte(s[i:], ']')
			if rb > 0 && i + rb + 1 < n && s[i + rb + 1] == '(' {
				us := i + rb + 2
				j := us
				for j < n && s[j] != ')' {j += 1}
				if j < n {
					flush(&out, &sb, bold, ital, false, strike, hs)
					append(&out, Md_Run{text = s[i + 1:i + rb], bold = bold, ital = ital, strike = strike, link = true, url = s[us:j]})
					i = j + 1
					continue
				}
			}
			strings.write_byte(&sb, c)
			i += 1
		case:
			strings.write_byte(&sb, c)
			i += 1
		}
	}
	flush(&out, &sb, bold, ital, false, strike, hs)
	return out[:]
}

// The start of the next run of EXACTLY k backticks at or after `from`, or -1.
@(private = "file")
md_tick_close :: proc(s: string, from, k: int) -> int {
	j := from
	for j < len(s) {
		if s[j] != '`' {j += 1;continue}
		r := 0
		for j + r < len(s) && s[j + r] == '`' {r += 1}
		if r == k {return j}
		j += r
	}
	return -1
}

// Is there a later `delim` that could close (not preceded by whitespace)?
@(private = "file")
md_has_closer :: proc(s: string, from: int, delim: string) -> bool {
	j := from
	for j < len(s) {
		k := strings.index(s[j:], delim)
		if k < 0 {return false}
		at := j + k
		if at > 0 && !is_space(s[at - 1]) {return true}
		j = at + len(delim)
	}
	return false
}

// An ATX heading's optional closing sequence (CommonMark 4.2): trailing `#`s
// preceded by a space (or making up the whole content), and the spaces around
// them, are not part of the heading. `# C#` keeps its `#`; `# a ##` reads "a".
md_heading_strip_closing :: proc(s: string) -> string {
	t := strings.trim_right(s, " \t")
	k := len(t)
	for k > 0 && t[k - 1] == '#' {k -= 1}
	if k == len(t) {return t}
	if k == 0 {return ""}
	if t[k - 1] != ' ' && t[k - 1] != '\t' {return t} // `C#`: not a closing sequence
	return strings.trim_right(t[:k], " \t")
}

// A paragraph that is a `$$ ... $$` display-math block: its source between the
// delimiters. `$$x$$` on one line counts, as it does in Obsidian.
md_math_block :: proc(content: string) -> (inner: string, ok: bool) {
	t := strings.trim_space(content)
	if len(t) < 4 || !strings.has_prefix(t, "$$") || !strings.has_suffix(t, "$$") {return}
	return strings.trim(t[2:len(t) - 2], " \t\r\n"), true
}

// The label a source-shown block carries above its source (P10: "math",
// "mermaid"): small, muted, on its own line. A SHAPED span so it takes part in the
// block's one layout (its height is in lay.h, the hit-test and the draw read the
// same boxes), but styled .Label so selection and copy skip it -- it is not
// document text.
MD_LABEL_PX :: f32(12)

md_label_px :: proc(m: ^Md_Metrics) -> f32 {return md_scale(m.s, MD_LABEL_PX / 16)}
md_label_line_h :: proc(m: ^Md_Metrics) -> f32 {return md_label_px(m) * m.body_lead / m.body}

// The first word of a fence opener's info string, lowercased (```mermaid -> "mermaid").
md_fence_info_word :: proc(fence_line: string) -> string {
	tag := strings.trim_space(strings.trim_left(strings.trim_left(strings.trim_space(fence_line), "`"), "~"))
	if sp := strings.index_any(tag, " \t"); sp > 0 {tag = tag[:sp]}
	return strings.to_lower(tag, context.temp_allocator)
}

md_block_label_span :: proc(sb: ^strings.Builder, label: string, m: ^Md_Metrics) -> Md_Draft_Span {
	off := strings.builder_len(sb^)
	strings.write_string(sb, label)
	strings.write_byte(sb, '\n')
	return {off = off, len = len(label) + 1, style = {.Label}, color = g_theme[.Md_Muted], px = md_label_px(m), set = .Body}
}

// --- inline HTML, autolinks and math -----------------------------

// `<!-- ... -->` starting at s[i]: the byte after it, when it closes on this line.
@(private = "file")
md_html_comment_end :: proc(s: string, i: int) -> (end: int, ok: bool) {
	if !strings.has_prefix(s[i:], "<!--") {return}
	k := strings.index(s[i + 4:], "-->")
	if k < 0 {return}
	return i + 4 + k + 3, true
}

// `<scheme:...>` starting at s[i] (CommonMark's autolink): the URL and the byte
// after the `>`. Obsidian draws it as the bare URL, linked.
@(private = "file")
md_autolink :: proc(s: string, i: int) -> (url: string, end: int, ok: bool) {
	k := base.find_byte(s[i + 1:], '>')
	if k <= 0 {return}
	u := s[i + 1:i + 1 + k]
	if strings.index_any(u, " <\t\n") >= 0 {return}
	c := base.find_byte(u, ':')
	if c < 2 {return}
	for ch in u[:c] {
		if !(ch >= 'a' && ch <= 'z' || ch >= 'A' && ch <= 'Z' || ch >= '0' && ch <= '9' || ch == '+' || ch == '.' || ch == '-') {return}
	}
	return u, i + 1 + k + 1, true
}

// An HTML tag starting at s[i]: `<name ...>`, `</name>` or `<name/>`. The name is
// lowercased into the temp allocator. Anything that is not tag-shaped (`a < b`) is
// not a tag.
md_html_tag :: proc(s: string, i: int) -> (name: string, closing: bool, end: int, ok: bool) {
	j := i + 1
	if j < len(s) && s[j] == '/' {closing = true;j += 1}
	ns := j
	for j < len(s) && (s[j] >= 'a' && s[j] <= 'z' || s[j] >= 'A' && s[j] <= 'Z' || (j > ns && s[j] >= '0' && s[j] <= '9')) {j += 1}
	if j == ns {return}
	if j < len(s) && !(s[j] == '>' || s[j] == ' ' || s[j] == '/' || s[j] == '\t') {return}
	k := base.find_byte(s[j:], '>')
	if k < 0 || base.find_byte(s[j:j + k], '\n') >= 0 {return}
	return strings.to_lower(s[ns:j], context.temp_allocator), closing, j + k + 1, true
}

// The whitelist (P8): `b i em strong code br kbd sub sup mark u s del`. Applies the
// tag to the inline state and answers true; anything else is false (muted source).
@(private = "file")
md_html_toggle :: proc(name: string, closing: bool, bold, ital, strike: ^bool, hs: ^Md_Run, sb: ^strings.Builder, out: ^[dynamic]Md_Run) -> bool {
	on := !closing
	flush_now :: proc(out: ^[dynamic]Md_Run, sb: ^strings.Builder, bold, ital, strike: bool, hs: Md_Run) {
		if strings.builder_len(sb^) == 0 {return}
		r := hs
		r.text = strings.clone(strings.to_string(sb^), context.temp_allocator)
		r.bold, r.ital, r.strike = bold, ital, strike
		append(out, r)
		strings.builder_reset(sb)
	}
	switch name {
	case "br":
		strings.write_byte(sb, '\n')
		return true
	case "b", "strong", "i", "em", "s", "del", "u", "mark", "kbd", "sub", "sup":
	case:
		return false
	}
	flush_now(out, sb, bold^, ital^, strike^, hs^)
	switch name {
	case "b", "strong":
		bold^ = on
	case "i", "em":
		ital^ = on
	case "s", "del":
		strike^ = on
	case "u":
		hs.under = on
	case "mark":
		hs.mark = on
	case "kbd":
		hs.kbd = on
	case "sub":
		hs.sub = on
	case "sup":
		hs.hsup = on
	}
	return true
}

// The closing `$` of inline math opened just before s[from], or -1. Obsidian's
// rule: the closer has no space before it and no digit after it.
@(private = "file")
md_math_close :: proc(s: string, from: int) -> int {
	j := from
	for j < len(s) {
		k := base.find_byte(s[j:], '$')
		if k < 0 {return -1}
		at := j + k
		if s[at - 1] == '\\' {j = at + 1;continue}
		if s[at - 1] != ' ' && at > from && !(at + 1 < len(s) && s[at + 1] >= '0' && s[at + 1] <= '9') {return at}
		j = at + 1
	}
	return -1
}

// A URL with a scheme -- Obsidian's `.external-link`, the links that carry its
// external-link icon. A path or a relative link is not one.
md_url_external :: proc(url: string) -> bool {
	c := strings.index(url, "://")
	if c > 1 {return true}
	return strings.has_prefix(url, "mailto:")
}

// The lexer for a fence's info string, or nil when the tag names nothing known.
//
// Resolved through file_type_for_ext and FILE_TYPES, so the fence and the file
// extension share ONE table: adding a lexer for `.rs` makes
// ```rust work for free, and the two can never disagree.
@(optimization_mode = "favor_size")
md_fence_lexer :: proc(fence_line: string) -> Lexer_Proc {
	tag := strings.trim_space(strings.trim_left(strings.trim_left(fence_line, "`"), "~"))
	if tag == "" {return nil}
	// Only the first word: ```js title="x" is a real thing people write.
	if sp := base.find_byte(tag, ' '); sp > 0 {tag = tag[:sp]}
	// A language definition's `fence` names first (```python, ```dockerfile, a
	// user's own): same producer as the file rows, so a fence and a file agree.
	if lx := langs_fence_lexer(tag); lx != nil {return lx}
	// A handful of names that are not their own extension. Everything else is
	// tried as one directly, which covers c, cs, cpp, json, xml, yaml, toml, ini,
	// sh, bat, md and any lexer added later.
	switch strings.to_lower(tag, context.temp_allocator) {
	case "javascript":
		tag = "js"
	case "typescript":
		tag = "ts"
	case "rust":
		tag = "rs"
	case "golang":
		tag = "go"
	case "batch":
		tag = "bat"
	case "shell", "console", "bash", "zsh":
		tag = "sh"
	// POWERSHELL, and it is the one that mattered most in practice: EXT_LEXERS has
	// carried a real PowerShell lexer at .ps1 (lex_shell_ps1_adapt, stateful, `#>`
	// resync) the whole time, and with no alias here every ```powershell fence
	// resolved nothing -- so it got neither the mono face nor the colors that were
	// already implemented and already tested. Most of the owner's deploy notes are
	// PowerShell, which is why his screenshots of our preview looked worst exactly
	// where ours should have looked best.
	case "powershell", "pwsh", "posh":
		tag = "ps1"
	case "yml":
		tag = "yaml"
	case "csharp", "c#":
		tag = "cs"
	case "c++":
		tag = "cpp"
	}
	t, ok := file_type_for_ext(strings.concatenate({".", tag}, context.temp_allocator))
	if !ok {return nil}
	return FILE_TYPES[t].lexer
}

// A task list item: `- [ ] thing` or `- [x] thing`. Returns the text after the
// box, and whether it is ticked. GFM, and the one list variant whose absence is
// noticed immediately because a checklist renders as literal brackets.
md_task :: proc(content: string) -> (rest: string, done, is_task: bool) {
	if len(content) < 3 || content[0] != '[' || content[2] != ']' {return content, false, false}
	switch content[1] {
	case ' ':
		done = false
	case 'x', 'X':
		done = true
	case:
		return content, false, false
	}
	rest = content[3:]
	if len(rest) > 0 && rest[0] == ' ' {rest = rest[1:]}
	return rest, done, true
}

// The most steps md_tick_quads will emit per diagonal; the buffer a caller
// needs is twice this, since the X has two of them.
MD_TICK_STEPS :: 32

// The tick inside a ticked task checkbox, as geometry, CENTERED on the box.
//
// Two things were wrong with drawing it as `text_draw(.., "x", bx + bs*0.28,
// y, ..)`. The one the owner saw -- "the X is at the bottom right of the box, not
// in the center" -- is that a glyph's ink box is not its layout box: that x is
// a pen origin and that y is a BASELINE, so an "x" placed from the box's
// ORIGIN lands wherever the face's advance and x-height happen to put its ink,
// which for Cascadia Mono at a box of 1.4 cells is low and to the right. The
// second is the reason caption_btn's `.Close` case (ui_tabs.odin) already
// draws its X as a stepped stack of quads: batch 12 moved the chrome onto
// Cascadia Mono, so a glyph is one font substitution away from being a box.
//
// Centering is on the box's CENTER, not its origin: the returned quads' union
// bounding box is exactly [cx-arm/2, cx+arm/2] x [cy-arm/2, cy+arm/2] by
// construction (each diagonal's f runs 0 ..= arm-st, and a step is st wide),
// which is what the mdtest assertion checks.
//
// Returns the quads rather than drawing them so that assertion needs no device
// -- the md_row_fits precedent.
md_tick_quads :: proc(bx, by, bs: f32, col: [4]f32, out: []plat.Quad) -> (n: int) {
	st := max(1, hairline())
	// Half the box, so the tick clears the border on every side instead of
	// touching it. Clamped to bs itself: at a small
	// enough box (bs < 4*st) the unclamped `bs*0.5` still loses to `st*2`, so arm
	// could exceed bs and the origin went negative -- the tick escaped the box it
	// is supposed to sit inside.
	arm := min(bs, max(st * 2, bs * 0.5))

	// A CHECK, not an X. The UI design 9.2 item 9 and the design's mockup both show an
	// accent-FILLED box with a dark tick; this drew an accent-outlined box with an
	// X in it, which reads as "rejected" rather than "done".
	//
	// Still quads rather than a glyph, for the reason the X was: batch 12 moved the
	// chrome onto one font, so a glyph is one substitution away from being a box.
	//
	// The bounding box is EXACTLY w x h by construction -- the first stroke starts
	// at the left edge, the second ends at the right, the vertex touches the bottom
	// and the second stroke's end touches the top -- and that box is centered in the
	// checkbox. That is what keeps mdtest's 0.05px centering assertion meaningful: a
	// check leans, so its ink is not symmetric, but the SPAN it occupies still is,
	// and centering the span is the claim that assertion was making about the X.
	w := arm
	h := max(st, arm * 0.72)
	x0 := bx + (bs - w) * 0.5
	y0 := by + (bs - h) * 0.5
	// The USABLE span is (w - st, h - st), not (w, h): every quad is st square
	// and drawn from its origin, so an endpoint at w would put ink at w + st and
	// the tick would escape the box. Caught by mdtest's degenerate case (bs <
	// 4*st), where h - st is small enough that a fraction of h overshoots it --
	// the same class as Finding 5, which is why that case is in the suite.
	uw := max(0, w - st)
	uh := max(0, h - st)
	vx := x0 + uw * 0.38 // where the short stroke meets the long one

	seg :: proc(ax, ay, bx2, by2, st: f32, col: [4]f32, out: []plat.Quad, n: ^int) {
		dx, dy := bx2 - ax, by2 - ay
		span := max(abs(dx), abs(dy))
		// `+2` for the same reason the diagonals used it: strictly more steps than
		// span/st requires, so consecutive st-sized squares overlap or touch and
		// never leave a gap along the stroke. Endpoints stay exact at any count.
		steps := clamp(int(span / st) + 2, 2, MD_TICK_STEPS)
		for i in 0 ..< steps {
			if n^ >= len(out) {return}
			f := f32(i) / f32(steps - 1)
			out[n^] = {pos = {ax + dx * f, ay + dy * f}, size = {st, st}, color = col}
			n^ += 1
		}
	}
	seg(x0, y0 + uh * 0.42, vx, y0 + uh, st, col, out, &n)
	seg(vx, y0 + uh, x0 + uw, y0, st, col, out, &n)
	return
}

// YAML front matter: a `---` fence on line 1, closed by `---` or `...`. Returns
// the byte offset just past the closing fence, and how many lines sit BETWEEN
// the two fences; `end` is 0 when the document does not open with one. Bounded
// by a line budget so a file whose first line happens to be `---` cannot make
// this scan to EOF looking for a close that is not there.
//
// `inner` counts the lines md_fm_layout reads properties from.
MD_FM_MAX_LINES :: 64

md_front_matter_end :: proc(doc: ^Document) -> (end: int, inner: int) {
	if doc == nil || doc.pt.length < 4 {return 0, 0}
	// RENDER_LINE_CAP, not a smaller local cap: this
	// scan and markdown_draw's own closing-fence check (`buf: [RENDER_LINE_CAP]u8`
	// there) must agree on what a line's TEXT is, or a line that trims to `---`
	// within a shorter buffer but not in full is a fence to one and a plain row
	// to the other -- the card and the draw's row-advance would then size
	// themselves from different inputs and disagree. md_line_at already bounds
	// the line's END at RENDER_LINE_CAP regardless of `buf`'s size; only the
	// returned TEXT was truncated shorter here, which is what this fixes.
	buf: [RENDER_LINE_CAP]u8
	line, e0, _ := md_line_at(doc, 0, buf[:])
	if strings.trim_space(line) != "---" {return 0, 0}
	p := e0 + 1
	for _ in 0 ..< MD_FM_MAX_LINES {
		if p >= doc.pt.length {return 0, 0} // never closed: not front matter
		l2, e2, _ := md_line_at(doc, p, buf[:])
		t := strings.trim_space(l2)
		if t == "---" || t == "..." {return min(e2 + 1, doc.pt.length), inner}
		inner += 1
		p = e2 + 1
	}
	return 0, 0
}

// --- the properties panel (P7) ----------------------------------------------------
//
// YAML front matter renders as Obsidian's properties panel: a muted "Properties"
// heading, then one row per key -- the key muted on the left, its value at a fixed
// column on the right. A string, number, boolean or date is its text; a list is a
// row of pills (a `tags` list in the #tag pill, anything else outlined, as
// Obsidian's multi-select draws it). No type icons (P7) and no "Add property"
// button: the preview is a reading view, and a control that does nothing is worse
// than none. The `---` lines are not drawn (owner, 2026-12-10: "forget the hyphen
// thing, just make it look like Obsidian").
//
// It is SHAPED TEXT like every other block, which is what makes it selectable and
// copyable: the rows are md_layout_build's spans, md_fm_layout places them, and the
// draw, the hit-test, the selection and the copy all read that one Shaped. It used
// to be a card painted with plat.text_draw, which had no glyphs to press on.
//
// Geometry is Obsidian's at 16 px (tools/obsidian-ref/ref/*/properties*.json),
// scaled with S: the panel sits 4 px left of the column (its negative margin), pads
// 8 px top and bottom, puts the heading's text at 11.1 and the first row at 43.3,
// and stacks 29 px rows 3 px apart, each a 21 px line inside 4 px of padding, with
// the value text at x 148 of the column. 32 px below it before the next block.

// Pure: the properties in the lines BETWEEN the fences, in order. Not a YAML parser
// -- what Obsidian's panel shows for the shapes front matter takes in practice:
// `key: value`, `key: [a, b]`, `key:` followed by `- item` lines, quoted scalars
// and `#` comments. A line it does not understand (a nested mapping, a block
// scalar's body) is not a row.
Md_Fm_Prop :: struct {
	key:  string,
	vals: [dynamic]string,
	list: bool, // a sequence (inline or block): pills, not text
	tags: bool, // `tags` / `tag`: the #tag pill
}

md_fm_parse :: proc(lines: []string, allocator := context.temp_allocator) -> []Md_Fm_Prop {
	out := make([dynamic]Md_Fm_Prop, 0, len(lines), allocator)
	for raw in lines {
		l := strings.trim_right(raw, " \t\r")
		t := strings.trim_left(l, " \t")
		if len(t) == 0 || t[0] == '#' {continue}
		if t == "-" || (len(t) >= 2 && t[0] == '-' && (t[1] == ' ' || t[1] == '\t')) {
			// A block sequence item: the last key's, unless that key already has a
			// scalar (then this is not YAML Obsidian would show as a list either).
			if len(out) == 0 {continue}
			p := &out[len(out) - 1]
			if !p.list && len(p.vals) > 0 {continue}
			p.list = true
			if v := md_fm_scalar(strings.trim_space(t[1:]), allocator); len(v) > 0 {append(&p.vals, v)}
			continue
		}
		if l[0] == ' ' || l[0] == '\t' {continue} // a nested mapping's line
		k := -1
		for i in 0 ..< len(t) {
			if t[i] == ':' && (i + 1 == len(t) || t[i + 1] == ' ' || t[i + 1] == '\t') {k = i;break}
		}
		if k <= 0 {continue}
		p := Md_Fm_Prop{key = md_fm_scalar(strings.trim_space(t[:k]), allocator)}
		p.vals = make([dynamic]string, 0, 2, allocator)
		p.tags = p.key == "tags" || p.key == "tag"
		v := strings.trim_space(t[k + 1:])
		if len(v) >= 2 && v[0] == '[' && v[len(v) - 1] == ']' {
			p.list = true
			for item in strings.split(v[1:len(v) - 1], ",", allocator) {
				if s := md_fm_scalar(strings.trim_space(item), allocator); len(s) > 0 {append(&p.vals, s)}
			}
		} else if len(v) > 0 {
			s := md_fm_scalar(v, allocator)
			if p.tags {
				// A tags STRING is still tags: Obsidian splits it on commas and spaces.
				p.list = true
				sp, _ := strings.replace_all(s, ",", " ", allocator)
				for f in strings.fields(sp, allocator) {append(&p.vals, f)}
			} else if len(s) > 0 {
				append(&p.vals, s)
			}
		}
		if p.tags {
			for &s in p.vals {s = strings.trim_left(s, "#")}
		}
		append(&out, p)
	}
	return out[:]
}

// One YAML scalar as the panel shows it: quotes removed (`''` inside single quotes
// is one quote, `\"` inside double quotes is one), a trailing ` # comment` dropped
// from a plain scalar.
@(private = "file")
md_fm_scalar :: proc(v: string, allocator := context.temp_allocator) -> string {
	if len(v) >= 2 && v[0] == '\'' && v[len(v) - 1] == '\'' {
		s, _ := strings.replace_all(v[1:len(v) - 1], "''", "'", allocator)
		return s
	}
	if len(v) >= 2 && v[0] == '"' && v[len(v) - 1] == '"' {
		s, _ := strings.replace_all(v[1:len(v) - 1], "\\\"", "\"", allocator)
		return s
	}
	if i := strings.index(v, " #"); i >= 0 {return strings.trim_right(v[:i], " \t")}
	return v
}

// The panel's geometry at S, from Obsidian's 16 px numbers. One producer: the
// layout reads it, and so does mdtest.
Md_Fm_Geom :: struct {
	out:      f32, // the panel's left edge, this far left of the column
	head_top: f32, // the heading's text box, from the panel's top
	head_h:   f32,
	rows_top: f32, // the first row's top
	row_pad:  f32, // above and below a row's text lines
	row_line: f32, // one text line of a row
	row_gap:  f32, // between two rows
	pad_b:    f32, // below the last row
	key_x:    f32, // the key's text, from the panel's left edge
	key_w:    f32,
	val_x:    f32, // the value's text, from the panel's left edge
	pill_gap: f32, // between two pills
	below:    f32, // the panel's margin-bottom
}

md_fm_geom :: proc(m: ^Md_Metrics) -> Md_Fm_Geom {
	f := m.s / 16
	return {
		out = 4 * f,
		head_top = 11.1 * f,
		head_h = 19.2 * f,
		rows_top = 43.3 * f,
		row_pad = 4 * f,
		row_line = 21 * f,
		row_gap = 3 * f,
		pad_b = 8 * f,
		key_x = 4 * f, // the column's own edge: under the heading, since there is no icon (P7)
		key_w = 132 * f,
		val_x = 152 * f, // x 148 of the column
		pill_gap = 6 * f,
		below = 32 * f,
	}
}

// A list item's outlined pill: 18.2 px at 16, centered on its 21 px line.
md_fm_pill_h :: proc(m: ^Md_Metrics) -> f32 {return 18.2 * m.s / 16}

// Lay the panel out into `e`: spans, the Shaped every consumer reads, its boxes and
// its height. Front matter with nothing to show (`---` over `---`, or only comments)
// becomes a zero-height .Blank, as Obsidian draws nothing for it.
@(private = "file")
md_fm_layout :: proc(e: ^Md_Layout, gfx: ^plat.Gfx, t: ^plat.Text, doc: ^Document, m: ^Md_Metrics, measure: f32, fm_end: int) {
	lines := make([dynamic]string, 0, 8, context.temp_allocator)
	buf: [RENDER_LINE_CAP]u8
	_, e0, _ := md_line_at(doc, 0, buf[:])
	for p := e0 + 1; p < fm_end; {
		l, le, _ := md_line_at(doc, p, buf[:])
		if le + 1 >= fm_end {break} // the closing fence
		append(&lines, strings.clone(l, context.temp_allocator))
		p = le + 1
	}
	props := md_fm_parse(lines[:])
	if len(props) == 0 {
		e.cls = Md_Class{kind = .Blank}
		return
	}
	g := md_fm_geom(m)
	e.indent = -g.out
	e.wrap_w = measure - g.out // so the panel is the column's width, moved left
	e.below = g.below

	px := md_scale(m.s, 0.875) // Obsidian's --metadata-label/input-font-size, 14 at 16
	pad := md_tag_pad(m)
	spadv := plat.text_advance(gfx, t, ' ', px, .Body)
	sb := strings.builder_make(context.temp_allocator)
	draft := make([dynamic]Md_Draft_Span, 0, 16, context.temp_allocator)
	add :: proc(sb: ^strings.Builder, draft: ^[dynamic]Md_Draft_Span, s: string, d: Md_Draft_Span) {
		v := d
		v.off, v.len = strings.builder_len(sb^), len(s)
		strings.write_string(sb, s)
		append(draft, v)
	}
	after := make([dynamic]string, 0, 16, context.temp_allocator) // Md_Span.after, by span
	// The heading: drawn, not document text (.Label, as P10's labels are).
	add(&sb, &draft, "Properties", {style = {.Label}, color = g_theme[.Md_Secondary], px = m.s, set = plat.text_styled_set(t, .Body, .Bold)})
	append(&after, "")
	Row :: struct {
		lo, hi: int, // its spans: the key at lo, the value's after it
	}
	rows := make([dynamic]Row, 0, len(props), context.temp_allocator)
	for p in props {
		r := Row{lo = len(draft)}
		add(&sb, &draft, p.key, {color = g_theme[.Md_Secondary], px = px, set = .Body})
		append(&after, "\t")
		for v, i in p.vals {
			if !p.list {
				add(&sb, &draft, v, {color = g_theme[.Md_Text], px = px, set = .Body})
				append(&after, "")
				continue
			}
			if i > 0 {
				// A space between two pills, so a long list wraps between them. Not
				// copied (the pill before it carries the ", ").
				add(&sb, &draft, " ", {style = {.Label}, px = px, set = .Body})
				append(&after, "")
			}
			d := Md_Draft_Span{px = px, set = .Body, pad_l = pad, pad_r = pad + max(0, g.pill_gap - spadv)}
			if p.tags {
				d.style, d.color = {.Tag}, g_theme[.Link] // the #tag pill (md_cont_span)
			} else {
				d.style, d.color = {.Pill}, g_theme[.Md_Text]
			}
			add(&sb, &draft, v, d)
			append(&after, ", " if i + 1 < len(p.vals) else "")
		}
		r.hi = len(draft)
		// The row ends on a newline -- after its last COPIED span: the key, when the
		// value is empty.
		last := r.hi - 1
		for last > r.lo && (.Label in draft[last].style) {last -= 1}
		after[last] = "\n"
		append(&rows, r)
	}

	e.store = strings.clone(strings.to_string(sb))
	e.shape = make([]plat.Shape_Span, len(draft))
	e.spans = make([]Md_Span, len(draft))
	for d, i in draft {
		e.shape[i] = {text = e.store[d.off:d.off + d.len], px = d.px, set = d.set, pad_l = d.pad_l, pad_r = d.pad_r}
		e.spans[i] = {style = d.style, color = d.color, after = after[i]}
	}

	// Shape the heading and each row on their own, then stack them into the ONE
	// Shaped the block owns -- a row's key and value as two columns
	// (plat.shape_columns, the table row's breaker), so a long value wraps in the
	// value column and the row grows with it.
	Part :: struct {
		sh:   plat.Shaped,
		base: int, // the part's first span in e.shape
		top:  f32, // its top, from the panel's top
	}
	parts := make([dynamic]Part, 0, len(rows) + 1, context.temp_allocator)
	hs := plat.shape_spans(gfx, t, e.shape[0:1], max(1, measure), g.head_h, context.temp_allocator, true)
	head_x := g.out // the heading's text is at the column's edge
	for &gl in hs.glyphs {gl.x += head_x}
	for &lb in hs.line_boxes {lb.width += head_x}
	append(&parts, Part{sh = hs, base = 0, top = g.head_top})
	y := g.rows_top
	val_w := max(1, measure - g.val_x - g.pad_b)
	for r, ri in rows {
		cols: [2]plat.Shape_Column
		nc := 1
		cols[0] = {spans = e.shape[r.lo:r.lo + 1], x = g.key_x, w = g.key_w}
		if r.hi > r.lo + 1 {
			cols[1] = {spans = e.shape[r.lo + 1:r.hi], x = g.val_x, w = val_w}
			nc = 2
		}
		rs := plat.shape_columns(gfx, t, cols[:nc], g.row_line, context.temp_allocator, true)
		append(&parts, Part{sh = rs, base = r.lo, top = y + g.row_pad})
		y += rs.height + 2 * g.row_pad
		if ri + 1 < len(rows) {y += g.row_gap}
	}

	ng, nl := 0, 0
	for pt in parts {ng += len(pt.sh.glyphs);nl += len(pt.sh.line_boxes)}
	gls := make([]plat.Shaped_Glyph, ng)
	lbs := make([]plat.Shaped_Line, nl)
	gi, li := 0, 0
	for pt in parts {
		for g2 in pt.sh.glyphs {
			v := g2
			v.y += pt.top
			v.line += i32(li)
			v.span += i32(pt.base)
			gls[gi] = v
			gi += 1
		}
		for lb in pt.sh.line_boxes {
			v := lb
			v.top += pt.top
			v.y += pt.top
			lbs[li] = v
			li += 1
		}
		e.sh.width = max(e.sh.width, pt.sh.width)
	}
	e.sh.glyphs, e.sh.line_boxes, e.sh.lines = gls, lbs, nl
	e.sh.line_h = g.row_line
	if len(parts) > 1 {e.sh.ascent, e.sh.descent = parts[1].sh.ascent, parts[1].sh.descent}
	e.sh.height = y + g.pad_b
	e.boxes = md_span_boxes(gfx, t, &e.sh, e.shape, context.allocator)
	e.h = e.sh.height
}

// Lerp a color toward the page background, for muting a completed task item.
//
// A TRANSFORM applied per run, not a base color substituted for the whole
// line. The bug it replaces: task_col was set to Text_Muted and handed to
// md_draw_inline as `base_col`, but every run that carries its own role --
// code, links, emphasis, bold -- resolves that role and ignores the base
// entirely. So the prose muted and nothing else did, which is exactly what
// the owner reported: "the base color text gets muted but the theme colors don't,
// maybe we just add a filter over all colors dropping them the same percent".
// This is that filter.
//
// Alpha is carried through untouched: muting is a tone change, and folding it
// into alpha would make a done item composite differently over the find-match
// wash than a live one.
md_mute :: proc(c: [4]f32, k: f32) -> [4]f32 {
	bg := g_theme[.Bg_Base]
	return {c.r + k * (bg.r - c.r), c.g + k * (bg.g - c.g), c.b + k * (bg.b - c.b), c.a}
}

// PLACEHOLDER -- the owner, on this batch: "I don't know about the colour shades...
// just put in a placeholder that would be close to the final anyways." Tune it
// on the next live pass.
//
// Not a guess, though. Muting is a lerp toward Bg_Base, so solving
// mute(Text_Primary) == Text_Muted per channel asks "what k reproduces the
// muted tier this theme already ships?" Against theme.odin's actual values
// that is 0.280/0.299/0.315 in Dark (mean 0.298) and 0.244/0.217/0.199 in
// Light (mean 0.220) -- the two themes disagree, so one constant cannot hit
// both, and 0.26 sits between them. Worst per-channel miss is 0.033 in Dark
// and 0.047 in Light (Light's blue, whose two tiers are furthest apart), which
// is why mdtest's bound below is 0.05 rather than the 0.02 the task brief
// assumed. The point of the derivation is that 0.26 lands on a tier the owner
// already accepts rather than being picked by eye.
MD_DONE_MUTE :: f32(0.26)

// The prose base color and mute fraction for a task item's inline content,
// given whether it is done. Pulled out of markdown_draw's task branch (which
// used to set both as two inline assignments) so mdtest can ask "what color
// does a done item's prose actually get" by calling the EXACT procedure the
// draw calls, with the exact argument the draw passes -- not a copy of the
// logic and not a hand-picked MD_DONE_MUTE disconnected from the call site.
// A 2026-07 review found the old shape blind to precisely this: sabotaging the
// call site alone (`task_mute = 0`) left every mdtest assertion green, because
// the test only ever drove md_run_color directly.
//
// The base is ALWAYS Text_Primary, done or not: md_run_color's own mute step
// (not a pre-muted base) is what drops a done item's prose to the muted tier.
// Passing Text_Muted here would drop it TWICE -- once by starting from an
// already-muted base, once more by lerping that base toward the page: mute(Text_Muted, 0.26) measures 3.58:1 against Bg_Base in
// Dark and 3.28:1 in Light, both under the 4.5:1 every text role in theme.odin
// is annotated against, versus mute(Text_Primary, 0.26) at ~5.4:1 / ~6.0:1 --
// which is Text_Muted's OWN contrast, restored rather than halved again.
@(private = "file")
md_task_prose_style :: proc(done: bool) -> (col: [4]f32, mute: f32) {
	if !done {return g_theme[.Md_Text], 0}
	// Md_Done is the base now (6dt): Dark and Light derive it as exactly
	// md_mute(Text_Primary, MD_DONE_MUTE), and md_run_color mutes only a run
	// that took a role of its own, so the plain prose is muted ONCE, as before.
	return g_theme[.Md_Done], MD_DONE_MUTE
}

// One inline run's color: its role, then the done-item mute.
//
// Split out of md_draw_inline so mdtest can assert the thing that actually
// broke -- that a THEMED run mutes, not just the base-colored prose -- without
// a device. Asserting md_mute alone would prove nothing: "the lerp moves a
// color toward the background" is a property of any lerp, and the pre-fix code
// would satisfy it too.
@(private = "file")
md_run_color :: proc(run: Md_Run, base_col: [4]f32, mute: f32) -> [4]f32 {
	col := base_col
	if run.code {col = g_theme[.Md_Code]}
	if run.ital {col = g_theme[.Md_Italic]}
	if run.link {col = g_theme[.Link]}
	if run.bold && !run.code && !run.link {col = g_theme[.Md_Bold]}
	// Struck text drops to muted as well as getting its line. The UI design 18's
	// "never color alone" runs both ways: the LINE is the primary cue, so a
	// reader who cannot see the tone still gets it, and the tone stops struck
	// text competing with live text for attention.
	if run.strike {col = g_theme[.Md_Strike]}
	// <kbd> and an inline $math$ chip draw in the code color; a tag outside the
	// inline-HTML whitelist is muted source (P8).
	if run.kbd || run.math {col = g_theme[.Md_Code]}
	if run.html_src {col = g_theme[.Md_Muted]}
	// Only a run that took a role of its own is muted: the base is already the
	// done color (md_task_prose_style returns Md_Done), and muting it again is
	// Finding 1's double mute.
	own := run.code || run.ital || run.link || run.bold || run.strike
	// Emphasis inside a done item is the done color itself: Obsidian's
	// --checklist-done-color covers `strong`, `em` and `del` there (task-in-quote
	// reference: 179 on bold and struck runs under Obsidian Dark), so only code
	// and links keep a role of their own to mute.
	if mute > 0 && !run.code && !run.link {return base_col}
	if mute > 0 && own {col = md_mute(col, mute)}
	return col
}

// Every NON-text color the preview draws, resolved from the theme in one place
// (6dt). md_block_draw paints from it and md_dump_nodes reports from it, so the
// color the comparer checks against Obsidian is the color on screen: change a
// role's value and both move; route a draw to another role and this is the line
// that changes. Each field names the Obsidian variable it is matched to under
// the Obsidian themes.
Md_Palette :: struct {
	code_bg:     [4]f32, // --code-background (inline code and code blocks)
	rule:        [4]f32, // --hr-color
	table_rule:  [4]f32, // --table-border-color
	table_head:  [4]f32, // --table-header-background
	table_zebra: [4]f32, // --table-row-alt-background
	quote_bar:   [4]f32, // --blockquote-border-color
	marker:      [4]f32, // --list-marker-color (bullets and numbers)
	box_border:  [4]f32, // --checkbox-border-color
	box_fill:    [4]f32, // --checkbox-color
	box_tick:    [4]f32, // --checkbox-marker-color
	// Batch 2's containers and Obsidian syntax.
	guide:       [4]f32, // --indentation-guide-color (list indent guides)
	mark_bg:     [4]f32, // --text-highlight-bg (==highlight==)
	tag_bg:      [4]f32, // --tag-background (#tag pill)
	callout:     [Color_Role][4]f32, // --callout-* by family: index with MD_CALLOUT_ROLE
	link_icon:   [4]f32, // the external-link icon
}

md_palette :: proc() -> Md_Palette {
	return {
		code_bg     = g_theme[.Md_Code_Bg],
		rule        = g_theme[.Md_Rule],
		table_rule  = g_theme[.Md_Rule],
		table_head  = g_theme[.Md_Table_Head],
		table_zebra = g_theme[.Md_Table_Zebra],
		quote_bar   = g_theme[.Md_Accent],
		marker      = g_theme[.Md_Muted],
		box_border  = g_theme[.Md_Muted],
		box_fill    = g_theme[.Md_Accent],
		box_tick    = g_theme[.Bg_Base],
		guide       = g_theme[.Md_Rule],
		mark_bg     = g_theme[.Md_Mark],
		tag_bg      = g_theme[.Md_Accent_Wash],
		callout     = g_theme,
		link_icon   = g_theme[.Md_Link_Icon],
	}
}

// Does something whose TOP edge is `ytop` and whose extent is `h` fit entirely
// above `ybot`?
//
// One expression, and its own procedure so a test can drive it without a
// device. It replaces md_row_fits, which asked the same question about a
// BASELINE (`y - px + row_h <= ybot`); the preview no longer walks baselines,
// so the -px correction that turned a baseline into a row top has nothing left
// to correct. The property it exists to protect is unchanged and is the reason
// it is a named procedure at all: there is no scissor rect in this renderer
// (clipping is the cover strip main.odin paints afterwards), so the only way
// GLYPHS are not cut through the middle is for them not to be ADMITTED.
//
// 2026-07-29, the owner's report: this used to be asked once per BLOCK, with `h` the
// block's own height, and the admit site refused the whole block. That is right
// for a heading -- one line, fits or does not -- and wrong for a paragraph,
// which since batch 17 is an arbitrary number of shaped lines: a pane with room
// for four of a paragraph's five lines showed a heading and then 200px of blank.
// So the question is now asked once per LINE, `h` is md_line_bottom's answer,
// and md_block_admit is the only place that asks it. A single-line block, and
// every kind the shaper did not place, reduces to exactly the old call (see
// md_block_lines), which is why no other kind's behavior moved.
md_block_fits :: #force_inline proc(ytop, h, ybot: f32) -> bool {
	return ytop + h <= ybot
}

// Is this kind's height a stack of independently admissible SHAPED lines?
//
// False for everything the shaper did not place: a rule and a fence's open/close
// padding strip are one indivisible band. A Blank block has no height at all.
// (.Front_Matter moved to the shaped side 2026-12-10: the properties panel is
// shaped rows, md_fm_layout.) Those kinds keep
// whole-block admission, and md_block_lines returning 1 for them is what makes
// that literally the same test they had before.
//
// .Table MOVED HERE 2026-07-29, and this is the pairing the guard in md_block_draw
// exists for: a table row's cells are now shaped (plat.shape_columns), so a row is
// a stack of visual lines exactly as a paragraph is and it reaches shaped_draw the
// same way. Leaving it on the indivisible side would have made md_block_lines
// return 1 for a three-line row and shaped_draw would have emitted only the first
// line -- a wrapped table silently rendering one line per row, with mdtabletest
// (cell arithmetic only) still green. The guard turns that into a panic.
@(private = "file")
md_kind_lines :: #force_inline proc(k: Md_Kind) -> bool {
	switch k {
	case .Para, .Heading, .Quote, .List, .Fence_Body, .Table, .Front_Matter:
		return true
	case .Blank, .Rule, .Fence_Open, .Fence_Close:
		return false
	}
	return false
}

// How many independently admissible lines a block has. Never zero: a kind the
// shaper did not place is ONE line whose bottom is the block's own height, so
// md_block_admit degenerates to a single md_block_fits call for it.
@(private = "file")
md_block_lines :: #force_inline proc(lay: ^Md_Layout) -> int {
	if lay == nil || !md_kind_lines(lay.cls.kind) {return 1}
	return max(1, len(lay.sh.line_boxes))
}

// The bottom edge of visual line `l`, as an offset from the block's own top.
//
// THE last line's bottom is the block's `h`, not its line box's -- a block's
// trailing decoration lives in the gap between the two (an h1/h2 rule is inside
// Md_Layout.h, added after the shaper's height). Reading the line box there
// would admit a last line whose rule then paints one row below what the admit
// test budgeted for, which on the pane's last block is a hairline on the status
// bar: the exact shape of item 6 of the 2026-07-29 regressions. It also keeps
// `whole` and `md_block_fits(y, lay.h, ybot)` the same predicate, so a
// single-line heading is admitted on precisely the terms it was before.
@(private = "file")
md_line_bottom :: #force_inline proc(lay: ^Md_Layout, l: int) -> f32 {
	if lay == nil {return 0}
	if l >= md_block_lines(lay) - 1 {return lay.h}
	return lay.sh.line_boxes[l].top + lay.sh.line_boxes[l].h
}

// Where line `l`'s INK ends, which under CSS leading (shape_spans' css_leading,
// 6dr) can be below its box: an h1 at line-height 1.2 has Segoe UI's 1.33 em of
// ink in a 1.2 em box, half the excess hanging out of each side, exactly as a
// browser draws it. The admit test reads THIS, so a block whose descenders would
// cross ybot is refused rather than painted onto whatever is below the pane.
// Placement still reads md_line_bottom: the box is what the next block stacks on.
@(private = "file")
md_line_ink_bottom :: #force_inline proc(lay: ^Md_Layout, l: int) -> f32 {
	b := md_line_bottom(lay, l)
	if lay == nil || !md_kind_lines(lay.cls.kind) || l >= len(lay.sh.line_boxes) {return b}
	lb := lay.sh.line_boxes[l]
	return max(b, lb.y + lb.descent)
}

// How much of one block a pane admits.
//
// `lines` is how many of its visual lines were admitted (0 == none: the block is
// refused), `h` the height those lines occupy from the block's top, and `whole`
// says the block has nothing left to reveal -- which is what lets the pass
// advance past it and continue to the next.
//
// File-private on purpose: the only producer is md_block_admit and the only route
// to it is md_place_next, so a value of this type outside this file would mean a
// second answer to "what is on screen" existed.
@(private = "file")
Md_Admit :: struct {
	lines: int,
	h:     f32,
	whole: bool,
}

// THE per-line admit rule, and its only expression.
//
// One producer, because a per-line draw with a per-block hit-test is the project rules
// "a correct function fed the wrong input" by construction -- the project notes counts
// sixteen instances of that shape. md_place_next is the only caller, and
// md_pass's draw and md_block_at_y's click map both consume md_place_next, so
// the ink and the click cannot be answering two different questions.
//
// `forced` is the first block's waiver, narrowed by this change from the whole
// block to its first LINE: a pane too short for even one line still shows one
// ("no frame ever shows emptiness" outranks the cover strip's trim), but a pane
// too short for a five-line paragraph no longer draws all five and lets the
// strip eat four.
@(private = "file")
md_block_admit :: proc(lay: ^Md_Layout, y, ybot: f32, forced: bool) -> (a: Md_Admit) {
	n := md_block_lines(lay)
	for l in 0 ..< n {
		if !md_block_fits(y, md_line_ink_bottom(lay, l), ybot) {break}
		a.lines = l + 1
	}
	// A picture has no lines to refuse: it is cut where the pane ends. Admitted only
	// when all of it fits, a tall one left a hole while its top was scrolled in, and
	// then came up whole at one notch of the wheel.
	if a.lines == 0 && lay != nil && lay.img_h > 0 && ybot - y >= 1 {
		return {lines = 1, h = ybot - y, whole = false}
	}
	if a.lines == 0 && forced {a.lines = 1}
	if a.lines == 0 {return}
	a.whole = a.lines >= n
	a.h = lay.h if a.whole else md_line_bottom(lay, a.lines - 1)
	return
}

// --- the UI design 9.1, the block/span model --------------------------------------
//
//	Block :: struct { kind, level, spans: []Span, indent }
//	Span  :: struct { text, style_flags, color_role }
//
// A block is derived from a RUN of source lines. It used to be one line, with a
// blank run, front matter and a table's column measure as the bounded exceptions;
// paragraph joining made the run the general case.
//
// PARAGRAPH JOINING -- treating a paragraph's hard line breaks as soft, per 9.2 --
// IS DONE (2026-08-01). This comment said it was "still not done" through the
// three commits that did it, which is why it is being rewritten rather than
// deleted: it was right about what the change would cost, and that is worth
// keeping.
//
// It predicted a PARSER change rather than a scroll change -- altering which
// source lines form a block, which moves every block start byte, which is the
// layout cache's key, the anchor's identity, 9.4's sync map and the fence seed's
// input. All five moved, and each one cost something:
//
//   * the layout cache's key -- a block cached while single-line survived the
//     append that should have joined it (see md_join_end)
//   * the anchor's identity -- the run-up landed inside a joined paragraph and the
//     preview drew from line 0 while the editor sat at line 100 (md_block_start_at)
//   * 9.4's sync map -- sync is now per BLOCK over hard-wrapped prose, which is
//     what 9.4 asks for, but coarser than what the one-line-per-block model gave
//     by accident
//
// The prediction that it should not be batched with the scroll model was wrong in
// one direction: the scroll model had to change WITH it (md_block_start_at), not
// after it, because a construct that starts above its own line cannot be found by
// a fixed line run-up.

Md_Style :: enum u8 {
	Bold,
	Italic,
	Code,
	Link,
	Strike,
	Highlight, // Obsidian ==x== (markdown_containers.odin)
	Tag, // Obsidian #tag
	Sup, // a footnote reference
	Wiki, // an Obsidian [[wikilink]] (drawn as its label; Ctrl+click opens the sibling note, P1)
	Under, // <u> (the inline-HTML whitelist, P8)
	Kbd, // <kbd>: a code chip with kbd's own padding
	Sub, // <sub>: lowered as Sup is raised
	Math, // inline $math$, shown as a mono chip of its source (P10)
	Ext, // a link to a URL with a scheme: Obsidian's .external-link, with its icon
	HSup, // <sup>: raised as a footnote reference is, in the text's own color
	Label, // a source block's "math"/"mermaid" label (P10): drawn, never selected or copied
	Pill, // a list item in the properties panel (P7): an outlined pill, as Obsidian's multi-select
	Allow, // the HTML reader's placeholder action: "Show all images…", "Try again"
}
Md_Styles :: bit_set[Md_Style;u32]

// What KIND of block one source line is. The switch in md_block_draw has
// exactly these branches and Odin's exhaustiveness check keeps the two lists
// the same list.
Md_Kind :: enum u8 {
	Para, // the fallthrough case, so a zeroed block is the harmless one
	Blank, // a RUN of blank lines, collapsed (see MD_BLANK_RUN_MAX)
	Fence_Open,
	Fence_Body,
	Fence_Close,
	Rule,
	Heading,
	Quote,
	List,
	Table,
	Front_Matter,
}

// Is this kind CONTENT, for the purpose of the heading pair rule?
//
// Obsidian's selector is `:is(p,pre,table,ul,ol) + :is(h1..h6)`, and this is that
// set: a paragraph, a fence, a table, a list, a quote, a rule. `pre` is our three
// Fence_* kinds, since a fence is one CSS element and three blocks to us.
//
// What is NOT content, and each for its own reason:
//   .Blank        -- has no height and the source did not mean it as a block; a
//                    blank between a paragraph and a heading must not break the
//                    pair, which is why the walk latches this kind SKIPPING blanks.
//   .Heading      -- deliberately outside Obsidian's set. Stacked headings are a
//                    title and its subtitle; 2.5 S between them reads as two
//                    sections rather than one.
//   .Front_Matter -- not prose the reader is reading past, and it opens the file,
//                    where the first-block rule applies anyway.
//
// A procedure rather than a bit_set literal at the call site because the set IS
// the rule, and a rule spelled at its one call site is a rule the next call site
// copies.
md_kind_is_content :: #force_inline proc(k: Md_Kind) -> bool {
	#partial switch k {
	case .Para, .Fence_Open, .Fence_Body, .Fence_Close, .Table, .List, .Quote, .Rule:
		return true
	}
	return false
}

// One styled span of a block's inline content, parallel to the plat.Shape_Span
// the shaper was handed: index i of one describes index i of the other.
//
// Split in two rather than carried as one struct because the shaper's input is
// deliberately (text, px, set) and nothing else -- it needs a face and a size to
// lay out, and color is not its business. `span` on every Shaped_Glyph is the
// join key between the two.
Md_Span :: struct {
	style: Md_Styles,
	color: [4]f32,
	url:   string, // .Link spans only; slices into the block's own text store
	// What a COPY writes after this span when the selection runs past it: the tab
	// between two table cells, the tab between a property's key and its value, the
	// ", " between two pills, the newline between two property rows. Separators the
	// layout shows as GEOMETRY (a column, a gap) rather than as text, decided where
	// that geometry is -- so the copy does not have to re-derive which span ends a
	// cell. A static string, never owned.
	after: string,
	// ...and what it writes in front of this one when the selection takes the block from its
	// start: the tabs of a table row's empty first cells. On the first span only.
	before: string,
}

// What one source line classifies as, before anything is measured or laid out.
// Pure, and the same order of tests the old row loop applied, so no line
// changes kind.
Md_Class :: struct {
	kind:      Md_Kind,
	level:     int, // heading level, quote depth, or list nesting depth
	content:   string, // the inline content (a slice of the line handed in)
	bullet:    string, // the list marker to draw (a slice, or the "•" literal)
	task:      bool,
	task_done: bool,
	is_sep:    bool, // a table separator row draws as a rule, not as cells
	// Is this row the FIRST or LAST of its table? The design draws a table as one
	// bordered card, but a table reaches the draw as one block PER ROW, each
	// admitted independently by the viewport -- so the card's top edge, bottom
	// edge and rounded corners have to be attributed to a row, and only the
	// layout knows which row it is looking at.
	//
	// Decided here rather than in the draw because md_table_ensure is already
	// called here and carries the table's byte range; asking again from the draw
	// would be a second producer of "where does this table begin", and a frame
	// where the two disagreed would draw a card with two tops or none.
	tbl_first: bool,
	tbl_last:  bool,
	// The containers this line is inside, outermost first (markdown_containers.odin).
	path:      Md_Path,
	ctitle:    bool, // a callout's title line
	fnote:     int, // a footnote definition: its number (0: not one)
}

md_classify :: proc(line, trimmed: string, fence: Md_Fence) -> (c: Md_Class) {
	switch {
	case fence.n > 0 && md_fence_closes(line, fence):
		c.kind = .Fence_Close
	case fence.n > 0:
		c.kind, c.content = .Fence_Body, line
	case md_is_fence_line(line):
		c.kind = .Fence_Open
	case len(strings.trim_space(line)) == 0:
		c.kind = .Blank
	case md_is_rule(trimmed):
		c.kind = .Rule
	case:
		if lvl := md_heading_level(trimmed); lvl > 0 {
			c.kind, c.level = .Heading, lvl
			c.content = md_heading_strip_closing(strings.trim_left(trimmed[lvl:], " "))
			return
		}
		if q, qcontent, qdepth := md_quote_depth(trimmed); q {
			c.kind, c.content, c.level = .Quote, qcontent, qdepth
			return
		}
		// md_list reads the RAW line: its leading indent is the nesting depth.
		if bullet, content, depth := md_list(line); bullet != "" {
			c.kind, c.bullet, c.content, c.level = .List, bullet, content, depth
			if rest, done, is_task := md_task(content); is_task {
				c.task, c.task_done, c.content = true, done, rest
			}
			return
		}
		if md_is_table_row(line) {
			c.kind, c.is_sep = .Table, md_row_is_sep(line)
			return
		}
		c.kind, c.content = .Para, line
	}
	return
}

// One span's box on ONE visual line of a shaped block, in the block's own
// coordinate space (x from the block's content origin, y from its top).
//
// THIS IS THE SEAM. It is the single producer of every pixel rectangle derived
// from a span: the inline-code background, the strikethrough rule, the link
// underline, the link hit-test and the hand cursor all read a box from here and
// none of them computes one. A span that wraps across a soft break produces one
// box per visual line it touches, which is what makes a wrapped link clickable
// on both of its rows rather than on a rectangle spanning the gap between them.
//
// `w` is an ADVANCE bound, not an ink bound: the right edge is the last glyph's
// pen position plus that glyph's advance, so it excludes right side bearing and
// any ink overhanging the advance (an italic `f`). That is a deliberate choice
// for a HIT-TEST -- the advance box is the region a reader perceives as
// belonging to the character, an ink box would leave dead gaps between adjacent
// glyphs of a link, and the underline drawn from the same number then matches
// the clickable region EXACTLY, which is the property that actually matters
// here. The cost is that up to a fraction of a pixel of an italic tail can sit
// outside the box.
Md_Span_Box :: struct {
	span:     int,
	line:     int,
	x, y:     f32, // left edge, and the TOP of the line box
	w, h:     f32,
	baseline: f32, // the line's baseline, for the strike rule
}

// Every span's boxes, one per (span, visual line) it has glyphs on.
//
// Reads nothing but the Shaped the shaper produced plus the same advance oracle
// the shaper laid out with (plat.text_advance -> glyph_get -> the atlas map), so
// the right edge cannot be a different number from the one the break decision
// used. Glyphs arrive in span-then-offset order within a line, so a single pass
// with a "same (span, line) as the last box" test collects them.
md_span_boxes :: proc(gfx: ^plat.Gfx, t: ^plat.Text, sh: ^plat.Shaped, shape: []plat.Shape_Span, allocator := context.temp_allocator) -> []Md_Span_Box {
	out := make([dynamic]Md_Span_Box, 0, 8, allocator)
	for g in sh.glyphs {
		si, li := int(g.span), int(g.line)
		if si < 0 || si >= len(shape) || li < 0 || li >= len(sh.line_boxes) {continue}
		adv := plat.text_advance(gfx, t, g.r, shape[si].px, shape[si].set)
		if n := len(out); n > 0 && out[n - 1].span == si && out[n - 1].line == li {
			// Right edge first, then the left, then the width from the two.
			// Widening in place (`w = max(w, g.x + adv - x)`) is only correct
			// while `x` never moves, which is true of the order glyphs arrive in
			// today and is exactly the assumption that stops being true the
			// moment anything reorders them.
			b := &out[n - 1]
			right := max(b.x + b.w, g.x + adv)
			b.x = min(b.x, g.x)
			b.w = right - b.x
			continue
		}
		lb := sh.line_boxes[li]
		// The GLYPH's baseline, not the line's: a raised span sits above it.
		append(&out, Md_Span_Box{span = si, line = li, x = g.x, y = lb.top, w = adv, h = lb.h, baseline = g.y})
	}
	return out[:]
}

// A link placed on screen by the preview: an ABSOLUTE-coordinate rectangle plus
// what it points at.
//
// The preview's answer to Link_Hit, and deliberately not the same struct: a
// Link_Hit is (row, col, cells) on the editor's cell grid, which the preview
// does not have. Everything downstream of this -- the underline main.odin
// draws, md_link_at's hit-test and the hand cursor -- consumes the `rect` this
// carries and never re-derives it from a column.
Md_Link_Hit :: struct {
	rect:   plat.Quad, // pos/size only; color is the consumer's business
	base_y: f32, // the baseline the link's glyphs sit on, for the underline
	url:    string, // the raw target text, as written in the document
	text:   string, // the text `link`'s offsets index into
	link:   Link, // for link_resolve / link_follow
	// A wikilink or embed whose the project notes is not beside the file (P1): following it notes
	// "no note named x" instead of opening anything. Empty for everything else.
	missing: string,
	// The TEXT's width, when the rect is wider than it: an external link's rect
	// reaches over its icon (clickable, as the <a>'s padding is), but the underline
	// is the text's only, as CSS text-decoration is. 0 means the rect's width.
	text_w:  f32,
	// H8: the HTML reader's in-page link `#id` -- the id, with `link` zero. A click
	// scrolls the preview to it (html_anchor_scroll); nothing is opened. Empty for
	// every other link, and for every Markdown link.
	anchor:  string,
	// The HTML reader's placeholder action: a plain click (press and
	// release on it) or a Ctrl+click does it; it is never followed as a link
	// (`link` is zero). .None for every link.
	action:  Html_Action,
}

// Underline every placed link. The affordance, drawn from the SAME rectangles
// md_link_at accepts and offset to the baseline exactly as the editor pane's is
// (row_baseline_y + 2). Nothing here recomputes a position.
md_draw_links :: proc(gfx: ^plat.Gfx, qp: ^plat.Quad_Pipeline, hits: []Md_Link_Hit) {
	for h in hits {
		plat.quads_draw(gfx, qp, []plat.Quad{{pos = {h.rect.pos.x, h.base_y + sx(2)}, size = {md_link_text_w(h), hairline()}, color = g_theme[.Link]}})
	}
}

md_link_text_w :: proc(h: Md_Link_Hit) -> f32 {return h.text_w if h.text_w > 0 else h.rect.size.x}

// The link under a client-space point, or nil. Point-in-rect against the SAME
// rectangles the underline is drawn from, produced by md_span_boxes and by
// nothing else. There is no row_at_y and no cell_at_x here on purpose: the
// preview's glyphs do not sit on the cell grid those two describe, and asking
// them would be the "correct function fed the wrong input" bug this project has
// sixteen recorded instances of.
//
// Deliberately NO y bound of its own. This is point-in-rect and nothing else;
// the pane's bound lives in md_preview_link_at, its only caller, applied ONCE to
// the point. A second bound here would make each of the two invisible to the
// suite -- the failure a reviewer found the last time this codebase bounded the
// same thing in two places -- and would also have to re-derive the pane box that
// md_preview_link_at already has.
md_link_at :: proc(hits: []Md_Link_Hit, mx, my: f32) -> (Md_Link_Hit, bool) {
	for h in hits {
		r := h.rect
		if mx >= r.pos.x && mx < r.pos.x + r.size.x && my >= r.pos.y && my < r.pos.y + r.size.y {
			return h, true
		}
	}
	return {}, false
}

// Does this line (RAW, not pre-trimmed -- see below) open or close a fenced
// code block?
//
// One predicate, used by markdown_draw's toggle AND by mdfencetest's walk, so
// the test cannot pass while agreeing with a rule the draw doesn't apply.
//
// CORRECTED: this used to take an already
// `strings.trim_left(line, " \t")`-ed string and check only the prefix, which
// made it LOOSER than base.lex_markdown's mk_leading_spaces/mk_match_fence in
// a way that mattered once the drawer's toggle started SEEDING from the
// lexer's state (md_fence_seed): a line indented 4+ spaces, or led by a tab,
// toggled here but was invisible to the lexer. The old comment claimed that
// divergence "only ever means md_fence_seed declines to seed... never that it
// seeds a fence the draw would not have entered" -- false. The fence bit is
// PARITY (an even/odd count of toggle lines since the top), not membership in
// a set, so an ODD number of such lines above top_byte flips md_fence_seed's
// answer the WRONG way relative to what a walk from byte 0 actually draws
// (mdfencetest's indented-fence case pins this). Fixed by mirroring
// mk_leading_spaces + mk_match_fence exactly instead of trimming: an indent of
// 4+ columns is CommonMark's indented-code-block rule, not a fence-opener, and
// a tab does not count as indent at all here (matching mk_leading_spaces,
// which only ever advances past `' '`) -- so a tab-led line's lead is 0 and
// its first byte is the tab itself, never a backtick or tilde. This is now
// the SAME rule the lexer applies, not merely a looser one that fails safe.
md_is_fence_line :: proc(line: string) -> bool {
	return md_fence_of(line).n > 0
}

// The fence a block is inside: the opener's marker character and run length.
// Zero is "not in a fence" (the project rules zero-is-initialization).
//
// MD-06: the preview used to carry a bool, so ANY fence-shaped
// line closed ANY fence. A ```` block quoting a ``` block -- the way every
// markdown README documents markdown -- ended at the inner ``` and drew the rest
// as prose, and a ~~~ line closed a ``` fence. CommonMark 4.5: the closer is the
// opener's character, at least as long, and nothing after it but spaces.
Md_Fence :: struct {
	ch: u8,
	n:  u8, // the opener's run length, saturated at 255
}

// The fence-marker run this line opens with, or zero. The SAME positional rule as
// base.lex_markdown's mk_leading_spaces/mk_match_fence (see md_is_fence_line).
md_fence_of :: proc(line: string) -> Md_Fence {
	lead := 0
	for lead < len(line) && lead < 4 && line[lead] == ' ' {lead += 1}
	if lead > 3 || lead >= len(line) {return {}}
	ch := line[lead]
	if ch != '`' && ch != '~' {return {}}
	run := 0
	for lead + run < len(line) && line[lead + run] == ch {run += 1}
	if run < 3 {return {}}
	return {ch, u8(min(run, 255))}
}

// Does `line` close the fence `f`?
md_fence_closes :: proc(line: string, f: Md_Fence) -> bool {
	if f.n == 0 {return false}
	lead := 0
	for lead < len(line) && lead < 4 && line[lead] == ' ' {lead += 1}
	if lead > 3 || lead >= len(line) || line[lead] != f.ch {return false}
	run := 0
	for lead + run < len(line) && line[lead + run] == f.ch {run += 1}
	return run >= int(f.n) && strings.trim_space(line[lead + run:]) == ""
}

// The fence state markdown_draw must START in when it begins drawing at
// `top_byte`, and the lexer for that fence's language.
//
// The bug this exists to kill: markdown_draw seeded `in_fence := false` and
// began scanning at top_byte, so scrolling past an opening fence lost the bit.
// The block's contents then drew as ordinary markdown AND the CLOSING fence
// toggled in_fence ON -- turning the whole rest of the file into a code block.
// The owner reported both halves separately ("when the code block start goes off
// screen, the viewport stops rendering the whole codeblock" and "it just makes
// the rest of the file a codeblock"); they are the same lost bit, seen before
// and after the closing fence.
//
// Nothing new is invented here. The plain editor already answers "what is the
// lexer's state at this byte" for exactly this reason -- doc_lex_state_at, via
// the background per-line index with a bounded resync fallback -- and
// base.lex_markdown's Lex_State already encodes "inside an unterminated fence"
// as .In_Comment (see that file's header). markdown_draw simply never asked.
//
// The one thing the state cannot carry is the fence's language tag, since
// Lex_State is a scalar. lex_index_fence_open finds the fence-open LINE through
// the index in O(log n) and the tag is read off it. When that lookup declines
// (huge file-backed file, or an index stale against the current revision) the block
// draws UNCOLORED: still correctly a fence, just without syntax colors.
//
// Ways this seeds `false` where a draw from byte 0 would have been inside a fence:
//   - a document whose type is not Markdown (an untitled buffer is Plain Text)
//     more than LEX_RESYNC_WINDOW into it: it has no Markdown index, so the
//     bounded resync guesses .Normal there. Within the window it is exact --
//     md_fence_lexing reads it with Markdown's grammar. Until 2026-12-10 it
//     asked the document's own lexer, which for Plain Text is none, so EVERY
//     byte said .Normal: the owner's "certain scrolls make the preview lose its
//     formatting".
//   - the opening fence is indented 4+ spaces or led by a tab, which
//     base.lex_markdown deliberately does not treat as a fence-opener
//     (CommonMark: 4+ columns is an indented code block instead) and
//     md_is_fence_line now agrees (see its own comment, Finding 2) -- so the
//     seed correctly stays out, matching what a walk from byte 0 would do.
// Is md_fence_seed's answer at `top_byte` KNOWN, or a guess? A guess in exactly the
// cases it seeds "not in a fence" without having seen byte 0: a file-backed document
// past the resync window, and a cap hit -- which for Markdown is EVERY resync past
// the window, since base.lex_markdown_resync_valid rejects every anchor -- while
// no lex index is live (just opened, or the post-edit debounce). A document with
// no Markdown lexer (an unsaved buffer) is answered by a Markdown resync of its
// own, which is exact within the window and a guess past it.
//
// Fine for DRAWING (the seed's contract above); not for WRITING: md_task_box_at
// refuses a toggle whose fence state is a guess, because "not in a fence" guessed
// wrong puts the write inside a code block.
// Costs one resync, so it is asked only where a decision depends on it -- the
// cached container seed (once per revision) and a click -- never per frame.
md_fence_known :: proc(doc: ^Document, top_byte: int) -> bool {
	if doc == nil || top_byte <= 0 {return true}
	if is_shadow(doc) {return true} // H4: the HTML reader's shadow knows its fences
	lexer, anchor, validate, own := md_fence_lexing(doc)
	if own && lex_index_live(doc) && top_byte <= doc.lex_idx.total {return true}
	if doc_is_file_backed(doc) && top_byte > LEX_RESYNC_WINDOW {return false}
	_, cap_hit := lex_resync_state(doc, top_byte, LEX_RESYNC_WINDOW, lexer, anchor, validate)
	return !cap_hit
}

// THE ONE ANSWER to "which lexer reads the fence state above the pane", for
// md_fence_seed and md_fence_known alike. Always Markdown's: the document's own
// lexer when its type is Markdown (`own`, and then its lex index may answer),
// otherwise base.lex_markdown with the Markdown row's anchor and validator. Every
// markdown view admits a document whose type is not Markdown -- an untitled buffer
// is Plain Text until the user says otherwise (doc_is_markdownish) -- and its own
// lexer (none) answers .Normal at every byte. md_fence_seed asked it anyway, so a
// walk that began inside a fence in a pasted buffer believed it was outside, and
// the CLOSING fence opened one that ran to the end of the file.
// With an empty anchor lex_resync_state answers .Normal without reading anything,
// which is why the anchor comes from here and not from the document's row.
md_fence_lexing :: proc(doc: ^Document) -> (lexer: Lexer_Proc, anchor: string, validate: Resync_Validate_Proc, own: bool) {
	l, stateful, a, v := doc_lexer(doc)
	if l == base.lex_markdown && stateful {return l, a, v, true}
	return base.lex_markdown, "```", base.lex_markdown_resync_valid, false
}

@(optimization_mode = "favor_size")
md_fence_seed :: proc(doc: ^Document, top_byte: int) -> (in_fence: Md_Fence, fence_lex: Lexer_Proc) {
	if doc == nil || top_byte <= 0 {return {}, nil}
	if is_shadow(doc) {return html_fence_seed(doc, top_byte)} // H4: exact, from the converter
	// Finding 4: in .Preview mode markdown_draw REPLACES the
	// text pass (main.odin's .Preview branch), so doc_draw's bootstrap resync
	// never runs and this doc_lex_state_at call is net-new per-frame work.
	// base.lex_markdown_resync_valid ALWAYS rejects (see its own comment --
	// "```" toggles rather than having distinct open/close forms, so a bounded
	// window can't know the state without full parity since byte 0), and a
	// mapped document never gets the background per-line index
	// (lex_index_start refuses to run over file-backed content -- see
	// Lex_State_Index's struct comment), so doc_lex_state_at always falls
	// through to lex_resync_state for one. lex_resync_state's own
	// window-exhausted branch (`if win_start != 0 {return .Normal, true}`)
	// means: whenever top_byte sits further than LEX_RESYNC_WINDOW past byte
	// 0, the backward anchor scan can never reach byte 0, every candidate gets
	// rejected by the always-false validator, and the answer is PROVABLY
	// .Normal -- bought at a 64 KiB pt_read plus the candidate-validation loop
	// (up to LEX_RESYNC_MAX_VALIDATE_BYTES), every frame, for a constant.
	// Skipping straight to that constant in exactly this case is a pure cost
	// cut, not a behavior change.
	//
	// Deliberately NOT "if doc_is_file_backed(doc) {return false, nil}" unconditionally:
	// when top_byte <= LEX_RESYNC_WINDOW the backward scan DOES reach byte 0
	// (unambiguously .Normal on its own -- see lex_resync_state), so
	// lex_resync_state does a real forward lex from byte 0 to top_byte and can
	// return a genuine non-.Normal answer. That is exactly the case this
	// task's fix exists for on a large (file-backed, >= plat.FILE_SOURCE_THRESHOLD)
	// file scrolled only partway in -- an unconditional file-backed skip would
	// silently reintroduce the owner's original bug for it, so the guard checks
	// top_byte against the window too, not "file-backed" alone.
	if doc_is_file_backed(doc) && top_byte > LEX_RESYNC_WINDOW {return {}, nil}
	// Markdown's grammar whatever the document's TYPE is (md_fence_lexing): an
	// untitled Plain Text buffer in Split has no lexer of its own, and asking it
	// (doc_lex_state_at) answered .Normal inside every fence.
	lexer, anchor, validate, own := md_fence_lexing(doc)
	st: base.Lex_State
	if own {
		st = doc_lex_state_at(doc, top_byte, LEX_RESYNC_WINDOW)
	} else {
		// No index exists for this lexer here, so the bounded resync: exact within
		// LEX_RESYNC_WINDOW of byte 0, .Normal (the old answer) past it.
		st, _ = lex_resync_state(doc, top_byte, LEX_RESYNC_WINDOW, lexer, anchor, validate)
	}
	if st == .Normal {return {}, nil}
	// The opener's marker decides what closes it (MD-06). Without the opener
	// line, ``` at the CommonMark minimum length is the lexer's own model.
	in_fence = {'`', 3}
	// The index's opener list is the document's OWN lexer's; another stateful type
	// (an untitled buffer set to C#) records something else there.
	if !own {return}
	if open, ok := lex_index_fence_open(doc, top_byte); ok {
		buf: [RENDER_LINE_CAP]u8
		line, _, _ := md_line_at(doc, open, buf[:])
		if f := md_fence_of(line); f.n > 0 {in_fence = f}
		fence_lex = md_fence_lexer(strings.trim_left(line, " \t"))
	}
	return
}

// --- the layout cache -----------------------------------------
//
// "Cache each block's laid-out glyph positions, keyed by (block index, pane
// width). Invalidate a block on edit; invalidate all on resize or zoom."
//
// CORRECTION, and it is the one place this deviates from the spec's wording: the
// key is the block's START BYTE, not its index. The block list is built lazily
// from the scroll anchor forward (viewport-first is a hard rule, so there is no
// document-wide list to index into), which means "block 3" is a different block
// after every scroll step, and an index key would return another block's glyphs.
// The start byte is the block's identity and does not move when the viewport
// does.
//
// The start byte alone is NOT a sufficient identity, and this is the non-obvious
// part. Two blocks cannot share a start byte -- but the same start byte can name
// a block whose EXTENT changed while its stripped source text did not. md_pass
// strips the trailing `\r` before handing `line` to the key, so a CRLF -> LF
// conversion leaves every `src` byte-identical while every `end`/`next` shifts.
// A hit then resumes the pass one byte late per converted line, and the next
// block renders with its first character eaten. Hence `end` in the key: the
// caller already has it from pt_line_end_cap, so it costs one compare.
//
// The rest of the key is everything a block's layout is a function of:
//
//	start        the block's first byte -- its identity
//	end          its LAST byte, so a line whose raw length changed but whose
//	             stripped text did not (CRLF <-> LF) misses. See above.
//	src          its own source text, held as an OWNED copy. This is what makes
//	             invalidation PER-BLOCK on edit: nothing here consults
//	             doc.revision, so editing one line leaves every other block's
//	             entry usable. (An insert shifts the start byte of everything
//	             after it, so those rebuild; that is inherent to a byte identity,
//	             not a property of this comparison.)
//	measure      the column it was broken to -- "pane width"
//	px           the base size S -- "zoom"
//	ui_scale     the DPI scale. `indent` bakes sx()-scaled insets (a fence's 12px
//	             pad, a list's 24px per level, a quote's 16px), and when the pane
//	             is wide enough for the 72ch cap to bind, `measure` is a function
//	             of S alone -- so a monitor change with no window-size change
//	             moves every inset while nothing else in the key moves.
//	theme        the palette the spans' colors were BAKED from. Md_Span.color is
//	             resolved at build time now (the old code called md_run_color per
//	             draw), so without this a theme switch leaves warm-white body text
//	             and amber headings on a light background until the entries are
//	             evicted. See md_theme_gen for why it is a hash and not a counter.
//	faces        which font families were loaded when the entry was SHAPED. The
//	             same mechanism as `theme` one row up, for geometry instead of
//	             color: glyph positions, soft-wrap points and the block's height
//	             all come out of the shaper at the loaded faces' advances.
//	             Settings > Font reloads the .Doc chain, which inline code and
//	             fenced blocks draw on, and text_reset_atlas drops the rasterized
//	             glyphs without touching a laid-out entry -- so the atlas fills
//	             with the new family while the cache keeps the old family's
//	             spacing, wrap points, code backgrounds and link rects. Every
//	             other term is invariant under it, `measure` included: that is 72
//	             advances of the BODY face, which a .Doc change does not move.
//	fence in/out the lexer state it was colored under; the SAME line is prose or
//	             code depending on it, so it is part of the key and not a result
//	revision     for kinds whose layout depends on bytes OUTSIDE their own src:
//	             a table row (its columns are measured across the whole block), a
//	             blank RUN (its extent is the following lines) and front matter
//	             (drawn from the document). Those three cannot be validated by
//	             their own text, so they take the coarse key; everything that
//	             carries real shaping work takes the fine one.
//
// A resize changes `measure`, a zoom changes `px`, a monitor change `ui_scale`,
// a theme switch `theme` and a font change `faces`, so each invalidates every
// entry wholesale without a sweep -- every lookup simply misses.
// 256, not 128, since batch 17's pixel anchor: one walk now covers the pane
// PLUS a pane below it (9.1's layout budget), and a walk that resolves an
// anchor pays MD_RUNUP_LINES of run-up on top of that. Measured directly
// (test_modes.odin's "budget-mid" case, a resolved mid-document anchor on a
// one-block-per-line fixture): 44 live entries for one such walk. The draw,
// the link pass and the scrollbar fraction each walk independently and can
// each be first to touch a given anchor in a frame, so the real budget is
// per-PASS live entries times the up-to-three passes a frame can make:
// 44 * 3 = 132, which is already past 128 -- at 128 slots the three passes
// would evict each other's blocks within a single frame instead of sharing
// them, turning the cache into a cost every frame rather than just the first
// one after a scroll. 256 covers 132 with room to spare.
MD_LAYOUT_SLOTS :: 256

// The longest run of blank lines collapsed into one Blank block. Blank runs
// collapse so that a file of nothing but empty lines is a handful of blocks
// rather than one per line -- but the scan that finds the run's end is a
// forward line walk, so it needs a bound of its own or that same file would be
// walked to EOF on the UI thread by the first block.
MD_BLANK_RUN_MAX :: 64

// Zero-height blocks admitted in one pass.
//
// The fit test cannot stop a block that costs nothing, and blank runs only
// alternate with content while every run FITS in one block. A file that is
// nothing but empty lines produces a CHAIN of Blank blocks, each capped at
// MD_BLANK_RUN_MAX and each costing a bounded forward line walk -- so without
// this the worst case is MD_WALK_BLOCKS * MD_BLANK_RUN_MAX = 16k capped line
// reads on the UI thread, up to three times a frame while Ctrl is held. 64 * 64
// = 4096 is the same order as MD_TABLE_MAX_ROWS and covers any real document:
// content is what fills a pane, and content is not free.
//
// Stopping early only under-reports `bottom`, which makes the scrollbar thumb
// conservative over a region that has nothing to show. It cannot lose content:
// reaching this cap means the pane below the last drawn block is empty.
MD_MAX_EMPTY_BLOCKS :: 64

// Layouts BUILT since the process started. Test-visible on purpose: "a second
// layout at the same width does no work" is not observable from the result --
// a correct cache and no cache at all return the same glyphs -- so the only
// honest way to assert it is to count the builds.
md_layout_builds: int

// Bumped once per md_pass. An entry stamped with the CURRENT id was already
// used by this pass, so evicting it would make the pass rebuild a block it has
// already laid out -- and that rebuild takes another slot, which can evict
// another live entry, and so on. Round-robin alone has that hole: measured, a
// one-byte edit rebuilt TWO blocks, the edited one plus whichever live entry
// its replacement happened to land on. See md_layout_slot.
md_layout_pass: u64

// One block's laid-out geometry. Owned storage: `src`, `store`, `shape`,
// `spans`, `sh` and `boxes` are all heap-allocated and freed by md_layout_free,
// which doc_close calls for every slot.
Md_Layout :: struct {
	valid:       bool,
	// --- the key (see MD_LAYOUT_SLOTS) ---
	start:       int,
	src:         string, // OWNED copy of the block's source line
	in_fence:    Md_Fence,
	fence_lex:   Lexer_Proc,
	fence_state: base.Lex_State,
	measure:     f32,
	// The measure this block was actually SHAPED to, which is no longer the same
	// number as `measure`.
	//
	// `measure` is the layout CACHE KEY and has to be the pane width, or a table's
	// layout would not invalidate when the pane grew past the prose cap. But the design's
	// 72ch applies to PROSE only, so a paragraph is shaped to min(pane, m.measure)
	// while a table gets the whole pane. Anything reasoning about how wide THIS
	// block's content was allowed to be wants this field; anything asking "has the
	// pane changed" wants `measure`.
	//
	// Split out because collapsing them silently widened every consumer: the
	// indent-overflow check in mdtest read `e.measure - e.indent` as a prose
	// block's limit and started comparing against the pane.
	wrap_w:      f32,
	px:          f32,
	ui_scale:    f32, // sx()'s scale: `indent` is baked from it
	theme:       u64, // md_theme_gen: the palette every span color was baked from
	faces:       u64, // plat.text_face_gen: the faces every advance was baked from
	revision:    u64, // consulted only for the kinds md_layout_extern_dep names
	// --- the value, except `end` which is BOTH (see MD_LAYOUT_SLOTS) ---
	end:         int, // what the pass reports as `bottom` after this block
	next:        int, // where the pass continues from
	cls:         Md_Class, // .content / .bullet slice into `src`
	// OWNED: the joined text of a multi-line block, which `cls.content` then
	// slices. Set by the four kinds md_join_run serves -- .Para, .List, .Quote and
	// a .Heading PROMOTED FROM a paragraph by a setext underline -- and by nothing
	// else. An ATX heading never reaches it. A single-line block leaves this nil and
	// `cls.content` slices `src` as it always did.
	joined:      string,
	// Did this block read bytes past its own first line? One MECHANISM sets it --
	// md_join_run -- for a joined paragraph run, for a list item or blockquote
	// continued lazily across an unmarked line, and for a setext heading, whose
	// prose run it joins and whose underline it covers without printing.
	//
	// THIS, not the kind, is what makes a block externally dependent: the block's
	// own first line cannot witness an edit to the lines it absorbed, so caching
	// it against that line alone goes stale. The kind cannot answer the question at
	// all now that setext headings exist -- a promoted `.Heading` depends on the
	// line below it and is indistinguishable by kind from an ATX one, which does
	// not.
	multiline:   bool,
	// A table-shaped line whose block has no GFM delimiter row, drawn as prose
	// (MD-07). Its kind depends on the line below, so it is revision-keyed exactly
	// as a real .Table is -- see md_layout_extern_dep.
	tbl_demoted: bool,
	store:       string, // OWNED; every span's text and url slices into this
	shape:       []plat.Shape_Span,
	spans:       []Md_Span,
	sh:          plat.Shaped,
	boxes:       []Md_Span_Box,
	// .Table only: the block's fitted column geometry (md_table_cols). OWNED.
	// Produced once when the block is laid out and read back by the draw for the
	// column rules and the separator row's width -- the same single-producer rule
	// `h` and `indent` follow, and the reason md_col_x no longer exists.
	tcols:       []Md_Table_Col,
	// THE height. Produced here, once, and consumed by BOTH the admit decision
	// and the advance -- md_row_geom's lesson, carried into the block model. The
	// two must never be computed separately: a block admitted against one number
	// and advanced by another is how a heading got cut through the middle of its
	// glyphs (item 6, 2026-07-29).
	h:           f32,
	above:       f32, // 9.3's space above; adjacent margins COLLAPSE (see md_pass)
	below:       f32, // 9.3's space below
	indent:      f32, // the block's left inset from the content origin
	// Where the block's MARKER goes, as an inset from the content origin: a list
	// bullet or checkbox sits left of the prose, so it is not `indent`. Produced
	// here for the same reason `indent` is -- md_block_draw used to re-derive it
	// as `cx + level * m.list_indent`, a second expression that had to agree with
	// the one this file computes two lines above.
	marker:      f32,
	marker_w:    f32, // an ordered item's number, its period and a space; 0 for a bullet or a box
	out_fence:   Md_Fence,
	out_lex:     Lexer_Proc,
	out_state:   base.Lex_State,
	used:        u64, // the md_layout_pass that last read or built this entry
	// --- containers (markdown_containers.odin) ---
	in_ctx:      Md_Ctx, // KEY: the containers open above this block
	out_ctx:     Md_Ctx, // the containers open after its last line
	cbox:        f32, // the innermost container's content inset (a fence band starts here)
	crpad:       f32, // the right inset the enclosing callouts' padding takes
	cont_off:    int, // where the line's own text starts after its container prefix
	ccloses:     u8, // callouts this block is the last block of
	ctail:       f32, // the closing callouts' margin + padding included in h
	// P10: a block shown as labeled SOURCE ("math" for a `$$` paragraph, "mermaid"
	// for its fence's opener), so a renderer can take the kind over later. Static.
	label:       string,
	// A standalone embed (markdown_images.odin): what it is, whether the block shows
	// a centered notice instead, and for a decoded image its OWNED cache key and the
	// size it is drawn at. `img_wait` keys the block on g_md_img_gen until it lands.
	embed:       Md_Embed,
	embed_msg:   bool,
	img_key:     string,
	img_w, img_h: f32,
	img_wait:    bool,
	img_gen:     u64,
	// The HTML reader's tiny image (spec: 2x2 px or less, a lazy-load spacer):
	// a hairline's height, nothing drawn. Never set for a Markdown document.
	img_drop:    bool,
}

// Does this block's layout depend on bytes outside its own `src`? Those take
// doc.revision as part of their key, since their own text cannot witness the
// change. See MD_LAYOUT_SLOTS.
//
// Takes the LAYOUT, not the kind, and lazy continuation is why that is no longer
// only an anticipation: `multiline` is set by any block that absorbed lines below
// its first, which means a joined paragraph run, a list item or blockquote
// continued across an unmarked line, or a setext heading. Each of those is a kind
// that is extern-dep when it absorbed something and is not when it did not -- a
// `.Heading` most sharply of all, since a promoted one read the line below it and
// an ATX one did not -- so the KIND cannot answer for any of them. This is the
// case the signature was originally shaped for. See Md_Layout.multiline.
@(private = "file")
md_layout_extern_dep :: #force_inline proc(e: ^Md_Layout) -> bool {
	return(
		e.cls.kind == .Table ||
		e.cls.kind == .Blank ||
		e.cls.kind == .Front_Matter ||
		e.tbl_demoted ||
		e.multiline \
	)
}

// The kinds whose EXTENT can depend on bytes below their own first line, whether
// or not this particular block currently joins anything.
//
// `e.multiline` alone is not enough, and the difference is a live-editing bug. A block cached as single-line has multiline = false, so
// keying on that flag leaves it keyed on `e.src != line || e.end != line_end` --
// and NEITHER of those changes when a line is appended BELOW it. Typing a
// continuation under a bullet in Split view therefore hit the stale slot: the
// item redrew unjoined, and the new line came back as a stray .Para at indent 0,
// which is the exact defect lazy continuation exists to fix. Reproduced through
// md_layout_ensure for all three kinds before this guard existed.
//
// md_layout_reset runs only from doc_close and MD_LAYOUT_SLOTS is 256 under LRU,
// so a stale entry survived until scrolling happened to evict it.
//
// `multiline` is still consulted above, and a SETEXT heading is exactly why: it is
// a `.Heading`, a kind this predicate refuses, whose layout read the underline
// below it. Without the `multiline` arm of md_layout_extern_dep such a block would
// be checked against `line_end` here and survive an edit to its own underline.
//
// These kinds are deliberately NOT made extern-dep by this predicate. Doing that
// was the first fix for the stale-cache bug and it cost too much: an edit anywhere
// invalidated every paragraph on screen, taking mdtest's "a one-byte edit rebuilds
// exactly ONE block, not the document" from 1 to 4. The cache asks md_join_end for
// the block's real extent instead.
@(private = "file")
md_kind_joins :: #force_inline proc(k: Md_Kind) -> bool {
	return k == .Para || k == .List || k == .Quote
}

md_layout_free :: proc(e: ^Md_Layout) {
	if !e.valid {return}
	delete(e.src)
	delete(e.joined)
	delete(e.store)
	delete(e.shape)
	delete(e.spans)
	delete(e.boxes)
	delete(e.tcols)
	delete(e.img_key)
	plat.shaped_free(&e.sh)
	e^ = {}
}

// Every slot dropped. doc_close's audited free, and the reset a test uses to
// make "did this rebuild?" a question with a defined starting point.
md_layout_reset :: proc(doc: ^Document) {
	if doc == nil {return}
	for &e in doc.md_layout {md_layout_free(&e)}
	delete(doc.md_layout)
	md_images_forget(doc) // the tab is closing: its images go with it
	doc.md_layout = nil
}

// One span under construction. Offsets into a temp builder rather than strings,
// because the block's text is copied into ONE owned allocation at the end and
// slices taken from that -- a builder reallocs, so a slice taken during the
// build would dangle.
Md_Draft_Span :: struct {
	off, len: int,
	url_off:  int,
	url_len:  int,
	style:    Md_Styles,
	color:    [4]f32,
	px:       f32,
	set:      plat.Font_Set,
	rise:     f32, // raised (a footnote reference's superscript): see plat.Shape_Span
	box:      f32,
	pad_l:    f32, // the inline box's padding (md_inline_box): see plat.Shape_Span
	pad_r:    f32,
	raw:      bool, // muted HTML source (P8): never split into bare links
}

// The face for an inline run: real bold/italic faces when the body chain has
// them (9.3 asks for weight 700 on every heading row and "real bold + italic
// faces" for emphasis), the base face when it does not. Code is always the mono
// chain -- 9.2 item 3, "always Neon even in serif body"; Neon is not embedded
// until batch 20, so the mono chain here is .Doc, the editor's own face.
// The face code is set in, inline and fenced. One producer: md_run_set, the fence
// spans and the parity dump all ask it. The preview's own .Code chain (Cascadia
// Mono, then Consolas -- 6dr), not the editor's .Doc: Obsidian's code face does not
// follow anyone's editor setting. .Doc only if .Code somehow failed to load.
md_code_set :: proc(t: ^plat.Text) -> plat.Font_Set {
	return .Code if t != nil && t.chains[.Code].n > 0 else .Doc
}

// Obsidian's per-level heading weights (--h1-weight .. --h6-weight), 6dr.
md_heading_weight :: proc(level: int) -> int {
	W := [7]int{700, 700, 680, 660, 640, 620, 600}
	return W[clamp(level, 0, 6)]
}

// The face a heading of `level` is set in, chosen FROM its weight the way Chromium
// resolves it against Segoe UI's real files: 660 and up draw the 700 face
// (.Heading), below that the 600 one (.Body_Bold, Semibold). Read by
// md_layout_build's spans and by the parity dump, so the two cannot disagree.
md_heading_set :: proc(t: ^plat.Text, level: int) -> plat.Font_Set {
	if md_heading_weight(level) >= 660 && t != nil && t.chains[.Heading].n > 0 {return .Heading}
	return plat.text_styled_set(t, .Body, .Bold)
}

// Pad a shaped block by `top` above its lines and `bottom` below, in place.
@(private = "file")
md_shaped_pad :: proc(sh: ^plat.Shaped, top, bottom: f32) {
	for &lb in sh.line_boxes {lb.top += top;lb.y += top}
	for &g in sh.glyphs {g.y += top}
	sh.height += top + bottom
}

// Where a list item's marker sits: the top of its first line box and that line's
// baseline, block-relative. The marker shares the text's baseline -- it used to
// sit at the block top plus the face ascent, which ignored the half-leading and
// now would ignore the item's padding too.
md_marker_line :: proc(lay: ^Md_Layout, asc: f32) -> (top, baseline, h: f32) {
	if lay == nil || len(lay.sh.line_boxes) == 0 {return 0, asc, lay.h if lay != nil else 0}
	lb := lay.sh.line_boxes[0]
	return lb.top, lb.y, lb.h
}

// The checkbox's top, block-relative: centered on the first line box, which is
// where Chromium's middle-aligned checkbox lands. The draw and the dump both ask.
md_task_box_dy :: #force_inline proc(ltop, lh, bs: f32) -> f32 {return ltop + max(0, (lh - bs) * 0.5)}

// Where an ordered item's number starts, for BOTH places that set `marker`: this file, and
// the containers' geometry, which moves `indent` after it. It ends where the text begins,
// so a long one ("1000.") starts in the page's margin and never runs into the text.
md_number_x :: proc(e: ^Md_Layout) -> f32 {return max(-sx(MD_NUMBER_OUT), e.indent - e.marker_w)}
MD_NUMBER_OUT :: 18

// The size the list bullet glyph is drawn at -- md_block_draw and the dump.
md_bullet_px :: proc(m: ^Md_Metrics) -> f32 {return m.body}

// An inline box's horizontal padding, from its styles. Obsidian lays
// these out and the text around them moves: inline code `padding: 0.15em 0.3em`
// (4.2 px at 14), kbd 0.25 em (3.5 px), and an external link's `padding-right:
// 0.9em` that holds its icon (md_link_icon_rect). THE producer: the shaper
// advances by it and the draw paints its backgrounds and the icon from the same
// numbers, read back through md_code_pad / md_link_icon_rect.
md_inline_box :: proc(d: ^Md_Draft_Span, m: ^Md_Metrics) {
	d.pad_l, d.pad_r = md_inline_pads(d.style, d.px, m)
	if .Sub in d.style {
		// <sub>: font-size `smaller`, lowered by Chromium's parent size / 5 + 1 px.
		d.px = m.s / 1.2
		d.rise = -(m.s / 5 + m.s / 16)
		d.box = d.px * (m.body_lead / m.body)
	}
	if .HSup in d.style {
		// <sup>: as a footnote reference is raised (md_cont_span), in the text's color.
		d.px = m.s / 1.2
		d.rise = m.s / 3 + m.s / 16
		d.box = d.px * (m.body_lead / m.body)
	}
}

// The padding numbers themselves, from the styles and the face size: md_inline_box
// and md_table_px's column measure both ask here, so a padded cell's natural width
// is the width it is shaped at and never wraps.
md_inline_pads :: proc(style: Md_Styles, px: f32, m: ^Md_Metrics) -> (l, r: f32) {
	switch {
	case .Kbd in style:
		return md_kbd_pad(m), md_kbd_pad(m)
	case style & {.Code, .Math} != {} && .Link not_in style:
		return m.code_pad_x, m.code_pad_x
	case .Ext in style:
		return 0, md_link_icon_pad(px)
	}
	return 0, 0
}

md_kbd_pad :: proc(m: ^Md_Metrics) -> f32 {return m.code * 0.25} // 3.5 px at 14
md_link_icon_pad :: proc(px: f32) -> f32 {return px * 0.9} // 14.4 px at 16

// The external-link icon's square, in the coordinate space of the link's LAST span
// box (b): inside the 0.9 em of padding after the text, 0.75 em square, its bottom
// on the baseline -- where Obsidian's 12 px icon sits at 16 px (measured in the
// links reference capture: x text+1.4 .. +13.4, y baseline-12.5 .. baseline-0.5).
// The draw, the hit-test and the dump all ask here.
md_link_icon_rect :: proc(b: Md_Span_Box, px: f32) -> (x, y, s: f32) {
	s = px * 0.75
	x = b.x + b.w + (md_link_icon_pad(px) - s) * 0.5
	y = b.baseline - s - px * 0.03
	return
}

// The icon's strokes as quads: an open box (left, bottom, the top up to the arrow,
// the right side below it) and an arrow from its middle to the top-right corner
// (a staircase of squares, md_tick_quads' method) with a two-stroke head. Pixel-
// close to Obsidian's SVG at 100%, not path-exact (the project notes' design).
md_link_icon_quads :: proc(x, y, s: f32, col: [4]f32, out: []plat.Quad) -> (n: int) {
	w := max(1, s / 8) // 1.5 px at a 12 px icon
	put :: proc(out: []plat.Quad, n: ^int, x, y, w, h: f32, col: [4]f32) {
		if n^ < len(out) {out[n^] = {pos = {x, y}, size = {w, h}, color = col};n^ += 1}
	}
	bx, by, bs := x, y + s * 0.17, s * 0.83 // the box: lower-left 10 of the 12 px
	put(out, &n, bx, by, w, bs, col) // left
	put(out, &n, bx, by + bs - w, bs, w, col) // bottom
	put(out, &n, bx, by, bs * 0.5, w, col) // top, stopping short of the arrow
	put(out, &n, bx + bs - w, by + bs * 0.5, w, bs * 0.5, col) // right, below the arrow
	hx := x + s - w // the arrow's head: the top-right corner
	put(out, &n, x + s * 0.5, y, s * 0.5, w, col) // head, horizontal
	put(out, &n, hx, y, w, s * 0.5, col) // head, vertical
	steps := 6
	for k in 0 ..< steps {
		f := f32(k) / f32(steps)
		put(out, &n, x + s * 0.35 + f * (s * 0.6), y + s * 0.6 - f * (s * 0.6), w, w, col)
	}
	return
}

@(private = "file")
md_run_set :: proc(t: ^plat.Text, style: Md_Styles) -> plat.Font_Set {
	if style & {.Code, .Kbd, .Math} != {} {return md_code_set(t)}
	switch {
	case .Bold in style && .Italic in style:
		return plat.text_styled_set(t, .Body, .Bold_Italic)
	case .Bold in style:
		return plat.text_styled_set(t, .Body, .Bold)
	case .Italic in style:
		return plat.text_styled_set(t, .Body, .Italic)
	}
	return .Body
}

@(private = "file")
md_run_styles :: proc(r: Md_Run) -> (s: Md_Styles) {
	if r.bold {s += {.Bold}}
	if r.ital {s += {.Italic}}
	if r.code {s += {.Code}}
	if r.link {s += {.Link}}
	if r.strike {s += {.Strike}}
	if r.under {s += {.Under}}
	if r.kbd {s += {.Kbd}}
	if r.sub {s += {.Sub}}
	if r.hsup {s += {.HSup}}
	if r.math {s += {.Math}}
	if r.link && md_url_external(r.url) {s += {.Ext}}
	return
}

// Split a drafted span at the bare URLs and paths inside it, so a link written
// without markdown syntax stays clickable in the preview.
//
// links_scan is the SAME detector the editor pane uses -- not a second rule
// about what a path looks like. It runs on the span's own text, which is what
// the reader sees, so a `*` that md_inline consumed as an emphasis marker
// cannot end up inside a detected token.
@(private = "file")
md_split_bare_links :: proc(out: ^[dynamic]Md_Draft_Span, d: Md_Draft_Span, text: string, bare := true) {
	// `bare` false is H2: the HTML reader's shadow links only what the page linked.
	// A wikilink's label is not scanned: its target is what it links.
	if !bare || d.style & {.Code, .Link, .Kbd, .Math, .Wiki} != {} || d.raw || d.len <= 0 {
		append(out, d)
		return
	}
	found := links_scan(text, context.temp_allocator)
	if len(found) == 0 {
		append(out, d)
		return
	}
	cut := 0
	for l in found {
		if l.start > cut {
			pre := d
			pre.off, pre.len = d.off + cut, l.start - cut
			append(out, pre)
		}
		lk := d
		lk.off, lk.len = d.off + l.start, l.len
		lk.url_off, lk.url_len = d.off + l.start, l.target_len
		lk.style += {.Link}
		lk.color = g_theme[.Link]
		// A bare URL is an .external-link in Obsidian too, icon and all; a bare PATH
		// is not linked there at all, and gets no icon here.
		if md_url_external(text[l.start:l.start + l.target_len]) {
			lk.style += {.Ext}
			lk.pad_r = md_link_icon_pad(lk.px)
		}
		append(out, lk)
		cut = l.start + l.len
	}
	if cut < d.len {
		post := d
		post.off, post.len = d.off + cut, d.len - cut
		append(out, post)
	}
}

// Absorb the run beginning at this block's own line into `e`, if there is one.
//
// THE SINGLE JOIN. Three cases call it -- `.Para`, `.List` and `.Quote` -- and
// none of them has a loop of its own, because "which lines are one block" and
// "what text do they make" are the two halves of one answer and were never going
// to survive being written three times. What differs between the three is only
// what md_classify already put in `e.cls`: a paragraph's own line contributes the
// whole line, a list item's contributes the text after its bullet, a quote's the
// text after its `>`. `first` is that text, and it is the caller's `e.cls.content`
// -- which for `.Para` IS the whole line, so this changed nothing about the
// paragraph join when the two other kinds were added to it.
//
// Bounds come from md_para_run -- md_para_bounds behind a memo -- and from
// nowhere else; see md_para_bounds' comment for why a second producer here would
// be entry-dependent.
//
// A CAPPED run is refused, and that refusal lives inside md_para_run (`ok` is
// false for one) rather than as a `!capped` test here. It is there so that this
// and md_block_start_at cannot get out of step about which runs join: the snap has
// to land on the byte this treats as the block's start, and two separate readings
// of the same flag are two things to keep matching. The cost of refusing is that a
// run past 4096 lines or 256 KB renders unjoined, one block per line, exactly as
// it did before the join existed -- and such a paragraph is already pathological.
//
// It is NOT refused to prevent a re-draw. That was this comment's claim until a
// 2026-08-01 review measured it with the `!capped` test removed and `ps == p`
// kept: block 1 spans 0..203 with next=204, block 2 spans 204..237 -- zero
// duplication, because `ps != p` refuses block 2 before its bounds are ever used.
// The two guards are individually sufficient against a re-draw, and each was being
// credited here with the other's work.
//
// `ps == p` is therefore load-bearing in its own right, not only "defense in
// depth": it is what stops a block from claiming to start at `p` while holding
// text from `ps` -- the regression md_block_start_at exists to remove, in which
// the preview drew from line 0 while the editor sat at line 100. With the snap in
// place it never fires in production (mdtest is green with it removed);
// mdjointest's mid-run rows drive it directly.
// The byte a block starting at `p` ends at, given the run below it -- `line_end`
// when nothing joins, the run's end when something does.
//
// THE single answer to "does this block join, and how far", and it has two askers
// for a reason. md_join_run asks it when it BUILDS the block; md_layout_ensure
// asks it when it decides whether a cached block is still current. Those two must
// agree, and before this existed they could not: the cache compared `e.end`
// against `line_end`, which is the extent of the block's own line and says nothing
// about the lines below it. A block cached while single-line therefore survived
// the append that should have joined it -- typing a continuation under a bullet in
// Split view redrew the item unjoined and dropped the new line out as a stray
// .Para at indent 0.
//
// The first fix tried was making every joining kind revision-keyed. That is
// correct and too coarse: mdtest's "a one-byte edit rebuilds exactly ONE block,
// not the document" went from 1 to 4, because an edit anywhere invalidated every
// paragraph on screen. Asking for the block's actual extent keeps that property --
// only a block whose own run moved rebuilds -- and costs one md_para_run call,
// which is memoized.
//
// It also carries the SETEXT level, and that is what makes the promotion a single
// decision rather than two agreeing ones: md_layout_build asks this before its kind
// switch to decide the block IS a heading, and md_join_run asks it to decide the
// underline is markup rather than text. Both readings come from the one
// md_para_run answer that md_block_start_at snapped the entry byte with, so the
// kind, the extent and the block start cannot disagree. `setext` is 0 whenever
// `end` is `line_end`: a refused or unpromoted run has no level to report.
@(private = "file")
md_join_end :: proc(doc: ^Document, p, line_end: int) -> (end, setext: int) {
	ps, pe, lvl, pok := md_para_run(doc, p)
	if !pok || ps != p || pe <= line_end {return line_end, 0}
	return pe, lvl
}

@(private = "file")
md_join_run :: proc(doc: ^Document, e: ^Md_Layout, p, line_end: int, buf: []u8) {
	pe, setext := md_join_end(doc, p, line_end)
	if pe == line_end {return}
	ps := p
	sb := strings.builder_make(context.temp_allocator)
	// The same lines with their trailing backslash KEPT. A `$$` math block shows
	// its source as written (md_math_block), and in TeX a line-final `\\` is a row
	// break: stripping one `\` as a hard-break marker showed the owner's
	// `f(x) &= (x + 1)^2 \\` as `... \`.
	raw_sb := strings.builder_make(context.temp_allocator)
	q := ps
	head := true
	for q <= pe {
		l, le, _ := md_line_at(doc, q, buf)
		// THE SETEXT UNDERLINE is the run's last line, and it is MARKUP: it decided the
		// heading's level and contributes no text. `le >= pe` names it without a second
		// scan and without re-deciding anything -- md_para_bounds put `pe` at exactly
		// this line's end, and `setext` came from the same answer. The run's BYTES
		// still reach past it (`e.end` below), which is what stops the walk continuing
		// onto the underline and drawing a rule under the heading.
		if setext > 0 && le >= pe {break}
		// A hard-break marker (trailing spaces, a backslash) is markup and is
		// stripped; the break itself is written below, for every line alike.
		raw := strings.trim_right(l, " \t")
		text := raw
		if head {
			text = strings.trim_right(e.cls.content, " \t")
		} else {
			// A continuation line's own leading indent is markup, not content: a
			// wrapped list item is conventionally written indented under its bullet,
			// and CommonMark strips that indent when the line is folded into the
			// block above. Without this, "- item\n  more" joins as "item   more".
			text = strings.trim_left(md_cont_strip(text), " \t") // `> more` contributes `more`
		}
		if strings.builder_len(raw_sb) > 0 {strings.write_byte(&raw_sb, '\n')}
		strings.write_string(&raw_sb, text)
		if strings.has_suffix(text, "\\") {text = text[:len(text) - 1]}
		// EVERY line break is a break now, soft or hard. This used to
		// join soft breaks with a space, which is CommonMark; Obsidian's default
		// (strictLineBreaks off) renders each source line break as a <br>, and the
		// preview matches Obsidian -- the reference dumps show soft, two-space and
		// backslash breaks rendering identically. The shaper breaks on '\n'.
		if strings.builder_len(sb) > 0 {
			strings.write_byte(&sb, '\n')
		}
		strings.write_string(&sb, text)
		head = false
		q = le + 1
	}
	joined := strings.to_string(sb)
	if _, is_math := md_math_block(strings.to_string(raw_sb)); is_math {joined = strings.to_string(raw_sb)}
	e.joined = strings.clone(joined)
	e.cls.content = e.joined
	e.end, e.next = pe, pe + 1
	e.multiline = true
}

// Lay one block out: classify it, turn it into spans, shape them and produce
// its height and its span boxes. Allocates into the ordinary allocator; the
// cache owns the result.
//
// `line` is the block's FIRST source line, already read and CR-stripped by the
// caller. Kinds that span more than one line (a blank run, front matter) read
// the rest through `doc` themselves and set `end`/`next` accordingly.
@(private = "file")
md_layout_build :: proc(
	gfx: ^plat.Gfx,
	t: ^plat.Text,
	doc: ^Document,
	m: ^Md_Metrics,
	p, line_end: int,
	line: string,
	in_fence: Md_Fence,
	fence_lex: Lexer_Proc,
	fence_state: base.Lex_State,
	pane: f32,
	in_ctx: Md_Ctx = {},
) -> (
	e: Md_Layout,
) {
	md_layout_builds += 1
	e.valid = true
	e.start, e.end, e.next = p, line_end, line_end + 1
	e.src = strings.clone(line)
	e.in_fence, e.fence_lex, e.fence_state = in_fence, fence_lex, fence_state
	e.measure, e.px, e.revision = pane, m.s, doc.revision
	e.ui_scale, e.theme, e.faces = m.ui_scale, m.theme, m.faces
	e.out_fence, e.out_lex, e.out_state = in_fence, fence_lex, fence_state

	trimmed := strings.trim_left(e.src, " \t")
	e.cls = md_classify(e.src, trimmed, in_fence)
	if e.cls.kind == .Table && !md_table_has_delim(doc, p) {
		e.cls = Md_Class{kind = .Para, content = e.src}
		e.tbl_demoted = true
	}
	md_cont_apply(doc, &e, in_ctx, in_fence) // the container path; re-classifies inside a container
	// EVERY KIND WRAPS AT THE PANE IT WAS GIVEN, and that pane is already the
	// reader's chosen column (md_content_span). There is no per-kind cap here any
	// more.
	//
	// There used to be: the design's "measure 72ch max" is a PROSE rule, so this switch
	// exempted tables and fenced code, because squeezing a four-column table into
	// 72ch makes every cell wrap MORE, which is the opposite of what a measure is
	// for (the owner, live use 2026-08-05). C7 dissolves the problem rather than
	// solving it again: under .Full there is no column, so a table gets the whole
	// pane exactly as that fix intended, and under .Left/.Center/.Right the reader
	// asked for a column and everything in it belongs inside it -- which is what a
	// browser does with a max-width container and what Obsidian does with
	// `.is-readable-line-width`.
	//
	// Keeping the exemption would now be actively wrong: a table would break out of
	// a column the reader deliberately narrowed, and paint over the scrollbar,
	// since there is no scissor rect here.
	measure := pane
	e.wrap_w = measure

	// Front matter is a BLOCK, not a pre-loop special case: the properties panel
	// (P7), laid out by md_fm_layout into the same spans/Shaped/height every other
	// block has.
	if p == 0 && in_fence.n == 0 {
		if fm_end, _ := md_front_matter_end(doc); fm_end > 0 {
			e.cls = Md_Class{kind = .Front_Matter}
			e.end, e.next = fm_end, fm_end
			md_fm_layout(&e, gfx, t, doc, m, measure, fm_end)
			return
		}
	}

	// THE SETEXT PROMOTION, and it sits HERE -- above the kind switch, not inside
	// the `.Para` case -- for one reason: the `.Heading` branch below owns the
	// heading's type size, its space above and below, its color and its h1/h2 rule,
	// and promoting into it means this block gets all five from the same code an ATX
	// heading does. Copying that branch into a `.Para` case would be a second
	// producer of every one of those numbers.
	//
	// The DECISION is md_join_end's, which is md_para_run's, which is what
	// md_block_start_at snapped the entry byte with. Nothing here re-derives "is this
	// setext". The local `setext` is not handed anywhere: it only records the answer
	// so the `.Heading` case knows to call the join at all. md_join_run asks
	// md_join_end for itself and gets the same level from the same memo, which is why
	// the underline can be dropped from the TEXT there while staying in the EXTENT
	// without a second decision traveling between the two.
	//
	// Only a `.Para` line is ever promoted, and that is an invariant of the bounds
	// layer rather than a narrowing applied here: md_para_bounds promotes only a run
	// with no list-item or blockquote owner, and such a run's first line is a plain
	// paragraph line. `# Title` over `===` is therefore an ATX heading followed by a
	// paragraph reading `===`, which is what CommonMark says it is.
	setext := 0
	if e.cls.kind == .Para {
		if _, lvl := md_join_end(doc, p, line_end); lvl > 0 {
			setext = lvl
			e.cls.kind, e.cls.level = .Heading, lvl
		}
	}

	base_col := g_theme[.Md_Text]
	mute := f32(0)
	px := m.body
	lead := m.body_lead
	// .Table only: the block's measured cache, kept because the span builder below
	// needs its per-column alignments. Read once, here, so nothing downstream of the
	// switch calls md_table_ensure a second time.
	tcache: ^Md_Table_Cache
	// The face the EMPTY-BLOCK height fallback at the end of this proc measures on.
	// .Body for prose; the mono chain for the kinds that draw on it, so a table
	// separator row -- which drafts no spans at all -- is one row of the TABLE face
	// tall rather than one row of Georgia.
	fallback_set := plat.Font_Set.Body
	// ONE line scratch for every case that reads lines below its own -- .Blank's run
	// collapse, and the .Para / .List / .Quote join, which is handed this slice
	// rather than declaring a buffer in its own frame. They used to declare their
	// own [RENDER_LINE_CAP]u8 inside the switch -- 16 KB of frame on a procedure the
	// walk calls once per block. Nothing here outlives the case that fills it:
	// .Blank only measures, and md_join_run copies each line into the builder before
	// reading the next, so there is no slice of this left alive to alias. (`line`
	// and `e.src` are the caller's buffer and an owned clone of it; neither points
	// here -- which is also why md_join_run may read `e.cls.content` while writing
	// through this buffer.)
	buf: [RENDER_LINE_CAP]u8

	switch e.cls.kind {
	case .Blank:
		// Collapse the run. Bounded by MD_BLANK_RUN_MAX so a file of empty lines
		// costs a bounded scan rather than a walk to EOF. Zero height: 9.3's
		// space-above/below columns are what put air between blocks now, so a
		// blank line is a separator in the source and nothing on screen.
		q := line_end
		for _ in 0 ..< MD_BLANK_RUN_MAX {
			if q >= doc.pt.length {break}
			nl, ne, _ := md_line_at(doc, q + 1, buf[:])
			if len(strings.trim_space(nl)) != 0 || md_is_fence_line(nl) {break}
			e.end, e.next, q = ne, ne + 1, ne
		}
		return
	case .Rule:
		// --hr-thickness: 2px. A hairline before, which at 100% is one physical
		// pixel and reads as a scratch rather than a divider. The DRAW reads lay.h
		// for its own height, so this is still the one producer of both.
		e.h = m.rule_h
		e.above, e.below = m.rule_gap, m.rule_gap
		return
	case .Fence_Open:
		e.out_fence = md_fence_of(e.src[e.cont_off:]) // past a container prefix
		e.out_lex, e.out_state = md_fence_lexer(trimmed), .Normal
		e.h = m.fence_pad
		// P10: a mermaid diagram is shown as its labeled source; the band grows by the
		// label's line, and md_block_draw writes the label into it.
		if md_fence_info_word(trimmed) == "mermaid" {
			e.label = "mermaid"
			e.h += md_label_line_h(m)
		}
		e.above = m.fence_above
		return
	case .Fence_Close:
		e.out_fence, e.out_lex = {}, nil
		e.h = m.fence_pad
		e.below = m.fence_below
		return
	case .Table:
		// 9.3 keeps a table on the mono face at 0.95 S -- "always mono: columns
		// align" -- and its column widths stay a property of the whole BLOCK, which
		// is what md_table_ensure measures. Two things changed 2026-07-29, both from
		// the owner's screenshot of a wide table with its last column cut off by the pane
		// edge:
		//
		//   * the natural widths are FITTED to the measure (md_table_cols), so the
		//     table cannot run off the right edge -- there is no scissor rect here,
		//     so a column past the measure paints over the scrollbar rather than
		//     clipping;
		//   * each cell's text WRAPS inside its own column (plat.shape_columns), and
		//     a row is as tall as its tallest cell. That is what GitHub, Obsidian and
		//     VS Code do, and it is the owner's choice. Mono is about the FACE, not about
		//     refusing to wrap.
		//
		// This case no longer returns, and that is load-bearing: the cells go through
		// the shaper, so `spans`, `boxes` and `sh` are populated and a table row
		// reaches shaped_draw exactly as a paragraph does. Which is why .Table is on
		// md_kind_lines' DIVISIBLE side now -- see the pairing guard in md_block_draw.
		//
		// It also closes batch 17's disclosed regression: LINKS INSIDE TABLE CELLS
		// ARE CLICKABLE AGAIN. That regression was disclosed on the grounds that
		// emitting link rects would need a second producer of cell geometry; once the
		// shaper places the cells, the second producer is gone -- md_span_boxes reads
		// the same Shaped the glyphs were drawn from, so a table cell's link rect
		// comes from the identical seam every other block's does.
		px, lead = m.body, md_table_lead(m)
		tcache = md_table_ensure(doc, t, p)
		md_table_px(doc, gfx, t, m, tcache)
		e.tcols = md_table_cols(tcache, measure, m)
		if tcache != nil {
			e.cls.tbl_first = p <= tcache.start
			// `end` is the last row's newline (pt_line_end_cap semantics), so a row
			// whose own line end reaches it is the last one.
			e.cls.tbl_last = line_end >= tcache.end
			// The table's 16 px bottom margin, kept inside its wrapper (md_walk sums it
			// with the next block's rather than collapsing them).
			if e.cls.tbl_last {e.below = m.para_below}
		}
		// md_table_bounds refuses an entry point that is not a real line start (a
		// physical row longer than RENDER_LINE_CAP, drawn in segments), and a refusal
		// is nil here. The row still has to draw: one column, the whole measure.
		if len(e.tcols) == 0 {
			e.tcols = make([]Md_Table_Col, 1)
			e.tcols[0] = {x = 0, w = max(1, measure)}
		}
	case .Fence_Body:
		px, lead = m.code, m.body_lead // Obsidian's code line box is the body's 1.5 (24 px), not the code face's (6du)
		base_col = g_theme[.Md_Code]
		// THE MONO FACE, and its absence was a real bug rather than an omission.
		// `fallback_set` defaults to .Body at the top of this proc and only .Table
		// overrode it, so a fence body fell back to the PROPORTIONAL body face. The
		// mono, syntax-colored path below is gated on `fence_lex != nil`, so the
		// split was:
		//
		//   a fence whose language HAS a lexer -> mono, colored, correct;
		//   a fence whose language does not    -> proportional, one flat color.
		//
		// Inline code was unaffected (correctly mono), which is why the two
		// disagreed inside the same paragraph. Code set in a proportional face is
		// the single loudest way a rendered document says "this was not done
		// carefully", and after C7 moved the body face to a sans it would have been
		// proportional SANS instead -- no better, and harder to notice.
		//
		// It is the FALLBACK, so it changes only the blocks that were reaching the
		// wrong face: a resolved lexer still sets .Doc per token below.
		fallback_set = .Doc
		// 9.3's 12px fenced-code padding, as the block's INDENT rather than as a
		// number the draw adds on its own. The glyph origin has exactly one
		// producer (md_block_origin) and the link rects are built from it, so an
		// inset applied at the draw and not at the layout would put the underline
		// and the hit-test 12px apart -- which is the whole failure this task
		// exists to make impossible.
		e.indent = m.fence_pad_x
	case .Heading:
		px = m.head[clamp(e.cls.level, 1, 6)]
		// Per-level, from m.head_lead -- NOT line_height(), which is the editor
		// grid's LINE_SPACING and gave all six headings the same 1.5. See the
		// head_lead comment in Md_Metrics.
		lead = m.head_lead[clamp(e.cls.level, 1, 6)]
		base_col = g_theme[.Md_Heading]
		e.above = m.head_above[clamp(e.cls.level, 1, 6)]
		e.below = m.head_below[clamp(e.cls.level, 1, 6)]
		// A SETEXT heading, promoted above. Its prose is an ordinary paragraph run and
		// may be several lines, so it joins on exactly the terms `.Para` does -- and
		// the run md_para_bounds handed back reaches past the underline, so `e.end`
		// and `e.next` clear it and no rule is drawn beneath the heading. An ATX
		// heading has `setext == 0` and never calls this.
		if setext > 0 {md_join_run(doc, &e, p, line_end, buf[:])}
	case .Quote:
		base_col = g_theme[.Md_Quote]
		e.indent = f32(e.cls.level) * m.quote_inset
		e.above, e.below = m.quote_above, m.quote_below
		// A lazily continued quote: the unmarked prose lines below this one carry
		// no `>` and md_classify calls each of them `.Para`, but CommonMark says
		// they are this quote. The kind, the level and so the INDENT and the bar
		// count are this line's own, taken from md_classify above and untouched by
		// the join -- which is the point of expressing the continuation as an
		// EXTENT rather than as a kind a continuation line inherits. Nothing here
		// re-derives them.
		md_join_run(doc, &e, p, line_end, buf[:])
	case .List:
		// THE PROSE IS THE ANCHOR AND THE MARKER HANGS OFF IT, which is the reverse
		// of what this did. Obsidian positions the item's CONTENT -- `ul > li
		// { margin-inline-start: 3ch }`, then --list-indent (2.25em) per level
		// below -- and floats the bullet back out of it by 0.8em
		// (`.list-bullet { margin-inline-start: -0.8em }`).
		//
		// Ours put the MARKER at the nesting depth and pushed the prose a whole
		// further indent step right, so a bullet sat almost a tab from the words it
		// belongs to, and every nested level compounded it. Same two numbers, one
		// producer, opposite sense.
		// LEVEL IS 0-BASED -- md_list returns `depth = leading spaces / 2`, so a
		// top-level item is 0. Hence `list_indent + level * list_step` and not
		// `level * list_indent`: EVERY item gets Obsidian's 3ch, and each nesting
		// level adds --list-indent (2.25em) on top, which is how the cumulative CSS
		// indent of a `ul` inside an `li` comes out.
		e.indent = m.list_indent + f32(e.cls.level) * m.list_step
		// A NESTED ORDERED item steps by 3ch, not --list-indent: Obsidian measures an
		// <ol> inside an <li> at 25.9 px past its parent's text where a nested <ul> is
		// 36 (6dr; `ol > li` carries the same 3ch margin a top-level item does).
		if e.cls.level > 0 && len(e.cls.bullet) > 0 && e.cls.bullet[0] >= '0' && e.cls.bullet[0] <= '9' {
			e.indent = m.list_indent * 2 + f32(e.cls.level - 1) * m.list_step
		}
		// Both come out of here, so md_block_draw has no expression of its own to
		// keep in step. No `below`: an item's air is its own
		// padding (m.list_pad, applied after shaping), and items touch.
		if e.cls.task {
			// The checkbox is wider than a bullet glyph, so it hangs by its own
			// width plus the same 0.8em gap the bullet leaves between mark and text.
			// 1.5 box widths left of the text: Obsidian's 16 px box sits 24 px left of
			// the prose (x 1.9 against 25.9 at 16 px, measured -- 6dr).
			e.marker = max(0, e.indent - m.task_box * 1.5)
		} else {
			e.marker = max(0, e.indent - m.list_hang)
			// An ORDERED marker is Chromium's decimal ::marker, "1. " -- the number, its
			// period and a space -- set flush against the text. A fixed 0.8 em hang put
			// a two-glyph "1." right up against the prose ("1.first"), seen in the 6dr
			// side-by-side and invisible to the comparer, which has no ::marker box.
			if b := e.cls.bullet; len(b) > 0 && b[0] >= '0' && b[0] <= '9' {
				w := plat.text_advance(gfx, t, ' ', md_bullet_px(m), .Body)
				for r in b {w += plat.text_advance(gfx, t, r, md_bullet_px(m), .Body)}
				e.marker_w = w
				e.marker = md_number_x(&e)
			}
		}
		if e.cls.task_done {base_col, mute = md_task_prose_style(true)}
		// A lazily continued list item, on exactly the same terms as .Quote above:
		// `indent`, `marker`, `bullet` and the task box are all this line's own and
		// the join only lengthens the text they sit beside. This is what puts a
		// wrapped item's second line under the first instead of at indent 0 as a
		// stray paragraph.
		//
		// The task checkbox is unaffected by where this call sits: `cls.task` and
		// `cls.task_done` were decided by md_classify, above the switch, off the
		// marker line's own content. md_join_run rewrites `cls.content` and nothing
		// else, so a `[x]` in a continuation line cannot become a checkbox.
		md_join_run(doc, &e, p, line_end, buf[:])
	case .Para:
		e.below = m.para_below
		// Join the run. CommonMark's paragraph model: consecutive prose lines are
		// ONE paragraph, re-flowed to the pane, with a space at each break -- which
		// is also the fix for "the preview does not always respect spaces", since
		// the space at the join is the one that was missing (there was no join).
		md_join_run(doc, &e, p, line_end, buf[:])
	case .Front_Matter:
	}
	// Containers: indent, marker and wrap width from the path (markdown_containers.odin).
	measure -= md_cont_geometry(&e, m, &base_col, &lead, &px)
	e.wrap_w = measure

	// --- spans ---------------------------------------------------------------
	sb := strings.builder_make(context.temp_allocator)
	draft := make([dynamic]Md_Draft_Span, 0, 8, context.temp_allocator)
	// .Table only: one entry per fitted column, the index in `draft` where that
	// column's spans END. Recorded while drafting because the flat
	// plat.Shape_Span array the columns must subslice does not exist yet.
	tcol_end := make([dynamic]int, 0, MD_TABLE_MAX_COLS, context.temp_allocator)
	if e.cls.kind == .Table {
		// A separator row draws as a rule and no text at all (the old
		// md_draw_table_row did the same), so it drafts nothing and takes its height
		// from the empty-block fallback at the end of this proc -- one mono row at
		// m.table, which is what fallback_set is for.
		if !e.cls.is_sep {
			cells := md_split_cells(e.src, context.temp_allocator)
			for ci in 0 ..< len(e.tcols) {
				// A row with fewer cells than the block has columns contributes an
				// EMPTY column, not a missing one: the columns are the block's, so
				// every row must offer the same number of them or the spans and the
				// geometry would index differently.
				cell := cells[ci] if ci < len(cells) else ""
				for run in md_inline(cell, is_shadow(doc)) {
					if len(run.text) == 0 {continue}
					st := md_run_styles(run)
					off := strings.builder_len(sb)
					strings.write_string(&sb, run.text)
					d := Md_Draft_Span {
						off   = off,
						len   = len(run.text),
						style = st,
						color = md_run_color(run, base_col, mute),
					}
					// Obsidian's faces (md_table_face): the ONE producer the column fit
					// measured in, so a cell at its natural width never wraps.
					d.px, d.set = md_table_face(t, m, run, e.cls.tbl_first)
					d.raw = run.html_src
					md_inline_box(&d, m) // the same padding md_table_px measured the column with
					if .Link in st {
						d.url_off = strings.builder_len(sb)
						d.url_len = len(run.url)
						strings.write_string(&sb, run.url)
					}
					md_split_bare_links(&draft, d, run.text, !is_shadow(doc))
				}
				append(&tcol_end, len(draft))
			}
		}
	} else if e.cls.kind == .Fence_Body && fence_lex != nil {
		fsrc := e.src[e.cont_off:] // a fence inside a container starts after its prefix
		// Syntax colors inside a fenced block: one span per token, all on the
		// mono face at the code size. The lexer's outgoing state is carried to
		// the next block, and is part of that block's cache key.
		toks: [128]base.Token
		nt, st := fence_lex(transmute([]u8)fsrc, fence_state, toks[:])
		e.out_state = st
		cut := 0
		emit :: proc(sb: ^strings.Builder, draft: ^[dynamic]Md_Draft_Span, s: string, col: [4]f32, px: f32, set: plat.Font_Set) {
			if len(s) == 0 {return}
			off := strings.builder_len(sb^)
			strings.write_string(sb, s)
			append(draft, Md_Draft_Span{off = off, len = len(s), color = col, px = px, set = set})
		}
		cset := md_code_set(t)
		for i in 0 ..< nt {
			tk := toks[i]
			if tk.start > cut {emit(&sb, &draft, fsrc[cut:tk.start], base_col, px, cset)}
			hi := min(tk.start + tk.len, len(fsrc))
			if r, ok := token_role(tk); hi > tk.start {emit(&sb, &draft, fsrc[tk.start:hi], g_theme[r] if ok else base_col, px, cset)}
			cut = hi
		}
		if cut < len(fsrc) {emit(&sb, &draft, fsrc[cut:], base_col, px, cset)}
	} else if e.cls.kind == .Fence_Body {
		fsrc := e.src[e.cont_off:]
		// A FENCE BODY WITH NO LEXER: one raw span, on the mono face, with no
		// inline parsing at all.
		//
		// Without this it fell through to the general branch below, which does two
		// wrong things to code. It runs md_inline over it, so `**x**` inside a code
		// block rendered as emphasis and its asterisks disappeared -- markdown does
		// not apply inside a fence, and the whole point of one is that the bytes are
		// shown as written. And it takes its face from md_run_set, which answers
		// .Body for a run with no .Code style, so the text came out in the
		// PROPORTIONAL body face. Inline code was unaffected (md_run_set answers
		// .Doc for .Code), which is why the two disagreed inside one document.
		//
		// So the split was: a fence whose language HAS a lexer -> mono and colored,
		// because the branch above emits .Doc per token; a fence whose language does
		// not -> proportional, and quietly re-parsed as prose.
		//
		// NOTE FOR THE SWEEP'S DIAGNOSIS, which named `fallback_set`: that variable
		// is real and it did default to .Body, but it is read at exactly one place
		// (the empty-block height fallback), so setting it does NOT fix this. It is
		// set correctly in the .Fence_Body case now and this is the change that
		// makes code look like code. Reading the symptom off the source found the
		// right block and the wrong line.
		//
		// e.src (past any container prefix), not e.cls.content, matching the lexer branch above: both want the
		// raw line exactly as written, including its leading whitespace.
		off := strings.builder_len(sb)
		strings.write_string(&sb, fsrc)
		append(&draft, Md_Draft_Span{off = off, len = len(fsrc), color = base_col, px = px, set = md_code_set(t)})
	} else if emb, is_emb := md_embed_of(e.cls.content); is_emb && e.cls.kind == .Para {
		// A standalone embed (P2 notes, item 1 images): md_embed_layout drafts what
		// the block shows -- nothing for an image (the texture is drawn), a centered
		// muted notice for a missing/remote/undecodable one, the note's name for a
		// note -- and sets the geometry fields md_block_draw and the height read.
		md_embed_layout(&e, doc, m, emb, &sb, &draft, measure)
	} else if inner, is_math := md_math_block(e.cls.content); is_math && e.cls.kind == .Para {
		// A `$$ ... $$` display-math block (P10): its SOURCE, in the code face on the
		// code background, under a small muted "math" label -- the block kind kept
		// (e.label) so a renderer can take it over later. A paragraph, not a fence:
		// md_fence_seed reads the lexer's fence state, which knows nothing of `$$`, so
		// a `$$` fence scrolled into from below would have its CLOSER open a fence
		// that ran to the end of the file -- the bug md_fence_seed exists for.
		e.label = "math"
		e.indent = m.fence_pad_x
		e.above, e.below = m.fence_above, m.fence_below
		lead = m.body_lead
		lab := md_block_label_span(&sb, e.label, m)
		append(&draft, lab)
		off := strings.builder_len(sb)
		strings.write_string(&sb, inner)
		append(&draft, Md_Draft_Span{off = off, len = len(inner), color = g_theme[.Md_Code], px = m.code, set = md_code_set(t)})
	} else {
		content := e.cls.content
		// No h6 CAPS (MD-05, 2026-12-09). The design asked for it to tell h6 from h5, but
		// it uppercased the source BEFORE md_inline, so a link's URL and an inline
		// code span inside an h6 were uppercased too -- Ctrl+click opened the wrong
		// page. And Obsidian, which the preview now matches, keeps an
		// h6's case: it is told from h5 by size and weight (620 vs 600), which T6's
		// type scale carries.
		for run in md_cont_inline(md_inline(content, is_shadow(doc)), doc) {
			if len(run.text) == 0 {continue}
			st := md_run_styles(run)
			if e.cls.kind == .Heading || e.cls.ctitle {st += {.Bold}} // a heading (or callout title) is never regular weight
			col := md_run_color(run, base_col, mute)
			// A heading keeps its OWN color through emphasis. md_run_color repaints a bold run Text_Bright and an italic run
			// Md_Italic, which is the exact base-color override batch 17 removed
			// from headings -- it survived in this sub-case because the run is
			// handed to md_run_color unmodified, so `run.bold` still wins over the
			// Md_Heading base. Deliberate, not incidental: a heading is already at
			// weight 700 at every level, so `**bold**` inside one has no face
			// change left to make and the color was carrying emphasis on its own,
			// which is the "color alone" the UI design item 18 rejects. Browsers
			// do the same -- <strong> inside <h1> inherits the heading's color and
			// its weight. Code, links and strikethrough still override, because
			// each of those is saying something a heading is not: a code face, an
			// affordance, a deletion.
			if (e.cls.kind == .Heading || e.cls.ctitle) && !run.code && !run.link && !run.strike {col = base_col}
			off := strings.builder_len(sb)
			strings.write_string(&sb, run.text)
			d := Md_Draft_Span {
				off   = off,
				len   = len(run.text),
				style = st,
				color = col,
				px    = m.code if st & {.Code, .Kbd, .Math} != {} else px,
				set   = md_heading_set(t, e.cls.level) if e.cls.kind == .Heading && st & {.Code, .Kbd, .Math} == {} && .Italic not_in st else md_run_set(t, st),
			}
			d.raw = run.html_src
			md_inline_box(&d, m) // inline padding: code, kbd, math chips, the external-link icon
			md_cont_span(&d, run, m) // Obsidian highlight / tag / footnote ref
			if .Link in st || run.wiki {
				// What a click opens: a link's address, a wikilink's target.
				d.url_off = strings.builder_len(sb)
				d.url_len = len(run.url)
				strings.write_string(&sb, run.url)
			}
			md_split_bare_links(&draft, d, run.text, !is_shadow(doc))
		}
	}

	// One owned allocation for every span's text and url; the slices below index
	// into it, so nothing here points at the temp arena.
	e.store = strings.clone(strings.to_string(sb))
	e.shape = make([]plat.Shape_Span, len(draft))
	e.spans = make([]Md_Span, len(draft))
	for d, i in draft {
		e.shape[i] = {text = e.store[d.off:d.off + d.len], px = d.px, set = d.set, rise = d.rise, box = d.box, pad_l = d.pad_l, pad_r = d.pad_r}
		e.spans[i] = {style = d.style, color = d.color}
		if d.url_len > 0 {e.spans[i].url = e.store[d.url_off:d.url_off + d.url_len]}
	}
	// A copy's TAB between two cells, on the last span of every column but the
	// last -- a COLUMN's end, not every span's: a cell holding `**a** b` is two
	// spans, and a tab between them put half a cell in the next spreadsheet column.
	// An empty column ends where the one before it did, so its tab lands on the same
	// span; the empty columns before the first span put theirs in front of it.
	if e.cls.kind == .Table && !e.cls.is_sep && len(e.spans) > 0 {
		for ci in 0 ..< len(tcol_end) - 1 {
			j := tcol_end[ci] - 1
			sep := &e.spans[j].after if j >= 0 else &e.spans[0].before
			sep^ = md_tabs[:min(len(md_tabs), len(sep) + 1)]
		}
	}

	if e.cls.kind == .Table {
		// Each column shaped in ITS OWN width, at the block's fitted geometry, and
		// merged into one Shaped whose line slots are the per-line max over the
		// columns. So the row's height is the tallest cell's, produced once by the
		// shaper, and consumed by md_block_admit and by md_walk's advance through
		// `e.h` below like every other kind's.
		cols := make([]plat.Shape_Column, len(e.tcols), context.temp_allocator)
		lo := 0
		for i in 0 ..< len(e.tcols) {
			hi := tcol_end[i] if i < len(tcol_end) else lo
			al := plat.Shape_Align.Left
			if tcache != nil && i < tcache.ncols {
				switch tcache.align[i] {
				case .Left:
					al = .Left
				case .Center:
					al = .Center
				case .Right:
					al = .Right
				}
			}
			cols[i] = {spans = e.shape[lo:hi], x = e.tcols[i].x, w = e.tcols[i].w, align = al}
			lo = hi
		}
		// Lines at Obsidian's 1.3 em pitch; the cell padding and the row border
		// (md_table_lead's 9 px) once per ROW, half above and half below, so a
		// wrapped cell's lines sit 20.8 px apart rather than a whole row apart.
		line := md_table_line(m)
		e.sh = plat.shape_columns(gfx, t, cols, line, css_leading = true)
		rpad := (lead - line) * 0.5
		md_shaped_pad(&e.sh, rpad, rpad)
	} else if e.embed_msg {
		// A notice is CENTERED in the column (Obsidian's .file-embed.mod-empty*), at
		// 1.5 of its own size, inside 8 px of padding above and below: 37 px at 14.
		cols := [1]plat.Shape_Column{{spans = e.shape, x = 0, w = max(1, measure - e.indent), align = .Center}}
		e.sh = plat.shape_columns(gfx, t, cols[:], md_embed_px(m) * 1.5, css_leading = true)
		md_shaped_pad(&e.sh, md_embed_pad(m), md_embed_pad(m))
	} else {
		e.sh = plat.shape_spans(gfx, t, e.shape, max(1, measure - e.indent), lead, css_leading = true)
		if e.embed.kind == .Note {md_shaped_pad(&e.sh, md_embed_pad(m), md_embed_pad(m))} // the note box's padding
		// A list item's TOP padding, applied to the SHAPED result so every consumer --
		// draw, hit-test, span boxes, the marker, the dump -- reads one geometry. The
		// BOTTOM padding is not the block's: Obsidian pads an <li> once, below
		// everything the item holds (a continuation paragraph, a fence, a nested
		// list), so md_walk adds it where the item CLOSES (md_cont_items_closed).
		if e.cls.kind == .List {md_shaped_pad(&e.sh, m.list_pad, 0)}
	}
	e.boxes = md_span_boxes(gfx, t, &e.sh, e.shape, context.allocator)
	// THE height, read back rather than assumed: Shaped.height is the SUM of the
	// per-line boxes, and a line box is clamped UP to its own face's ascent +
	// descent (Georgia's is 1.136 em), so the leading asked for above is a floor
	// and not an answer. An empty block still owes one line.
	e.h = e.sh.height
	// An image is its own height plus the 6 px the inline <img> leaves under it on
	// the paragraph's baseline (Obsidian: a 120x80 image's <p> is 86 high). A
	// decode still in flight holds a notice-sized box until it lands.
	if e.embed.kind == .Image && !e.embed_msg {
		e.h = e.img_h + 6 if e.img_h > 0 else md_embed_px(m) * 1.5 + 2 * md_embed_pad(m)
		// A dropped spacer (the HTML reader's 2 x 2 px or less) is a hairline, not 0,
		// for the reason the table separator below is: every block advances > 0.
		if e.img_drop {e.h = hairline()}
	}
	// FOOTGUN, not a bug today: shape_run's last argument is its PERSISTENT
	// allocator (shape.odin:184), and this call passes context.temp_allocator for
	// it -- so the returned Shaped's glyphs and line_boxes land on whatever temp
	// arena is active, which during a resize repaint is resize_temp_begin's
	// per-invocation arena. Benign here because only .line_h is read and the rest
	// of the Shaped value is discarded; plat.shaped_free on a value built this way
	// would `delete` temp-arena memory through the heap allocator instead. This is
	// also the real mechanism behind the third trap site in the RESIZE_TEMP_BLOCK
	// writeup above: shape.odin:397 indexes `boxes`, which is allocated on the
	// CALLER-SUPPLIED allocator (shape_spans' `allocator` param), not on a stray
	// temp `make` inside shape.odin itself -- so a caller that hands shape_spans a
	// resize-scoped temp allocator and then persists the result has the exact same
	// footgun as this line, just with the roles reversed.
	//
	// A second, load-bearing consequence of the growing-arena fix: resize_temp_end
	// calls arena_destroy, which returns the block to the HEAP -- unlike the old
	// shared @(static) buffer, which stayed mapped for the process's life. Any
	// pointer that escapes a resize repaint's temp arena and gets dereferenced
	// later is therefore now a REAL use-after-free (freed, unmapped memory) rather
	// than a stale-but-still-readable value. Nothing here escapes: Md_Layout's
	// persisted fields (e.store, e.shape, e.spans, e.boxes above) are all built on
	// context.allocator and md_layout_free deletes them through the same, so this
	// is clean today -- but it is an invariant nothing enforces, only audits.
	// A TABLE SEPARATOR ROW COLLAPSES TO A HAIRLINE.
	//
	// It drafts no text, so it fell to the empty-block fallback and took a whole
	// mono line -- an empty band between the header and the body wide enough to
	// read as a missing row. The design's card has no separator row at all: the body
	// starts directly under the header band, and the band's own color change is
	// the boundary.
	//
	// A hairline rather than 0: this height feeds the scroll/admit arithmetic, and
	// a zero-height block is a shape nothing else in the pass produces. One pixel
	// is invisible and keeps every "how far did this block advance" answer > 0.
	if e.cls.kind == .Table && e.cls.is_sep {
		e.h = hairline()
	}
		if e.h <= 0 {e.h = plat.shape_run(gfx, t, " ", px, measure, lead, fallback_set, context.temp_allocator, true).line_h}
	// h1 and h2 carry a rule (9.2 item 1). It is part of the block's OWN height,
	// not decoration painted after it: a rule drawn at the block's bottom edge
	// while the height stopped above it is a row of pixels the admit decision
	// never budgeted for, which on the last block of a pane is a line painted
	// on the status bar. Same single-producer rule as everything else here --
	// md_block_draw derives the rule's y from this h, it does not add its own.
	if e.cls.kind == .Heading && md_head_rules(e.cls.level) {e.h += hairline()}
	return
}

// Package-visible so mdjointest can assert on a built layout without a window.
// Gives the test a `p` and a real `line_end`/`line` without duplicating
// md_line_at's cap handling.
//
// It does NOT snap `p`, deliberately: md_block_start_at is what every production
// resolver runs a byte through before a walk may enter there, so a test that
// wants "the block containing byte B" must snap first, exactly as md_anchor_walk
// and md_block_at_byte do. Handed a mid-paragraph byte, this builds the block
// md_layout_build builds for that entry -- which, by the `ps == p` refusal in the
// `.Para` case, is the unjoined single line.
// One entry per block the walk emits, flattened for a test: the gap ABOVE it and
// its own height, which together are the only two numbers the vertical rhythm is
// made of. Exposed because Md_Walk_Block and md_walk are file-private and should
// stay that way -- this hands back a plain shape rather than opening the walk's
// own type up to the program layer.
//
// The distance between two blocks on screen is a SUM over this slice (a blank
// line contributes a gap and no height), so a test that wants to assert about
// spacing has to walk it rather than read a metric back out of Md_Metrics.
Md_Block_Gap :: struct {
	kind:    Md_Kind,
	gap:     f32, // collapsed space above this block
	h:       f32,
	content: string, // joined text, for naming a block without counting indices
}

md_block_gaps_for_test :: proc(gfx: ^plat.Gfx, t: ^plat.Text, doc: ^Document, m: ^Md_Metrics, allocator := context.temp_allocator) -> []Md_Block_Gap {
	blocks := make([]Md_Walk_Block, 64, context.temp_allocator)
	n, _, _ := md_walk(gfx, t, doc, m, m.measure, 0, max(int), 0, max(f32), blocks)
	out := make([]Md_Block_Gap, n, allocator)
	for i in 0 ..< n {
		b := blocks[i]
		out[i] = {kind = b.lay.cls.kind, gap = b.gap, h = b.h, content = b.lay.cls.content}
	}
	return out
}

md_layout_build_for_test :: proc(gfx: ^plat.Gfx, t: ^plat.Text, doc: ^Document, m: ^Md_Metrics, p: int, measure: f32) -> Md_Layout {
	buf: [RENDER_LINE_CAP]u8
	line, lend, _ := md_line_at(doc, p, buf[:])
	return md_layout_build(gfx, t, doc, m, p, lend, line, {}, nil, {}, measure)
}

// The same, but with the fence state THREADED FROM BYTE 0 the way md_walk
// threads it, so a block inside a fence classifies as `.Fence_Body` and carries
// the opening fence's lexer.
//
// A separate procedure rather than a change to the one above, which hands
// `in_fence = false` unconditionally: every existing caller builds a block that
// is not in a fence, and quietly making them all thread would change what those
// tests are testing. This one exists because a test that wanted a fence body got
// a `.Para` and asserted happily about it.
//
// THREADED, not md_fence_seed'd, and the difference is the whole point. The seed
// is for entering a document partway down: it recovers `in_fence` from the lexer
// state, then asks lex_index_fence_open for the opening line so it can recover
// the LEXER too -- and that index is built by a background pass which a
// freshly-made test document does not have, so the seed answers
// `(true, nil)`. A test built on it therefore exercises the no-lexer path
// whatever language the fence names, and a "control" case meant to prove the
// lexer path still works passes for the wrong reason. md_walk itself never has
// this problem: it takes `out_lex` from the `.Fence_Open` block it just built.
md_layout_build_fenced_for_test :: proc(gfx: ^plat.Gfx, t: ^plat.Text, doc: ^Document, m: ^Md_Metrics, p: int, measure: f32) -> Md_Layout {
	buf: [RENDER_LINE_CAP]u8
	in_fence, fence_lex := Md_Fence{}, Lexer_Proc(nil)
	fence_state := base.Lex_State{}
	q := 0
	for q < p && q <= doc.pt.length {
		line, lend, _ := md_line_at(doc, q, buf[:])
		lay := md_layout_build(gfx, t, doc, m, q, lend, line, in_fence, fence_lex, fence_state, measure)
		// EVERY field is read before the free. md_layout_free ends with `e^ = {}`,
		// so `lay.next` afterwards is 0 and this loop never advances -- which is a
		// hang, not a wrong answer, and cost one 7-minute timeout to notice.
		next := lay.next
		in_fence, fence_lex, fence_state = lay.out_fence, lay.out_lex, lay.out_state
		md_layout_free(&lay)
		// A block that does not advance would hang the loop just as surely; blocks
		// tile the document, so this is belt and braces over a bound that already
		// holds.
		if next <= q {break}
		q = next
	}
	line, lend, _ := md_line_at(doc, p, buf[:])
	return md_layout_build(gfx, t, doc, m, p, lend, line, in_fence, fence_lex, fence_state, measure)
}

// The cached layout for the block at `p`, building it if no slot holds one.
// Round-robin replacement, like md_table_ensure's four slots and for the same
// reason: a viewport walk touches its blocks top to bottom, so anything that
// evicts the block it is about to need again next frame turns the cache into a
// cost.
@(private = "file")
md_layout_ensure :: proc(
	gfx: ^plat.Gfx,
	t: ^plat.Text,
	doc: ^Document,
	m: ^Md_Metrics,
	p, line_end: int,
	line: string,
	in_fence: Md_Fence,
	fence_lex: Lexer_Proc,
	fence_state: base.Lex_State,
	measure: f32,
	in_ctx: Md_Ctx = {},
) -> ^Md_Layout {
	when NEWTPAD_TESTS {start_crash_here("layout")}
	// Allocated on the first preview pass and never before: a document that is
	// never previewed pays nothing, which is most of them.
	if doc.md_layout == nil {doc.md_layout = make([]Md_Layout, MD_LAYOUT_SLOTS)}
	for &e in doc.md_layout {
		if !e.valid || e.start != p {continue}
		if e.measure != measure || e.px != m.s || e.ui_scale != m.ui_scale || e.theme != m.theme || e.faces != m.faces {continue}
		if e.in_fence != in_fence || e.fence_lex != fence_lex || e.fence_state != fence_state {continue}
		if e.in_ctx != in_ctx {continue} // the same line reads differently in other containers
		// An image block waits on its decode, and a decoded one on its texture staying cached.
		if e.img_wait && e.img_gen != g_md_img_gen {continue}
		if e.img_key != "" && md_img_lay_again(e.img_key) {continue}
		if md_layout_extern_dep(&e) {
			if e.revision != doc.revision {continue}
		} else {
			// The extent this block would have RIGHT NOW. For the joining kinds
			// that is a function of the lines BELOW it, which `line` cannot
			// witness -- so asking md_join_end is what stops a block cached while
			// single-line from surviving the append that should have joined it.
			// Same producer md_join_run builds from; see its comment.
			// A promoted setext heading never reaches here: md_join_run marks it
			// multiline, so md_layout_extern_dep sent it down the revision-keyed
			// branch above. Which is required, not incidental -- its kind is
			// `.Heading`, which md_kind_joins refuses, so this line would hold it
			// at `line_end` and cache it across an edit to its own underline.
			want_end := line_end
			if md_kind_joins(e.cls.kind) {want_end, _ = md_join_end(doc, p, line_end)}
			// `e.end != want_end` is NOT redundant with `e.src != line`: md_pass
			// strips the trailing \r, so a CRLF -> LF conversion leaves `src`
			// identical and every extent one byte shorter. See MD_LAYOUT_SLOTS.
			if e.src != line || e.end != want_end {continue}
		}
		e.used = md_layout_pass
		return &e
	}
	slot := md_layout_slot(doc)
	md_layout_free(slot)
	slot^ = md_layout_build(gfx, t, doc, m, p, line_end, line, in_fence, fence_lex, fence_state, measure, in_ctx)
	md_cont_finish(doc, m, slot, line_end, in_fence) // containers: out-context, callout padding
	slot.used = md_layout_pass
	return slot
}

// Package-visible so mdjointest can assert on md_layout_ensure's CACHE, not
// just on what md_layout_build produces once. Same shape as
// md_layout_build_for_test: derive `line`/`line_end` from `p` so the caller
// only has to supply a byte offset.
md_layout_ensure_for_test :: proc(gfx: ^plat.Gfx, t: ^plat.Text, doc: ^Document, m: ^Md_Metrics, p: int, measure: f32) -> ^Md_Layout {
	buf: [RENDER_LINE_CAP]u8
	line, lend, _ := md_line_at(doc, p, buf[:])
	return md_layout_ensure(gfx, t, doc, m, p, lend, line, {}, nil, {}, measure)
}

// The slot a new layout goes in: an empty one, else the LEAST RECENTLY USED
// entry.
//
// Round-robin -- what md_table_ensure's four slots use, and what this started
// as -- has a hole that only shows once the table is full of entries from
// earlier configurations. A pass that must rebuild one block takes the next
// slot round; if that slot holds a live entry for a block FURTHER DOWN THE SAME
// PASS, that block then misses too, rebuilds, and takes the slot after it.
// Measured on a six-block fixture with 128 slots: a one-byte edit to one line
// rebuilt TWO blocks, the edited one and whichever neighbor its replacement
// landed on. LRU picks a stale entry from an old width or zoom instead, which
// is exactly what should go.
//
// LRU is the WHOLE fix, and that is worth stating because this procedure used to
// carry a second one -- an explicit `e.used == md_layout_pass {continue}` guard,
// commented as what kept a live entry from being evicted. Under LRU it can never
// select one: `used` is stamped with the current pass id on every hit and every
// build, so a live entry holds the MAXIMUM `used` in the table and is chosen only
// when every entry is live -- in which case the guard skips them all and the
// `max(best, 0)` fallback returns slot 0, which is exactly where the unguarded
// scan lands too. It was dead code crediting itself with the fix.
//
// If every slot was used by this pass -- a viewport with more than
// MD_LAYOUT_SLOTS blocks in it -- there is nothing evictable that is not also
// needed, and slot 0 goes. That thrashes, bounded and correctly; the fix if it
// ever matters is more slots, not a cleverer policy.
@(private = "file")
md_layout_slot :: proc(doc: ^Document) -> ^Md_Layout {
	best := -1
	for &e, i in doc.md_layout {
		if !e.valid {return &e}
		if best < 0 || e.used < doc.md_layout[best].used {best = i}
	}
	return &doc.md_layout[max(best, 0)]
}

// The preview pane's content box, for the mode the document is actually in.
//
// ONE producer, read by markdown_draw, by markdown_links and by main.odin's own
// call sites. The draw and the hit-test must agree about where the pane is down
// to the pixel or the link seam is broken before either of them starts, and
// "both call sites evaluate the same expression" is not the same promise as
// "there is one expression".
// How far above the editor's first row the preview pane starts: the editor's
// top padding less the preview's own. Whole pixels, like both of them.
md_pane_lift :: proc() -> f32 {
	return max(0, TEXT_MARGIN_Y - f32(int(MD_PANE_TOP_96 * UI_SCALE + 0.5)))
}

md_pane_box :: #force_no_inline proc(doc: ^Document, winw, winh, split_frac: f32) -> (x0, x1, ytop, ybot: f32, ok: bool) {
	if doc == nil || doc.kind != .Text {return}
	switch doc.md_mode {
	case .Off:
		return
	case .Preview:
		x0 = TEXT_MARGIN_X
	case .Split:
		x0 = doc_editor_right(doc, winw, split_frac) + TEXT_MARGIN_X
	}
	x1 = winw - SCROLLBAR_W
	ytop, ybot = doc_content_box(doc, winh)
	// The editor's top padding grew to 20 in Hearth batch 9c; the preview keeps
	// the 16 it was matched to Obsidian with (doc.odin, MD_PANE_TOP_96).
	ytop -= md_pane_lift()
	return x0, x1, ytop, ybot, x1 > x0
}

// Does the preview pane own the column at `mx`? True for every x in .Preview
// mode and for the right half in .Split.
//
// The dispatch is BY PANE, not by mode, and that is the point: in Split both
// models are on screen at once, the editor pass draws full-window width (the
// preview repaints over it), so an editor link hit is only meaningful left of
// the divider. Reads md_pane_box, so it cannot disagree with where the preview
// was actually drawn.
md_pane_owns :: proc(doc: ^Document, winw, winh, split_frac, mx: f32) -> bool {
	x0, x1, _, _, ok := md_pane_box(doc, winw, winh, split_frac)
	if !ok {return false}
	return mx >= x0 - TEXT_MARGIN_X && mx < x1 + SCROLLBAR_W
}

// THE SINGLE PRODUCER of the preview's content origin and content width, inside a
// pane spanning [x0, x1]. The draw, the hit-test, the link rects, the scroll
// context and the selection all read this and nothing re-derives either number.
//
// The padding is measured from the PANE's own left edge, which is
// `x0 - TEXT_MARGIN_X` (both call sites hand this the margin already added), so
// the preview gets its inset without either of them having to know that.
//
// C7 changed both halves of what this returns.
//
// THE WIDTH IS NOW THE COLUMN, NOT THE PANE, and the per-kind 72ch cap that used
// to live in md_layout_build is gone with it. That cap existed because the design's
// measure was a PROSE rule that could not be applied to tables -- the owner, live use
// 2026-08-05: squeezing a four-column table into 72ch makes every cell wrap more,
// which is the opposite of what a measure is for. Under .Full there is no cap at
// all, so a table gets the whole pane exactly as that fix intended; under the
// other three the reader has ASKED for a column, and a table inside it belongs
// inside it, which is what a browser does with a max-width container and what
// Obsidian does with `.is-readable-line-width`.
//
// That also disposes of the cache-key hazard the old comment here warned about --
// "keyed on the capped value, a table's layout would not invalidate when the pane
// grew from 100ch to 140ch". It could not, because the width the layout USED
// (capped) was not the width the key HELD (the pane). They are the same number
// now. Under .Full the column tracks the pane, so growing it moves the key;
// under a bound column the layout genuinely should not change, because the
// reader's chosen column did not.
//
// So no new cache-key term is needed, and that is worth stating because it looks
// like one would be: .Full and .Left at a pane narrower than `measure` produce
// the same origin AND the same width, which means they are the same layout and
// SHOULD share an entry. .Left and .Center at a wide pane produce the same width
// and different origins -- also the same layout, since an origin cannot change
// where text wraps, and the origin is not baked into one.
// THE COLUMN CONTROL'S GEOMETRY -- one producer, read by the draw, the hover and
// the click (the project rules one-layout rule).
//
// Four square cells in the pane's top-right corner. Obsidian puts its own
// in-content controls there, and it is the corner that does not move when the
// pane's left edge does -- which is exactly what happens in Split as the divider
// is dragged, and why ui.segmented_layout places from its RIGHT edge.
//
// It is drawn only while the pointer is over the pane (see md_column_control_shown)
// and hit-tested unconditionally. A control that becomes clickable only after a
// hover has registered loses the first click of every interaction; one that is
// always painted is chrome over the content, which principle 2 spends the screen
// on the document instead. Obsidian makes the same trade with its copy button
// (`pre:not(:hover) > button.copy-code-button { display: none }`).
MD_COL_CELL_96 :: f32(20)
MD_COL_GAP_96 :: f32(2)
MD_COL_INSET_96 :: f32(6) // from the pane's top-right corner
// Hearth batch 9c: the control is the design's segmented control on a
// floating card. The cells sit in a Bg_Sunk track (padding 2) on a Bg_Raised
// card (padding 4): 6 px between the cells' strip and the card's edge, on every
// side. The CARD is what lines up with the content's right margin now.
MD_COL_TRACK_PAD_96 :: f32(2)
MD_COL_CARD_PAD_96 :: f32(4)

// The control's track and card, from the strip md_column_control laid out. One
// producer for the draw's two surfaces (and the driver's `md.column.card`).
md_column_card :: proc(seg: ui.Segmented) -> (track, card: ui.Rect) {
	t := sx(MD_COL_TRACK_PAD_96)
	c := t + sx(MD_COL_CARD_PAD_96)
	return {seg.x - t, seg.y - t, seg.w + 2 * t, seg.h + 2 * t}, {seg.x - c, seg.y - c, seg.w + 2 * c, seg.h + 2 * c}
}

// The four glyphs, in Md_Column order, so `tag` indexes this directly and the
// mapping from a cell to a state is a cast rather than a switch.
//
// BLOCK ELEMENTS, not letters or arrows, because the thing being chosen is WHERE
// A COLUMN SITS IN A PANE and these draw exactly that: a full-width block, a
// block against the left edge, a narrow one in the middle, one against the right.
// The glyph is a picture of the result rather than a label for it, which is what
// lets four 20px cells say something without a word between them.
//
// Three are Block Elements (U+2588, U+258C, U+2590) and U+25AE is Geometric
// Shapes; all four are present in
// Consolas and Cascadia Mono -- the two faces the chrome ever uses. `≡` for all
// three alignments was the first draft and made Left, Center and Right
// indistinguishable, which is a control that cannot be used without trying it.
md_column_glyphs := [4]string{"█", "▌", "▮", "▐"}

@(optimization_mode = "favor_size")
md_column_control :: proc(m: ^Md_Metrics, text: ^plat.Text, x0, x1, ytop: f32, out: []ui.Button) -> ui.Segmented {
	// The glyphs are measured (centered on their real advance) in the DOCUMENT face:
	// Segoe UI has no Block Elements, and these four are pictures, not words. They
	// stay Consolas until they become line icons (Hearth batch 2 left them).
	h := sx(MD_COL_CELL_96)
	um := chrome_metrics(text, h, 0, 0, chrome_baseline_off(text, h, UI_SMALL_PX, .Doc), .Caption, .Caption, snap = true)
	um.measure = chrome_measure_doc
	// Flush to the same right margin the content uses, so the control lines up
	// with the text under it rather than with the scrollbar.
	// The CARD's right edge (md_column_card: 6 px outside the strip) is on that
	// margin, and its top is the inset from the pane's top.
	card := sx(MD_COL_TRACK_PAD_96) + sx(MD_COL_CARD_PAD_96)
	right := x1 - m.pad - card
	return ui.segmented_layout(right, ytop + sx(MD_COL_INSET_96) + card, sx(MD_COL_CELL_96), sx(MD_COL_GAP_96), md_column_glyphs[:], um, out)
}

md_content_span :: proc(m: ^Md_Metrics, x0, x1: f32) -> (cx, pane: f32) {
	// THE CONTENT BOX NEVER LEAVES [x0, x1], and that bound is not cosmetic:
	// md_preview_pos_at refuses any press with `mx < x0` (its own first line), so
	// content drawn left of x0 is drawn and NOT clickable. The design's 40px left padding
	// hid this -- 40 > TEXT_MARGIN_X's 24, so the origin was always right of x0
	// anyway. Obsidian's margin is 20px, which is less, and taking it from the
	// pane's true edge put the first 4px of every line outside the hit region.
	// The four-state seam check in mdhittest is what caught it.
	//
	// So the left margin is `max(x0, pane_edge + pad)` -- 24px here rather than
	// Obsidian's 20 -- while the right is a true `pad`. Four pixels of asymmetry,
	// against a hit-test gate that would otherwise have to move for every consumer
	// of the pane box. If the two ever need to be exactly equal, the gate is the
	// thing to change, and md_pane_hit (which already widens to `x0 -
	// TEXT_MARGIN_X`) is the shape to change it to.
	pane_l := x0 - TEXT_MARGIN_X // the pane's own left edge, inside x0
	inner_l := max(x0, pane_l + m.pad)
	inner_r := max(inner_l + 1, x1 - m.pad)
	avail := inner_r - inner_l
	column := avail if m.column == .Full else max(1, min(avail, m.measure))
	slack := max(0, avail - column)
	off := f32(0)
	switch m.column {
	case .Full, .Left:
	case .Center:
		off = slack * 0.5
	case .Right:
		off = slack
	}
	cx = inner_l + off
	return cx, column
}

// The UI design 9.1 item 4: "a scroll offset in PIXELS, not lines".
//
// The preview's position is a BLOCK plus a pixel offset into it -- the start
// byte of the block at the top of the pane, and how many pixels of that block's
// SLOT are scrolled above the pane's top edge.
//
// It is not a single pixel count measured from the document's first byte, and
// that is the whole design decision. A pure offset cannot be resolved to a
// position without laying out every block above it, which is exactly the
// failure viewport-first exists to prevent (and exactly the temptation the 2c
// brief names). The block byte is an identity that survives scrolling and costs
// nothing to resolve; the `px` is the sub-block resolution the row grid used to
// deny the preview.
//
// A block's SLOT is the collapsed gap that PRECEDES it plus the block itself,
// so `px` lives in [0, gap + h). The gap is attributed to the block below it,
// not above, because a scroll position inside a gap has to name one block and
// the block below is the one whose glyphs are about to appear.
//
// Consequence, decided deliberately (2c brief, "md_pass applies the first
// visible block's above"): the anchor block's space-ABOVE is drawn, and it is
// now SCROLLABLE rather than a constant inset at the top of the pane. At
// {0, 0} -- the top of the document -- the first block's `above` shows exactly
// as it did under the byte anchor, so 9.3's spacing table is unchanged and so
// is every assertion about it.
Md_Anchor :: struct {
	block: int, // start byte of the block at the top of the pane
	px:    f32, // pixels of that block's slot scrolled above the pane top
}

// Everything md_max_anchor's answer is a function of. Compared whole, so a term
// added to the layout later cannot be forgotten here without the compiler
// noticing the struct changed shape -- and a SCROLL moves none of these, which
// is what makes the cache free in the case that matters.
Md_Max_Key :: struct {
	rev:      u64,
	measure:  f32,
	px:       f32,
	ui_scale: f32,
	pane:     f32,
	// Which faces are loaded. The ceiling is "the anchor at which the document's
	// last block ends at the pane's bottom edge", so it is a function of block
	// HEIGHTS -- and a family change moves every one of them. The layout cache's
	// `theme` term has no counterpart here for the opposite reason: a palette
	// changes color and no height at all.
	faces:    u64,
	valid:    bool,
}

// Everything ONE block's slot height and extent is a function of. Md_Max_Key's
// terms minus `pane` -- a block's own height does not depend on how much of the
// window is showing it -- plus the block itself.
//
// This exists so that the walk which DREW a block is the walk the scrollbar's
// fraction reads, rather than the fraction walking the same blocks again from
// inside render_frame. Measured before it existed (-o:speed, 1085-line file,
// 1340x800, mean of 200 frames): md_preview_frac 3.322 ms against
// markdown_draw's 1.660 -- the thumb's position costing twice the content it
// describes, because md_scroll_frac calls md_scroll_scalar twice and each one
// ran an md_slot_at -> md_anchor_walk with a 24-line run-up and a 256-entry
// Md_Walk_Block array. The project rules: "scroll resolution must not happen inside the
// draw".
Md_Slot_Key :: struct {
	block:    int,
	rev:      u64,
	measure:  f32,
	px:       f32,
	ui_scale: f32,
	faces:    u64,
	valid:    bool,
}

// One block as a walk measured it. `slot_top` is the top of the block's slot --
// the gap that precedes it -- relative to the walk's own start, so the block's
// glyphs begin at slot_top + gap and the slot ends at slot_top + gap + h.
//
// The layout POINTER is carried, not a copy, and that is safe only because
// MD_WALK_BLOCKS == MD_LAYOUT_SLOTS: a walk performs at most one
// md_layout_ensure per slot, every entry it touches is stamped with the current
// md_layout_pass, and md_layout_slot picks the least recently used -- so it
// cannot select an entry this walk is still holding, PROVIDED the walk holds
// fewer than MD_WALK_BLOCKS entries. At exactly MD_WALK_BLOCKS every slot
// shares this pass's stamp and md_layout_slot's `best` search falls through to
// slot 0 -- which the walk holds -- but that walk is already at its own array
// bound (`n < len(out)` in md_walk) and can take no further slot, so the stale
// pointer it hands back is never written through. Bounded and, short of
// raising one constant without the other, unreachable in practice.
// One end of a preview selection (the UI design: "Preview is selectable and
// copyable. Read-only does not mean inert").
//
// `block` is the block's START BYTE in the source, which is what every other
// preview coordinate is keyed on (Md_Anchor, the layout cache, md_table_ensure)
// -- so an edit that moves a block moves its selection with it exactly as it
// moves the scroll anchor, rather than needing its own repair.
//
// `span` indexes the block's SHAPE spans (`lay.shape`), and `off` is a byte
// offset inside that span's text -- which is precisely what plat.Shaped_Glyph
// already records for every glyph it places. The hit-test therefore reads the
// glyph the draw emitted rather than re-deriving a position from advances, which
// is the one-producer rule applied to this seam.
//
// NOT a source byte offset: the rendered text is not the source (`# Heading`
// renders as `Heading`), so a source offset could not name a position in what the
// reader is looking at, which is the thing being selected.
Md_Pos :: struct {
	block: int,
	span:  int,
	off:   int,
}

// Document order. Blocks sort by start byte, then spans within a block, then
// bytes within a span -- the same order md_pass walks and md_sel_text emits, so
// "is this glyph inside the selection" is one comparison and not a special case
// per block.
md_pos_less :: proc(a, b: Md_Pos) -> bool {
	if a.block != b.block {return a.block < b.block}
	if a.span != b.span {return a.span < b.span}
	return a.off < b.off
}

md_pos_eq :: proc(a, b: Md_Pos) -> bool {
	return a.block == b.block && a.span == b.span && a.off == b.off
}

// The selection's two ends in document order. The ANCHOR is where the drag
// started and the CURSOR is where it is now, so either may be the earlier one --
// every consumer wants them ordered and none of them wants to know which was
// which.
md_sel_range :: proc(doc: ^Document) -> (lo, hi: Md_Pos, ok: bool) {
	if doc == nil || !doc.md_sel_on {return {}, {}, false}
	a, b := doc.md_sel_a, doc.md_sel_b
	if md_pos_eq(a, b) {return {}, {}, false} // a bare click selects nothing
	if md_pos_less(b, a) {a, b = b, a}
	return a, b, true
}

// Does the preview hold a selection with any WIDTH? `doc.md_sel_on` alone does
// not answer that: a bare click sets it with both ends equal, which md_sel_range
// then refuses. Exposed because the context menu has to gray Copy out for exactly
// that state, and asking md_sel_range for its `ok` is asking the one producer
// rather than re-deriving the emptiness test beside it.
md_sel_ok :: proc(doc: ^Document) -> bool {
	_, _, ok := md_sel_range(doc)
	return ok
}

md_sel_clear :: proc(doc: ^Document) {
	if doc == nil {return}
	doc.md_sel_on = false
	doc.md_sel_drag = false
	doc.md_sel_a, doc.md_sel_b = {}, {}
}

Md_Walk_Block :: struct {
	start:    int,
	end:      int,
	next:     int,
	slot_top: f32,
	gap:      f32,
	h:        f32,
	lay:      ^Md_Layout,
	// The block's callout closes and closing air -- lay's own, except on a COLLAPSED
	// callout's title, which closes the box itself (md_fold_skip).
	ccloses:  u8,
	ctail:    f32,
	folded:   bool,
}

// Blocks one walk may hold at once. See Md_Walk_Block: this is not a tuning
// knob, it is the layout cache's slot count, and the two must move together.
MD_WALK_BLOCKS :: MD_LAYOUT_SLOTS

// Lines of run-up a walk takes before the block it is resolving.
//
// The collapsed gap ABOVE a block is a function of the block BEFORE it
// (max(prev.below, this.above)), so a walk that starts at the anchor gets the
// anchor's own gap wrong -- it sees no predecessor and falls back to the
// block's own `above`. Measured on a paragraph following a paragraph that is 19
// px at S=24, and it is not a cosmetic error: it makes the anchor's slot a
// different height in different procedures, so scrolling one pixel across a
// block boundary and back landed 19 px from where it started, and the drag's
// inverse stopped agreeing with the map. Every walk that RESOLVES an anchor
// takes this run-up, so the gap is the same number everywhere.
//
// 24 lines is headroom, not a derived bound: the fix above only needs the ONE
// block before the anchor, which is rarely more than a couple of source lines
// away, so 24 is generous margin for that case and nothing more precise than
// "comfortably more than one block usually costs".
//
// It no longer has to CLEAR anything, and clearing things was its other,
// unstated job. Whatever line the run-up lands on, md_runup_start snaps it back
// to a real block start before a walk may begin there, so a paragraph of any
// length and a front-matter card of any size are entered at their own first
// byte rather than wherever 24 lines happened to reach. The paragraph case is
// what forced that (a joined run is unbounded, so no constant could have worked);
// the front-matter case is the one this comment used to record as "an absence of
// a demonstrated defect, not a proof the case is handled" -- md_wheel_selftest's
// 30- and 50-line cards each diverged on exactly one up-step, and with the snap
// they diverge on none. A collapsed blank run longer than 24 lines is the one
// construct still riding on this constant; see md_block_start_at.
MD_RUNUP_LINES :: 24

// Lay blocks out forward from `from`, stopping at `limit_h` pixels of height, at
// `stop_at` bytes, or at a bound -- whichever comes first.
//
// THE viewport-first primitive. Every walk over blocks in this file goes through
// here, and every caller passes a height limit derived from the PANE. There is
// no path that walks to the end of a document: `limit_h` and `len(out)` are both
// hard, and the zero-height bound (MD_MAX_EMPTY_BLOCKS) covers the case a height
// limit cannot see.
//
// `limit_from` is where the height limit starts counting -- the run-up above an
// anchor is not part of the pane's budget and must not eat it.
@(private = "file")
md_walk :: proc(
	gfx: ^plat.Gfx,
	text: ^plat.Text,
	doc: ^Document,
	m: ^Md_Metrics,
	measure: f32,
	from: int,
	stop_at: int,
	limit_from: int,
	limit_h: f32,
	out: []Md_Walk_Block,
) -> (
	n: int,
	total: f32,
	reached: bool,
) {
	if doc == nil {return}
	base_h := f32(0)
	counting := from >= limit_from
	buf: [RENDER_LINE_CAP]u8
	p := clamp(from, 0, doc.pt.length)
	// Seeded from the document's own lexer state at `from`, NOT from `false`: the
	// opening fence can be anywhere above. See md_fence_seed.
	in_fence, fence_lex := md_fence_seed(doc, p)
	// The containers open above `p`, from a bounded look-back (md_ctx_seed). It may
	// also correct `in_fence` for a fence inside a container, which the lexer cannot see.
	cf := in_fence
	ctx := md_ctx_seed_cached(doc, p, &cf)
	if cf != in_fence {in_fence, fence_lex = cf, nil}
	fence_state: base.Lex_State
	// Entered INSIDE a collapsed callout (a run-up or a scrollbar map that landed in
	// its body): jump to the end of the outermost collapsed one -- none of it shows.
	for k in 0 ..< int(ctx.path.n) {
		if !md_cont_folded(doc, ctx.path.e[k]) {continue}
		to, c2, f2 := md_fold_skip(doc, p, ctx, in_fence, ctx.path, k)
		if to != p {p, ctx, in_fence, fence_lex = to, c2, f2, nil}
		break
	}
	// Adjacent margins collapse: the gap between two blocks is the larger of the
	// upper one's space-below and the lower one's space-above, which is what
	// browsers do and what 9.3's own numbers assume (a paragraph's 0.8 S and an
	// h2's 1.6 S are not meant to sum). `prev_below` carries the upper half.
	prev_below := f32(0)
	// The walk has just passed a list item and has not yet seen what ends the run.
	// See the gap override below; this is the only piece of BETWEEN-block state the
	// walk keeps besides prev_below, and both exist for the same reason -- a gap is
	// a property of a pair, not of a block.
	after_list := false
	// The containers of the last non-blank block passed. Every list item that block
	// sat in and the next one does not CLOSES between them, and each closed <li>'s
	// bottom padding (m.list_pad) is air Obsidian draws there -- 1.2 px an item at
	// 16 px. Padding, not margin, so it ADDS to the gap rather than collapsing.
	// Seeded from the context above the entry, so a walk that starts inside an item
	// still closes it.
	prev_path := ctx.path
	prev_ccloses := 0
	blank_acc := f32(0) // the gaps of the blanks since the last list item (see below)
	blank_air := f32(0) // gap + height of the blank run just above this block
	// The last CONTENT kind the walk passed, for the heading pair rule above.
	// Blanks do not overwrite it, so `paragraph / blank line / heading` still reads
	// as the pair Obsidian's `+` combinator matches -- a blank line is how markdown
	// separates blocks, not a block the reader sees.
	//
	// Seeded to .Blank, exactly as prev_below is seeded to 0 and for the same
	// reason: a walk enters the document at the scroll anchor, so the first block
	// it sees has a predecessor it did not look at. MD_RUNUP_LINES is what makes
	// that safe -- md_anchor_walk starts the walk above the anchor so this is
	// latched from real blocks by the time the anchor is reached. A walk with no
	// run-up gets the same answer the collapsed gap gets, which is to say the
	// document's own, only at byte 0.
	last_kind := Md_Kind.Blank
	empties := 0
	reached = p > doc.pt.length || p >= stop_at
	for p <= doc.pt.length && p < stop_at && n < len(out) && empties < MD_MAX_EMPTY_BLOCKS {
		if !counting && p >= limit_from {counting, base_h = true, total}
		end := base.pt_line_end_cap(&doc.pt, p, RENDER_LINE_CAP)
		nb := base.pt_read(&doc.pt, p, buf[:min(end - p, len(buf))])
		if nb > 0 && buf[nb - 1] == '\r' {nb -= 1}
		lay := md_layout_ensure(gfx, text, doc, m, p, end, string(buf[:nb]), in_fence, fence_lex, fence_state, measure, ctx)
		// A COLLAPSED callout's title is its last visible block: the body is jumped
		// (md_fold_skip), and the title carries the box's closing air and corners.
		bh, bcl, btail, folded := lay.h, lay.ccloses, lay.ctail, false
		nxt, nctx, nfence := lay.next, lay.out_ctx, lay.out_fence
		if lay.cls.ctitle && lay.cls.path.n > 0 && md_cont_folded(doc, lay.cls.path.e[lay.cls.path.n - 1]) && lay.next <= doc.pt.length {
			k := int(lay.cls.path.n) - 1
			to, c2, f2 := md_fold_skip(doc, lay.next, lay.out_ctx, lay.out_fence, lay.cls.path, k)
			if to > lay.next {
				closes := md_cont_count_closes(lay.cls.path, md_cont_peek_path(doc, to, c2, f2))
				tail := md_cont_tail(m, lay.cls.path, closes, true)
				bh, bcl, btail, folded = lay.h - lay.ctail + tail, u8(closes), tail, true
				nxt, nctx, nfence = to, c2, f2
			}
		}
		gap := max(prev_below, lay.above)
		// BATCH 2: inside a container, a block's own top margin collapses with the
		// air the blank lines above already gave -- a blank line is not a second
		// margin (a list's first item, a loose item's later paragraph, a nested
		// callout). Before the pair and after-list rules, which only raise it.
		if (lay.cls.path.n > 0 || lay.cls.fnote > 0) && blank_air > 0 {gap = max(prev_below, max(0, lay.above - blank_air))}
		// OBSIDIAN'S PAIR RULE: `:is(p,pre,table,ul,ol) + :is(h1..h6)` gets
		// --heading-spacing (2.5 S) rather than the 1.0 S a heading carries alone.
		//
		// HERE and not in md_layout_build for the same reason after_list below is
		// here: a gap is a property of a PAIR, and md_layout_build sees one block.
		// A cached entry that baked in its predecessor would serve the wrong space
		// the moment the block above it changed kind.
		//
		// last_kind, not the raw previous block, so a blank line between a paragraph
		// and a heading does not break the pair -- the blank has no height and the
		// source did not mean it as content. That is the same skip after_list makes,
		// and for the same reason.
		//
		// A heading after a HEADING is deliberately not in Obsidian's `:is(...)`
		// set and so keeps 1.0 S: stacked headings are a title and its subtitle,
		// and 2.5 S between them reads as two sections rather than one.
		// A TABLE's bottom margin does not collapse with what follows it: Obsidian
		// wraps a table in a scrolling container, a new formatting context, so the
		// table's own 16 px stays inside it and the next block's margin adds to it
		// (structure reference: 48 px between a table and the rule under it).
		if lay.cls.kind != .Blank && lay.cls.kind != .Table && last_kind == .Table && lay.cls.path.n == 0 {
			gap = max(gap, prev_below + lay.above)
		}
		if lay.cls.kind == .Heading && md_kind_is_content(last_kind) {
			gap = max(gap, m.head_pair)
		}
		// `.markdown-rendered > :first-child { margin-top: 0 }` -- the document's
		// FIRST block has no space above it, whatever kind it is. The top inset is
		// the pane's padding's job, not a block's.
		//
		// This generalizes what m.head_above[1] used to hardcode as 0 for h1 alone,
		// commented "it is the document's opening element". It was right about the
		// intent and wrong about the mechanism: a document opening with a paragraph
		// or a fence got no such treatment, and an h1 in the MIDDLE of a document,
		// where it wants the full gap, was given none.
		//
		// lay.start rather than a loop counter: `p` may enter this walk anywhere
		// (the walk starts at the scroll anchor, not at byte 0), so "is this the
		// first block" is a fact about the DOCUMENT and only byte 0 answers it.
		if lay.start <= 0 {gap = 0}
		// THE GAP AFTER A LIST RUN IS A PARAGRAPH'S, NOT AN ITEM'S. The design gives a
		// list item "0.25 S between items" -- between ITEMS -- and the layout
		// applied it as the `below` of every item including the last, so the prose
		// after a list sat as close to it as one bullet sits to the next. Entering
		// a list already gets the full 0.8 S (the preceding paragraph's own below),
		// so the asymmetry was visible in one screenful: "it does not look like
		// this is the case, there isn't a slightly larger gap like the top of the
		// list" (the owner, live use, v0.37.0 the design).
		//
		// A LOOK BACK, not a look ahead, which is why it lives here and not in
		// md_layout_ensure: a block cannot know whether the list it belongs to has
		// ended, but the walk knows what it has just passed. `last_kind` skips
		// .Blank so a LOOSE list -- items separated by blank lines -- still reads
		// as one list at 0.25 S rather than being pulled apart by its own blanks.
		//
		// max(), so this only ever RAISES the gap to at least a paragraph's worth.
		// Every block with a bigger space-above of its own keeps it: an h2's 1.6 S,
		// a fence's 1.0 S, a rule's 24px are all untouched by this.
		//
		// It fires on the FIRST non-list block, blank or not, and clears there --
		// which is what makes the total come out at exactly one paragraph gap
		// rather than the item's 0.25 S plus a paragraph's 0.8 S stacked. A blank
		// line has no height of its own, so the space between the last bullet and
		// the prose under it is this one number.
		//
		// CONSEQUENCE, stated because it is a real change and not a side effect
		// worth hiding: a LOOSE list -- items separated by blank lines -- now has a
		// paragraph gap between its items rather than 0.25 S, because that blank is
		// the first non-list block after an item. That is what CommonMark means by
		// loose and what every browser renders (a loose item's content is wrapped
		// in <p> and takes paragraph margins), and the source asked for it by
		// leaving the line blank. A TIGHT list is untouched: the next item follows
		// immediately, so nothing fires.
		//
		// PROSE AND BLANKS ONLY, not every block that can follow a list. Every
		// other kind carries its own space-above -- 1.0 S for a heading, a fence or
		// a quote, and 24px for a rule -- and those are already at least a
		// paragraph's worth, so raising them would change nothing.
		//
		// The old text here named "an h2's 1.6 S, a quote's 0.8 S" and made an
		// exception of h1, "whose space-above is 0 ON PURPOSE (it is the document's
		// opening element)". C7 replaced the graduated per-level rhythm with
		// Obsidian's flat one, so those three numbers are gone; the h1 exception is
		// gone with them, generalized into the first-block rule above, which is what
		// it was always trying to say. A paragraph's space-above is still 0, which
		// is still exactly the reported case, which is still why the gap has to come
		// from the list's side.
		// BATCH 2: decided at the first block that is OUTSIDE the list, not at the
		// first blank. A blank after an item is still inside the list (blank lines
		// continue list items), and Obsidian stacks a LOOSE list's items exactly like
		// a tight one's -- so the blank adds only its own collapsed gap, kept in
		// `blank_acc`, and the paragraph after the list makes up the rest to one
		// paragraph gap.
		if after_list && lay.cls.kind != .List {
			if lay.cls.kind == .Blank {
				blank_acc += gap
			} else if !md_cont_in_item(lay.cls.path) {
				// Any block after the list, not only a paragraph: Obsidian's ul/ol
				// carries the 16 px margin itself, so a quote or callout gets it too.
				gap = max(gap, m.para_below - blank_acc)
				after_list = false
			}
		}
		// BATCH 2: the air a blank run above already gave is kept in blank_air; the
		// collapse that reads it is applied where the gap is first taken, above.
		if lay.cls.kind != .Blank {
			gap += f32(md_cont_items_closed(prev_path, lay.cls.path, prev_ccloses)) * m.list_pad
			prev_path, prev_ccloses = lay.cls.path, int(bcl)
		}
		if lay.cls.kind == .List {after_list, blank_acc = true, 0}
		// Latched AFTER this block's own gap is decided, and skipping .Blank -- see
		// the declaration. A heading updates it too, so heading-after-heading is
		// correctly not a content pair.
		if lay.cls.kind != .Blank {last_kind = lay.cls.kind}
		// A BLANK RUN IS TRANSPARENT TO THE COLLAPSE. It has no height and no
		// margins of its own, so the gap it would have taken is CARRIED to the next
		// block instead of spent here -- which is the only way the next block's own
		// space-above can collapse against the block above the blank. Spending it
		// here stacked them: `paragraph, blank, heading` came to the paragraph's
		// 16 px PLUS the heading's 40 px pair gap, 56 px where Obsidian has 40
		// (6dr). A blank directly after a list still raises the carry to a
		// paragraph's gap (the after_list rule above), so a loose list keeps it.
		if lay.cls.kind == .Blank {
			prev_below, gap = gap, 0
		}
		// What the blank run ACTUALLY advanced: a blank's gap is carried forward as
		// prev_below (above) and collapses there, so only a blank's own height counts.
		blank_air = blank_air + gap + lay.h if lay.cls.kind == .Blank else 0
		// A collapsed callout's title block spans its hidden body: what it placed ends
		// where the body does.
		out[n] = {start = p, end = max(lay.end, nxt - 1) if folded else lay.end, next = nxt, slot_top = total, gap = gap, h = bh, lay = lay, ccloses = bcl, ctail = btail, folded = folded}
		n += 1
		total += gap + bh
		// See MD_MAX_EMPTY_BLOCKS: a zero-height block is invisible to a height
		// limit, so it needs a bound of its own.
		empties = empties + 1 if bh <= 0 else empties
		if lay.cls.kind != .Blank {prev_below = lay.below}
		in_fence, fence_lex, fence_state = lay.out_fence, lay.out_lex, lay.out_state
		ctx = lay.out_ctx
		if folded {in_fence, fence_lex, fence_state, ctx = nfence, nil, {}, nctx}
		if nxt > doc.pt.length {
			reached = true
			break
		}
		p = nxt
		reached = p >= stop_at
		if counting && total - base_h >= limit_h {break}
	}
	return
}

// The walk that RESOLVES an anchor: MD_RUNUP_LINES of run-up before it, so the
// anchor block's collapsed gap is the document's and not an artifact of where
// the walk began (see MD_RUNUP_LINES), plus the index of the block the anchor
// falls in.
//
// Every consumer of an anchor goes through here -- the draw, the slot height,
// the downward scroll -- which is what makes "the anchor's slot" one number.
// `limit_h` is measured from the anchor, not from the run-up.
@(private = "file")
md_anchor_walk :: proc(c: ^Md_Scroll_Ctx, block: int, limit_h: f32, out: []Md_Walk_Block) -> (n, idx: int) {
	from := md_runup_start(c.doc, block, MD_RUNUP_LINES)
	n, _, _ = md_walk(c.gfx, c.text, c.doc, &c.m, c.measure, from, max(int), block, limit_h, out)
	// The last block starting at or before the anchor byte IS the block the
	// anchor names -- blocks tile the document -- so a stale anchor left
	// mid-block by an edit resolves to its container instead of misreading.
	for i in 0 ..< n {
		if out[i].start <= block {idx = i}
	}
	return
}

// One block as a pane PUT IT ON SCREEN: the walk entry, the client y its top
// landed at, and how much of it the pane admitted.
@(private = "file")
Md_Placed :: struct {
	blk:   Md_Walk_Block,
	y:     f32,
	admit: Md_Admit,
	// Wholly above ytop -- a zero-height anchor (a blank run), or an anchor whose
	// px invariant an edit broke underneath it. Reported as PASSED rather than
	// painted into the chrome, and it does not spend the first block's waiver:
	// that belongs to the first block with something to show.
	above: bool,
}

// The state of one pane's placement walk. See md_place_next.
@(private = "file")
Md_Placer :: struct {
	blocks:         []Md_Walk_Block,
	i, n:           int,
	y0, ytop, ybot: f32,
	forced:         bool,
	done:           bool,
}

@(private = "file")
md_placer :: proc(blocks: []Md_Walk_Block, idx, n: int, y0, ytop, ybot: f32) -> Md_Placer {
	// `forced` starts true: the very first block with something to show is
	// admitted whatever the pane's height. See md_block_admit.
	return {blocks = blocks, i = idx, n = n, y0 = y0, ytop = ytop, ybot = ybot, forced = true}
}

// THE producer of "what this pane has on screen", stepped one block at a time.
//
// md_pass PAINTS exactly what this returns and md_block_at_y MAPS exactly what
// this returns -- neither has an admit test of its own, and neither may grow one.
// Before 2026-07-29 they each ran their own copy of the loop against
// md_block_fits, and md_block_at_y's comment said in as many words that it
// existed to "mirror md_pass's own fit test". That mirror was survivable only
// while admission was per-BLOCK and both copies read one number; with per-line
// admission a drifted copy means a click naming a block whose lines the pane
// never painted, which is the project rules one-layout-per-widget rule ("no procedure
// may both compute a coordinate and consume it") stated for the preview's
// blocks. So the loop itself is the shared thing, not just the predicate.
//
// Iterator rather than an out-slice because a second MD_WALK_BLOCKS array per
// call is real temp-arena traffic three times a frame, and because a caller that
// receives blocks one at a time cannot accidentally look past the one the pane
// stopped at.
@(private = "file")
md_place_next :: proc(p: ^Md_Placer) -> (out: Md_Placed, ok: bool) {
	if p == nil || p.done || p.i >= p.n {return}
	b := p.blocks[p.i]
	y := p.y0 + b.slot_top + b.gap
	if y + b.h <= p.ytop {
		p.i += 1
		return Md_Placed{blk = b, y = y, above = true, admit = {lines = md_block_lines(b.lay), h = b.h, whole = true}}, true
	}
	// The ONE consumer pair of the height the layout produced: this test and the
	// walk's own advance. Nothing else may size this block.
	a := md_block_admit(b.lay, y, p.ybot, p.forced)
	if a.lines == 0 {
		p.done = true
		return
	}
	p.forced = false
	// Whole, it is the WALK's height, not the layout's: they differ on a collapsed
	// callout's title, which also carries its box's closing air (md_fold_skip).
	if a.whole {a.h = b.h}
	// A partially admitted block is the LAST thing on screen: there is no room
	// below its unadmitted lines for anything else, and the pass must not report
	// having finished it. Stop here.
	if !a.whole {p.done = true}
	p.i += 1
	return Md_Placed{blk = b, y = y, admit = a}, true
}

// One walk over the visible blocks, consumed by the draw and by the link pass.
//
// There is exactly ONE of these because the two consumers must not be able to
// disagree: what is clickable is what is drawn, and the only way to guarantee
// that is for both to come out of the same walk over the same layout cache with
// the same inputs. `qp` is nil for the link pass, which is what turns the
// painting off -- nothing else differs, not even the order.
//
// Viewport-first, and 9.1's layout budget: blocks are built from the anchor
// forward and the walk stops one PANE past the bottom edge -- "the visible
// blocks plus a screen below". The screen ABOVE is laid out by md_probe_back,
// on the scroll-up path, where it is the thing being asked for rather than work
// repeated three times a frame; see that procedure. Nothing is ever laid out
// for the document.
md_pass :: proc(
	gfx: ^plat.Gfx,
	qp: ^plat.Quad_Pipeline,
	text: ^plat.Text,
	doc: ^Document,
	px: f32,
	x0, x1, ytop, ybot: f32,
	at: Md_Anchor,
	links: ^[dynamic]Md_Link_Hit,
	// Optional hit-test: when non-nil, the point to resolve into an Md_Pos and
	// where to put the answer. Rides this walk rather than getting its own for the
	// reason md_preview_link_at's header gives about links -- a second walk is a
	// second chance to place a block somewhere the draw did not.
	sel_at: ^Md_Sel_Probe = nil,
	// Optional parity dump: every placed block's geometry, copied out
	// of THIS walk -- the same placement the draw paints -- so the driver's
	// `preview` command never re-derives a coordinate (Shape B).
	dump: ^Md_Dump = nil,
) -> (
	bottom: int,
	shown:  int,
) {
	bottom = at.block
	shown = at.block
	// An HTML tab whose shadow has not landed draws as an empty pane.
	if doc == nil || html_unready(doc) {return}
	md_layout_pass += 1 // see md_layout_slot: this pass's entries are not evictable
	m := md_metrics(text, px)
	cx, measure := md_content_span(&m, x0, x1)
	pane := max(1, ybot - ytop)
	c := Md_Scroll_Ctx{gfx, text, doc, m, measure, ytop, pane}
	blocks := make([]Md_Walk_Block, MD_WALK_BLOCKS, context.temp_allocator)
	// The anchor's own scrolled-off part, the pane, and one pane below it -- 9.1's
	// budget. The run-up md_anchor_walk takes is NOT part of that budget and is
	// never drawn; it is what makes the anchor's gap the document's own.
	n, idx := md_anchor_walk(&c, at.block, at.px + pane * 2, blocks)
	// The anchor block's slot, handed to md_slot_at rather than left for it to
	// re-derive. This walk already has the number: `md_slot_at` runs the SAME
	// md_anchor_walk from the same byte with the same run-up, differing only in a
	// height limit that cannot affect any block at or before `idx`. Publishing it
	// here is what stops the scrollbar's fraction from resolving the scroll
	// position a second time inside render_frame, three lines after this pass
	// produced it (the project rules one-producer rule, and its "scroll resolution must
	// not happen inside the draw").
	if n > 0 {md_slot_store(&c, at.block, blocks[idx])}
	if links != nil {link_cache_begin(doc)}
	// The anchor block's SLOT top, in client pixels. Everything else in the pass
	// is this plus the walk's own relative offsets -- one origin, so a block's
	// draw y and its link rect's y cannot be two different numbers.
	y0 := ytop - at.px - (blocks[idx].slot_top if n > 0 else 0)
	// From the anchor, not from the walk's start: the blocks before `idx` are the
	// run-up, and they exist only so the anchor's gap is right. What is admitted
	// is md_place_next's answer and nothing else -- see its header.
	pl := md_placer(blocks, idx, n, y0, ytop, ybot)
	// See the zebra note in the loop: the table block currently being counted
	// within, and the row index inside it.
	zebra_tbl := -1
	zebra_row := 0
	for {
		p, ok := md_place_next(&pl)
		if !ok {break}
		if p.above {
			bottom = p.blk.end
			shown = p.blk.end
			continue
		}
		// Zebra parity for a table row. Tracked by the WALK, not
		// baked into the block's cached layout: the preview caches one row per
		// Md_Layout entry keyed on that row's own line, so an insert at the top of
		// a table flips every following row's parity while those entries stay
		// valid. Parity is a property of position within the table, which only the
		// walk knows.
		//
		// The first visible row's parity is counted from the TABLE'S OWN START,
		// which is usually off screen -- md_placer begins at the anchor, so the
		// rows above it are never walked. Counting only from the first visible row
		// would make the stripes flip as the table scrolled. That count is one
		// bounded scan per table per frame (the cache window), and every row after
		// it just increments.
		trow := -1
		if p.blk.lay != nil && p.blk.lay.cls.kind == .Table {
			if tc := md_table_ensure(doc, text, p.blk.start); tc != nil {
				if tc.start != zebra_tbl {
					zebra_tbl = tc.start
					zebra_row = md_table_row_index(doc, tc.start, p.blk.start)
				} else {
					zebra_row += 1
				}
				trow = zebra_row
			}
		} else {
			zebra_tbl = -1 // a non-table block ends the run
		}
		// cx + measure, NOT x1: everything md_block_draw stretches rightwards must
		// stop at the reader's column, not at the pane. See its own comment.
		// Container decorations first (quote bars, callout boxes, indent guides), under
		// the block, bridging the gap above it when the block above shares the container.
		if qp != nil {md_cont_draw(gfx, qp, text, doc, &m, p.blk, cx, cx + measure, p.y, p.admit.h)}
		if qp != nil {md_block_draw(gfx, qp, text, doc, &m, p.blk.lay, cx, cx + measure, p.y, p.admit, p.blk.start, trow)}
		if links != nil {md_block_links(doc, p.blk.lay, cx, p.y, p.admit, links)}
		if dump != nil {
			dump.cx, dump.ytop, dump.column, dump.m = cx, ytop, measure, m
			md_dump_capture(text, dump, p.blk, cx, p.y)
		}
		if sel_at != nil && !sel_at.ok && md_block_has_text(p.blk.lay) && p.admit.h > 0 {
			// The first block WITH TEXT whose admitted band reaches down past the
			// point wins. `p.y + admit.h`, not the layout height, so a point over the
			// part of a block the pane refused resolves in the NEXT block instead of
			// one the reader cannot see -- the same bound md_block_links applies.
			//
			// Blocks with no glyphs are passed over, and so is the air between
			// blocks: a fence's opening and closing padding, a blank line inside a
			// fence, a rule, a drawn image, the gap above a paragraph. Each of those
			// used to resolve to NOTHING, so the probe fell through to the
			// below-every-block clamp and anchored the press at the END OF THE
			// DOCUMENT -- a drag that began a hair above a code block selected from
			// the last line of the file back to the pointer (owner, 2026-12-10: "I
			// couldn't copy from blocks in the preview"). A point there now means
			// "the start of the next block that has text", which is where a text
			// view puts a press in the margin between paragraphs.
			if sel_at.y < p.y {
				sel_at.pos, sel_at.ok = Md_Pos{block = p.blk.start}, true
			} else if sel_at.y < p.y + p.admit.h {
				sel_at.pos, sel_at.ok = md_block_pos_at(p.blk, cx, p.y, p.admit, sel_at.x, sel_at.y)
			}
			// Remember the last text block the walk admitted, so a point BELOW every
			// block (the empty pane under a short document) can still clamp to the
			// end of the text rather than selecting nothing.
			sel_at.last, sel_at.last_y, sel_at.last_ad, sel_at.cx = p.blk, p.y, p.admit, cx
		}
		// `bottom` advances only past a block that is FINISHED. A partially drawn
		// block reports its own start (i.e. leaves `bottom` where the previous block
		// left it), because lines of it the reader has never seen are not behind
		// them. The preview scrolls in PIXELS (Md_Anchor{block, px}), so the pixel
		// anchor is what advances into a partial block. `bottom` has no consumer
		// left in the product -- it is kept because it is
		// still the honest "last FINISHED block" answer and something may want that
		// again -- but it is no longer what sizes the thumb.
		//
		// `shown` is that different input. It credits a partial block with the
		// FRACTION of its own byte span its admitted lines cover, using
		// `p.admit.h / p.blk.h` -- the identical fraction md_block_draw already used
		// to decide how tall the Fence_Body / Quote band gets (see its comments),
		// so the thumb's extra credit can never disagree with what was actually
		// painted. Byte-proportional, not line-proportional, because md_vscrollbar_geo
		// is byte-proportional throughout (its own header: measuring the document's
		// HEIGHT would mean laying it out, which viewport-first forbids). A block
		// that is refused outright (p.admit.h == 0, e.g. `forced` pinned it to one
		// line that still does not fit) contributes 0 of its span, same as before.
		if !p.admit.whole {
			frac := p.admit.h / max(1, p.blk.h)
			shown = p.blk.start + int(f32(p.blk.end - p.blk.start) * clamp(frac, 0, 1))
			break
		}
		bottom = p.blk.end
		shown = p.blk.end
	}
	return
}

// Render markdown source from `at`, laid out in [x0,x1] x [ytop,ybot].
//
// Returns the byte offset just past the last FINISHED block -- NOT "for scroll
// clamping" (the preview's clamp is md_scroll_clamp -> md_max_anchor, which
// reads neither this nor any admit decision) and not "the last line drawn"
// (a partially admitted block's lines ARE drawn and this does not advance past
// them). Corrected 2026-07-29 review, F5: both halves of the old sentence were
// false, and the false "for scroll clamping" half is what produced F1's wrong
// premise that this value was safe to feed the thumb.
//
// `shown`, an optional out-param, is the DIFFERENT input the thumb actually
// needs: the byte extent the pane put on screen, crediting a partially
// admitted block with the fraction of its own span its admitted lines cover
// instead of stopping dead at its start. See md_pass for why `bottom` itself
// is kept rather than repurposed.
//
// A partially-scrolled anchor block draws ABOVE ytop -- that is what a pixel
// offset is -- and there is no scissor rect in this renderer, so the caller owes
// this pane a cover strip over [0, ytop) exactly as it already owes one below
// ybot. md_preview_clip is that strip.
markdown_draw :: proc(gfx: ^plat.Gfx, qp: ^plat.Quad_Pipeline, text: ^plat.Text, doc: ^Document, px: f32, x0, x1, ytop, ybot: f32, at: Md_Anchor, shown: ^int = nil) -> (bottom: int) {
	s: int
	bottom, s = md_pass(gfx, qp, text, doc, px, x0, x1, ytop, ybot, at, nil)
	if shown != nil {shown^ = s}
	return
}

// Is the column control visible? Only while the pointer is inside the pane.
//
// The PANE, not the strip. Revealing on the strip alone would mean the control
// appears only once the pointer is already on top of it, which nobody would ever
// discover; revealing on the pane is how Obsidian's copy button behaves (its
// selector is `pre:hover`, the block, not the button).
md_column_control_shown :: proc(doc: ^Document, winw, winh, split_frac, mx, my: f32) -> bool {
	if doc == nil || doc.md_mode == .Off {return false}
	x0, x1, ytop, ybot, ok := md_pane_box(doc, winw, winh, split_frac)
	if !ok {return false}
	return mx >= x0 && mx < x1 && my >= ytop && my < ybot
}

// Draw it. Appearance only -- every coordinate comes from md_column_control, the
// same call the click reads, so what is painted and what is clickable cannot
// disagree (the project rules one-layout rule).
@(optimization_mode = "favor_size")
md_column_control_draw :: proc(gfx: ^plat.Gfx, qp: ^plat.Quad_Pipeline, text: ^plat.Text, doc: ^Document, px, winw, winh, split_frac, mx, my: f32) {
	if !md_column_control_shown(doc, winw, winh, split_frac, mx, my) {return}
	x0, x1, ytop, _, ok := md_pane_box(doc, winw, winh, split_frac)
	if !ok {return}
	m := md_metrics(text, px)
	cells: [4]ui.Button
	seg := md_column_control(&m, text, x0, x1, ytop, cells[:])
	// A floating card: the flat Lift, Bg_Raised, a 1 px
	// Border_Strong ring, radius 12. On it the segmented control: a
	// Bg_Sunk track (radius 8), the selected segment Segment_On with a 1 px
	// Border_Subtle ring (radius 6), a hovered one Bg_Hover.
	track, card := md_column_card(seg)
	R12, R8, R6 := sx(12), sx(8), sx(6)
	rr :: proc(r: ui.Rect, col: [4]f32, rad: f32, stroke: f32 = 0, dy: f32 = 0) -> plat.Quad {
		return {pos = {r.x, r.y + dy}, size = {r.w, r.h}, color = col, radius = {rad, rad, rad, rad}, stroke = stroke}
	}
	plat.quads_draw(
		gfx,
		qp,
		[]plat.Quad {
			rr(card, g_theme[.Lift], R12, 0, lift_px()),
			rr(card, g_theme[.Bg_Raised], R12),
			rr(card, g_theme[.Border_Strong], R12, float_border()),
			rr(track, g_theme[.Bg_Sunk], R8),
		},
	)
	for i in 0 ..< seg.n {
		c := cells[i]
		on := int(m.column) == i
		hot := !on && ui.button_hit(c, mx, my)
		cr := ui.Rect{c.x, c.y, c.w, c.h}
		if on {
			plat.quads_draw(gfx, qp, []plat.Quad{rr(cr, g_theme[.Segment_On], R6), rr(cr, g_theme[.Control_Border], R6, hairline())})
		} else if hot {
			plat.quads_draw(gfx, qp, []plat.Quad{rr(cr, g_theme[.Bg_Hover], R6)})
		}
		// The CURRENT cell reads against its accent fill; the rest are dim until
		// the pointer is on them, which is the same three-state treatment every
		// other control in the product uses.
		// Text_MUTED, not Text_Dim. themetest forbids Text_Dim in live text and this
		// broke that guard -- the role is "DISABLED ONLY" and measures 2.9:1 in Dark,
		// under the AA floor. An idle cell here is live information, not a disabled
		// control, so it does not qualify for the one exemption that exists.
		// The design's segmented colors: the selected label Text_Primary, the others
		// Text_Secondary, Text_Primary under the pointer (HighlightText on the
		// Highlight fill in high contrast).
		col := g_theme[.Text_Primary] if on else (on_hover(true, g_theme[.Text_Primary]) if hot else g_theme[.Text_Secondary])
		plat.text_draw(gfx, text, c.label, c.tx, c.ty, UI_SMALL_PX, col, .Doc)
	}
}

// The links the preview would draw, in absolute client coordinates. The same
// walk markdown_draw makes, with the painting off -- so a link's rectangle here
// IS the rectangle its glyphs were drawn inside, not a second derivation of it.
//
// Called from the input phase (the hand cursor and the Ctrl+click test) where
// the frame's draw has not run yet; the layout cache makes it a lookup per
// block rather than a second shaping pass.
// DELIBERATELY UNBOUNDED IN Y, and that is load-bearing rather than an
// oversight: this reports what the pass actually PUT ON SCREEN, overflow
// included, and mdtest's partial-admission sweep reads exactly that -- "no drawn
// line's bottom exceeds ybot" is an assertion about the admit rule that can only
// be made if this producer is willing to report a rect that broke it. Clipping
// here would make that assertion pass by construction. The pane's y bound for
// CLICKING lives in md_preview_link_at, on the hit-test path, where it cannot
// silence anything.
markdown_links :: proc(gfx: ^plat.Gfx, text: ^plat.Text, doc: ^Document, px: f32, x0, x1, ytop, ybot: f32, at: Md_Anchor, allocator := context.temp_allocator) -> []Md_Link_Hit {
	out := make([dynamic]Md_Link_Hit, 0, 8, allocator)
	md_pass(gfx, nil, text, doc, px, x0, x1, ytop, ybot, at, &out)
	return out[:]
}

// The preview pane's links for this frame, or nil when the document has no
// preview pane on screen.
//
// The hand cursor, the Ctrl+click and the underline all call THIS, and it takes
// its pane box from md_pane_box, which is also what the draw takes. Three
// consumers, one producer, one pane box -- so none of them can end up hit-
// testing a rectangle the draw placed somewhere else.
@(optimization_mode = "favor_size")
md_preview_links :: proc(gfx: ^plat.Gfx, text: ^plat.Text, doc: ^Document, px, winw, winh, split_frac: f32, allocator := context.temp_allocator) -> []Md_Link_Hit {
	x0, x1, ytop, ybot, ok := md_pane_box(doc, winw, winh, split_frac)
	if !ok {return nil}
	return markdown_links(gfx, text, doc, px, x0, x1, ytop, ybot, doc.md_top, allocator)
}

// The preview link under a client-space point -- THE hit-test, and the only
// place the pane's y bound is applied.
//
// One proc for both consumers (main.odin's hand cursor and its Ctrl+click),
// because it is the same question asked twice and they used to ask it as two
// open-coded md_link_at(md_preview_links(...)) expressions with no bound in
// either. md_link_at tests point-in-rect and nothing else; md_block_admit
// force-admits the pane's first LINE even when it does not fit ("no frame ever
// shows emptiness" outranks the cover strip's trim), and its link rects go with
// it (md_block_links gates on b.line >= ad.lines, not on y). The glyphs are then
// covered by md_preview_clip's strip -- so the rect was invisible and still
// live, and Ctrl+clicking the status bar opened a link the user could not see.
//
// The bound is on the POINT, not on the rectangles, and that is what keeps it to
// ONE bound. Clipping the rects would need the pane box in md_preview_links too,
// and would silence the only assertion the suite has about the admit rule
// overflowing (see markdown_links). Refusing a point the pane does not own is
// exact for both cases at once: a rect wholly below ybot becomes unreachable,
// and a rect that straddles ybot keeps exactly its visible half clickable --
// which matters, because the alternative (dropping it) would make a link that IS
// drawn and IS underlined stop responding.
//
// ytop as well as ybot: the pane owes a cover strip at BOTH ends (markdown_draw)
// because a partially-scrolled anchor block draws above ytop, and rects go up
// there for the same reason they go down past ybot.
// A pixel→position query riding md_pass. `last*` carry the final admitted block
// so a point below every block clamps to the end of the document's text instead
// of resolving to nothing -- dragging past the last paragraph is how people
// select to the end.
@(private = "file")
Md_Sel_Probe :: struct {
	x, y:    f32,
	pos:     Md_Pos,
	ok:      bool,
	last:    Md_Walk_Block,
	last_y:  f32,
	last_ad: Md_Admit,
	// The content origin this pass laid the blocks against. Recorded by the walk
	// rather than re-derived by the caller: md_block_pos_at reads glyph x's
	// relative to it, and a second derivation is a second chance to disagree with
	// where the draw actually put them.
	cx:      f32,
}

// How much of the document a preview copy will lay out, in bytes of SOURCE.
//
// Copying needs each block's rendered spans, which means laying each block out --
// shaping included. That is cheap per block and unbounded over a document, and
// Ctrl+A on a large markdown file is exactly the case that would discover it. So
// it refuses past this and says so, the same shape as FORMAT_MAX
// rather than a new idea.
//
// 4 MB is far past any hand-written document and well inside what one frame can
// absorb; the number is a starting point rather than a measurement, which is
// stated because an earlier change records a ceiling that was argued rather than measured.
MD_COPY_MAX :: 4 * 1024 * 1024

// The rendered text of the current preview selection, in document order.
//
// "Copy yields the rendered text, not the markdown", and the owner's
// call for the details was "like Obsidian" -- whose reading view is HTML, so a
// PLAIN-TEXT copy out of it keeps list bullets, tab-separates table cells (which
// is what makes a pasted table land in a spreadsheet's columns) and copies a link
// as its label. That is what this produces.
//
// What it deliberately does NOT do, and Obsidian does: put a RICH-TEXT flavor on
// the clipboard as well, so pasting into Word keeps the bold and the headings.
// That is a second clipboard format (CF_HTML) and a second serializer; recorded
// in the project notes rather than half-done here.
md_sel_text :: proc(gfx: ^plat.Gfx, text: ^plat.Text, doc: ^Document, px, measure: f32, allocator := context.temp_allocator) -> (out: string, ok: bool) {
	lo, hi, on := md_sel_range(doc)
	if !on {return "", false}
	if hi.block - lo.block > MD_COPY_MAX {return "", false}
	m := md_metrics(text, px)
	// The SAME walk the draw uses (md_walk), not a second block enumeration. It
	// is what carries fence state forward -- a selection that starts inside a
	// fenced code block has to see the blocks after it as fence bodies, and a
	// hand-rolled "classify each line from lo.block" would not, so the copy would
	// disagree with what is on screen about what those lines even are.
	//
	// The run-up is md_runup_start's, exactly as md_anchor_walk takes it, because
	// that is what makes the first block's own state right.
	blocks := make([]Md_Walk_Block, MD_WALK_BLOCKS, context.temp_allocator)
	from := md_runup_start(doc, lo.block, MD_RUNUP_LINES)
	sb := strings.builder_make(allocator)
	owed := Md_Sel_Out{} // the separators owed before the next text (md_sel_emit)
	for from <= doc.pt.length {
		// A FRESH PASS PER WALK. blk.lay is a pointer into the layout cache, safe
		// only while no walk can evict an entry it still holds -- and that rests on
		// each walk getting its own md_layout_pass stamp (see Md_Walk_Block). This
		// loop walked repeatedly under ONE stamp, so after the first walk every
		// slot looked live, md_layout_slot fell through to slot 0 for every new
		// block, and the walk's blk.lay pointers aliased one slot: a Ctrl+A copy
		// past ~256 blocks silently returned whichever layout was built last. The previous walk's pointers are dead by now
		// -- its blocks were all emitted above -- so letting them be evicted is
		// exactly right.
		md_layout_pass += 1
		n, _, _ := md_walk(gfx, text, doc, &m, measure, from, max(int), lo.block, 1e30, blocks)
		if n == 0 {break}
		done := false
		for bi in 0 ..< n {
			blk := blocks[bi]
			if blk.start < lo.block {continue} // still in the run-up
			if blk.start > hi.block {done = true;break}
			md_sel_block_text(&sb, blk.lay, blk.start, lo, hi, &owed)
		}
		if done {break}
		nxt := blocks[n - 1].next
		if nxt <= from {break} // a walk that does not advance would spin
		from = nxt
	}
	return strings.to_string(sb), true
}

// The preview selection's text for the CURRENT pane, or ok=false when there is
// no selection or no pane. The clipboard's one call.
//
// Takes the pane box from md_pane_box, like every other preview consumer, so the
// measure a copy re-lays-out against is the measure the reader is looking at --
// a different measure would wrap differently and, for a table, fit a different
// number of columns.
md_preview_sel_text :: proc(gfx: ^plat.Gfx, text: ^plat.Text, doc: ^Document, px, winw, winh, split_frac: f32, allocator := context.temp_allocator) -> (string, bool) {
	if doc == nil || !doc.md_sel_on || html_unready(doc) {return "", false}
	x0, x1, _, _, ok := md_pane_box(doc, winw, winh, split_frac)
	if !ok {return "", false}
	m := md_metrics(text, px)
	_, measure := md_content_span(&m, x0, x1)
	return md_sel_text(gfx, text, doc, px, measure, allocator)
}

// Package-visible so mdseltest can drive the copy without a window: the pane box
// is the only thing md_preview_sel_text needs one for, and a test that supplied a
// fake window would be asserting against a measure the product never uses. Takes
// the measure directly instead, which is what md_pane_box would have produced.
md_preview_sel_text_for_test :: proc(doc: ^Document, text: ^plat.Text, px, measure: f32, allocator := context.temp_allocator) -> (string, bool) {
	return md_sel_text(nil, text, doc, px, measure, allocator)
}

// Select the whole rendered document (Ctrl+A in the preview). The end position
// is deliberately "past the last block", which md_sel_text clamps per block --
// naming a real final span would mean laying the last block out here, and the
// walk is going to do that anyway.
md_preview_select_all :: proc(doc: ^Document) {
	if doc == nil {return}
	doc.md_sel_a = Md_Pos{block = 0, span = 0, off = 0}
	doc.md_sel_b = Md_Pos{block = max(0, doc.pt.length), span = max(int), off = max(int)}
	doc.md_sel_on = true
	doc.md_sel_drag = false
}

// One block's contribution to a copy. Split out so the walk above reads as a
// walk and the Obsidian-shaped formatting decisions live in one place.
//
// THE SEPARATORS. Every block is one line of the copy, and a blank line renders
// nothing but DOES end a paragraph, so each block boundary counts one newline
// (`nl`) and md_sel_emit writes the count only in front of the next TEXT. So:
//   - two paragraphs copy as "a\n\nb" (the blank between them is a boundary);
//   - list items, table rows, code lines, a callout's title and body copy one
//     newline apart, as Chrome's plain-text copy of Obsidian's reading view does;
//   - a copy never starts or ends with a newline -- Ctrl+A used to end in one;
//   - outside a code block a run of boundaries is at most one blank line, so a
//     rule or a drawn image between two paragraphs is not three newlines.
// Lines that are STRUCTURE, not text -- a fence's ``` lines and a table's
// separator row -- are not boundaries at all. They used to be: a fenced block
// copied with a blank line above and below its code, and a table with an empty
// line under its header row.
@(private = "file")
md_sel_block_text :: proc(sb: ^strings.Builder, lay: ^Md_Layout, p: int, lo, hi: Md_Pos, nl: ^Md_Sel_Out) {
	if lay == nil {return}
	#partial switch lay.cls.kind {
	case .Fence_Open, .Fence_Close:
		return
	case .Table:
		if lay.cls.is_sep {return}
	}
	// A selection that ends exactly at this block's start -- a drag released in
	// the air above it -- takes nothing of it, its bullet included.
	if p == hi.block && hi.span == 0 && hi.off == 0 {return}
	nl.nl += 1
	// Inside a code block the newlines ARE the text: two blank code lines copy as
	// two. Everywhere else a run collapses to one blank line.
	cap_nl := lay.cls.kind != .Fence_Body
	// The list marker is drawn from cls.bullet at an offset rather than being one
	// of the shaped spans, so a copy that only walked spans would lose it. Obsidian
	// keeps it, and a bulleted list pasted without its bullets reads as a paragraph
	// of fragments. Only when the selection takes the item from its start: a drag
	// that begins mid-item copies from there, not with a bullet in front.
	if lay.cls.kind == .List && len(lay.cls.bullet) > 0 && (p > lo.block || (lo.span == 0 && lo.off == 0)) {
		md_sel_emit(sb, nl, cap_nl, lay.cls.bullet)
		md_sel_emit(sb, nl, cap_nl, " ")
	}
	nl.lead = lay.spans[0].before if len(lay.spans) > 0 && md_sel_takes_lead(lay, p, lo, hi) else ""
	for sp, i in lay.shape {
		// Trim the two END blocks to the selection; every block between them
		// contributes whole.
		s := sp.text
		if i < len(lay.spans) && .Label in lay.spans[i].style {continue} // P10's label is not document text
		if p == lo.block && i < lo.span {continue}
		if p == hi.block && i > hi.span {break}
		a := lo.off if (p == lo.block && i == lo.span) else 0
		b := hi.off if (p == hi.block && i == hi.span) else len(s)
		a = clamp(a, 0, len(s))
		b = clamp(b, a, len(s))
		md_sel_emit(sb, nl, cap_nl, s[a:b])
		// The separator the layout put after this span (Md_Span.after): a table
		// cell's TAB, which is what makes the paste land in a spreadsheet's columns
		// (as copying a table out of Obsidian's reading view does), and the
		// properties panel's tabs, commas and newlines. OWED, not written: it goes
		// out only in front of more text, so a selection that ends at the start of
		// the next cell or row does not end on a tab.
		if i < len(lay.spans) && !(p == hi.block && i >= hi.span) {nl.sep = lay.spans[i].after}
	}
}

// Does the copy hold the empty cells in front of this row's first text? When it takes the
// row from its start, and more than one cell: one word out of a cell is only that word.
@(private = "file")
md_sel_takes_lead :: proc(lay: ^Md_Layout, p: int, lo, hi: Md_Pos) -> bool {
	if p == lo.block && (lo.span > 0 || lo.off > 0) {return false}
	if p < hi.block || p > lo.block {return true}
	for s, i in lay.spans {
		if i >= hi.span {break}
		if s.after != "" {return i + 1 < hi.span || hi.off > 0}
	}
	return false
}

// Write `s`, preceded by the block boundaries counted since the last text (see
// md_sel_block_text). Nothing is written for an empty `s`, which is what keeps a
// copy from starting or ending on a newline.
@(private = "file")
Md_Sel_Out :: struct {
	nl:   int, // block boundaries since the last text written
	sep:  string, // the separator the last span written owes (Md_Span.after)
	lead: string, // what stands in front of the block's first text (Md_Span.before)
}

@(private = "file")
md_sel_emit :: proc(sb: ^strings.Builder, o: ^Md_Sel_Out, cap_nl: bool, s: string) {
	if len(s) == 0 {return}
	if strings.builder_len(sb^) > 0 {
		// A block boundary wins over a span's separator: the last cell of a row owes
		// nothing, and the row below starts on a newline either way.
		if o.nl > 0 {
			n := min(o.nl, 2) if cap_nl else o.nl
			for _ in 0 ..< n {strings.write_byte(sb, '\n')}
		} else {
			strings.write_string(sb, o.sep)
		}
	}
	strings.write_string(sb, o.lead)
	o.nl, o.sep, o.lead = 0, "", ""
	strings.write_string(sb, s)
}


// Is this glyph inside the selection? `pos` is the glyph's own position and the
// range is half-open [lo, hi) -- the same convention the editor's selection uses,
// so the character under the drag's end is not included until the drag passes it.
@(private = "file")
md_glyph_selected :: proc(blk_start: int, g: plat.Shaped_Glyph, lo, hi: Md_Pos) -> bool {
	p := Md_Pos{block = blk_start, span = int(g.span), off = int(g.off)}
	return !md_pos_less(p, lo) && md_pos_less(p, hi)
}

// Which glyphs of this block the selection holds, one bool per glyph of
// lay.sh.glyphs; nil when none can be. The SAME predicate and the same block
// test as md_draw_selection's bands below (high contrast recolors these).
@(private = "file")
md_sel_glyphs :: proc(doc: ^Document, lay: ^Md_Layout, blk_start: int) -> []bool {
	lo, hi, ok := md_sel_range(doc)
	if !ok || lay == nil || len(lay.sh.glyphs) == 0 {return nil}
	if blk_start < lo.block || blk_start > hi.block {return nil}
	out := make([]bool, len(lay.sh.glyphs), context.temp_allocator)
	for g, i in lay.sh.glyphs {out[i] = md_glyph_selected(blk_start, g, lo, hi)}
	return out
}

// Selection bands for one block: one quad per visual line, spanning from the
// first selected glyph on that line to the right edge of the last.
//
// Reads the SAME glyph list the draw is about to paint, so a highlighted
// character and a drawn character cannot be different characters -- this is the
// draw/selection seam and it has exactly one producer.
@(private = "file")
md_draw_selection :: proc(gfx: ^plat.Gfx, qp: ^plat.Quad_Pipeline, doc: ^Document, lay: ^Md_Layout, cx, ytop: f32, ad: Md_Admit, blk_start: int) {
	lo, hi, ok := md_sel_range(doc)
	if !ok || lay == nil || len(lay.sh.glyphs) == 0 {return}
	// Whole blocks outside the range contribute nothing, and this is the cheap
	// test that keeps a long selection from costing per-glyph work on every block
	// on screen.
	if blk_start < lo.block || blk_start > hi.block {return}
	x := md_block_origin(lay, cx)
	nlines := len(lay.sh.line_boxes)
	if ad.lines > 0 {nlines = min(nlines, ad.lines)}
	for line in 0 ..< nlines {
		l0, l1 := f32(1e9), f32(-1e9)
		for g, i in lay.sh.glyphs {
			if int(g.line) != line {continue}
			if !md_glyph_selected(blk_start, g, lo, hi) {continue}
			gx := x + g.x
			adv := f32(0)
			if i + 1 < len(lay.sh.glyphs) && int(lay.sh.glyphs[i + 1].line) == line {
				adv = lay.sh.glyphs[i + 1].x - g.x
			} else {
				adv = max(0, lay.sh.line_boxes[line].width - g.x)
			}
			l0 = min(l0, gx)
			l1 = max(l1, gx + adv)
		}
		if l1 <= l0 {continue}
		lb := lay.sh.line_boxes[line]
		plat.quads_draw(
			gfx,
			qp,
			[]plat.Quad{{pos = {l0, ytop + lb.top}, size = {l1 - l0, lb.h}, color = g_theme[.Selection_Doc]}},
		)
	}
}

// Which row of its table the block starting at `row` is: 0 for the header, 1 for
// the separator, 2 upward for data rows.
//
// A newline count over [table_start, row), which is bounded by the table cache's
// own window (md_table_budget) because `table_start` came from that cache -- so
// this cannot walk a document, only a block. Called ONCE per table per frame; the
// walk increments from there.
@(private = "file")
md_table_row_index :: proc(doc: ^Document, table_start, row: int) -> int {
	if doc == nil || row <= table_start {return 0}
	buf: [512]u8
	n := 0
	p := table_start
	for p < row {
		got := base.pt_read(&doc.pt, p, buf[:min(len(buf), row - p)])
		if got == 0 {break}
		for i in 0 ..< got {
			if buf[i] == '\n' {n += 1}
		}
		p += got
	}
	return n
}

// Does this table row get a zebra band? Header and separator never do, and data
// rows alternate starting with the SECOND one -- so the first row of data reads
// against the page and the band is what separates it from the next, rather than
// the whole table sitting on a tint.
//
// the design made the same call for the grid ("column rules are gone, table_zebra
// carries the eye instead") and this is that rule in the preview, which is what
// the design item 6 asks for. Package-visible: the container dump reports the band too.
md_zebra_row :: proc(trow: int) -> bool {
	if trow < 2 {return false} // 0 header, 1 separator
	return (trow - 2) % 2 == 1
}

// Package-visible for mdzebratest. These two are what make the stripe
// scroll-invariant -- the index is counted from the table's own start rather than
// from the first visible row -- so they are worth asserting directly, not only
// through pixels.
md_table_row_index_for_test :: proc(doc: ^Document, table_start, row: int) -> int {
	return md_table_row_index(doc, table_start, row)
}
md_zebra_row_for_test :: proc(trow: int) -> bool {return md_zebra_row(trow)}

// The rendered position under a point inside one laid-out block.
//
// Reads `lay.sh.glyphs` -- the glyphs the draw placed -- so the character the
// caller selects is the character the reader sees at that pixel. Nothing here
// re-measures anything.
//
// Two deliberate roundings, both of which are what a text selection is expected
// to do rather than what a strict point-in-rect would do:
//   - past the last glyph on a line, the position is the END of that line's last
//     glyph, so dragging into the ragged right margin selects to end-of-line
//     rather than stopping at the final character;
//   - within a glyph, the nearer EDGE wins, so clicking the left half of a
//     character puts the boundary before it. A caret-less view still has a
//     boundary; it is just drawn as the edge of a highlight.
@(private = "file")
md_block_pos_at :: proc(blk: Md_Walk_Block, cx, ytop: f32, ad: Md_Admit, mx, my: f32) -> (Md_Pos, bool) {
	lay := blk.lay
	if lay == nil || len(lay.sh.glyphs) == 0 || len(lay.sh.line_boxes) == 0 {return {}, false}
	// Which visual line the point is on, bounded to the lines this block was
	// ADMITTED -- a line the pane refused was never drawn, so a point cannot be
	// on it even though the layout has geometry for it.
	line := -1
	for lb, i in lay.sh.line_boxes {
		if ad.lines > 0 && i >= ad.lines {break}
		top := ytop + lb.top
		if my >= top && my < top + lb.h {line = i;break}
	}
	if line < 0 {
		// Between lines, or above the first admitted line or below the last: the
		// NEAREST admitted line. It used to be "line 0 if above the block's top,
		// else the last line", so a point in a block's own top padding (a callout's
		// title row, a list item's 1.2 px, a table row's cell padding) -- below
		// ytop but above the first line box -- resolved to the block's LAST line.
		best_d := f32(1e30)
		for lb, i in lay.sh.line_boxes {
			if ad.lines > 0 && i >= ad.lines {break}
			top := ytop + lb.top
			dist := top - my if my < top else my - (top + lb.h)
			if dist < best_d {best_d, line = dist, i}
		}
		if line < 0 {line = 0}
	}
	best := -1
	best_after := false
	for g, i in lay.sh.glyphs {
		if int(g.line) != line {continue}
		// md_block_origin, the draw's own glyph origin: `cx + g.x` dropped lay.indent
		// and resolved every click in a list, quote or fence 3-9 characters right
		// (MD-04). mdparitytest round-trips every drawn glyph through here.
		gx := md_block_origin(lay, cx) + g.x
		if best < 0 {best = i}
		if mx >= gx {
			best = i
			// Past this glyph's midpoint means the boundary is after it. The
			// advance is the next glyph's x on the same line, or the line's own
			// width for the last one.
			adv := f32(0)
			if i + 1 < len(lay.sh.glyphs) && int(lay.sh.glyphs[i + 1].line) == line {
				adv = lay.sh.glyphs[i + 1].x - g.x
			} else {
				adv = max(0, lay.sh.line_boxes[line].width - g.x)
			}
			best_after = mx >= gx + adv * 0.5
		}
	}
	if best < 0 {return {}, false}
	g := lay.sh.glyphs[best]
	off := int(g.off)
	if best_after {
		// One rune past this glyph, inside its own span. utf8 because `off` is a
		// BYTE offset into the span's text and a multi-byte rune must not be split
		// -- a boundary inside a rune would slice the string at copy time.
		if int(g.span) < len(lay.shape) {
			s := lay.shape[g.span].text
			if off < len(s) {off += base.char_at(transmute([]u8)s[off:]).size} else {off = len(s)}
		}
	}
	return Md_Pos{block = blk.start, span = int(g.span), off = off}, true
}

// Does a press have anything in this block to land on? md_pass's selection probe
// passes over a block that drew no glyphs (see its comment there).
@(private = "file")
md_block_has_text :: #force_inline proc(lay: ^Md_Layout) -> bool {return lay != nil && len(lay.sh.glyphs) > 0}

// The rendered position under a client-space point in the preview pane, or
// ok=false when the point is not in the pane at all.
//
// THE hit-test for selection, and the only place the pane's bounds are applied
// to one -- same contract, same reason, as md_preview_link_at directly below.
md_preview_pos_at :: proc(gfx: ^plat.Gfx, text: ^plat.Text, doc: ^Document, px, winw, winh, split_frac, mx, my: f32) -> (Md_Pos, bool) {
	x0, x1, ytop, ybot, ok := md_pane_box(doc, winw, winh, split_frac)
	if !ok {return {}, false}
	if my < ytop || my >= ybot || mx < x0 || mx >= x1 {return {}, false}
	pr := Md_Sel_Probe {
		x = mx,
		y = my,
	}
	md_pass(gfx, nil, text, doc, px, x0, x1, ytop, ybot, doc.md_top, nil, &pr)
	if pr.ok {return pr.pos, true}
	// Below every admitted block: clamp to the end of the last one. A drag into
	// the empty space under a short document should select to the end, which is
	// what every other text view does.
	if pr.last.lay != nil {
		return md_block_pos_at(pr.last, pr.cx, pr.last_y, pr.last_ad, 1e9, pr.last_y + pr.last_ad.h - 1)
	}
	return {}, false
}

@(optimization_mode = "favor_size")
md_preview_link_at :: proc(gfx: ^plat.Gfx, text: ^plat.Text, doc: ^Document, px, winw, winh, split_frac, mx, my: f32) -> (Md_Link_Hit, bool) {
	x0, x1, ytop, ybot, ok := md_pane_box(doc, winw, winh, split_frac)
	if !ok {return {}, false}
	if my < ytop || my >= ybot {return {}, false}
	return md_link_at(markdown_links(gfx, text, doc, px, x0, x1, ytop, ybot, doc.md_top, context.temp_allocator), mx, my)
}

// The preview's scroll fraction for this frame, or 0 when it has no pane. The
// scrollbar's one call: it takes the pane box from md_pane_box, the same
// producer the draw takes, so the thumb cannot be positioned against a pane the
// content was not laid out in.
md_preview_frac :: proc(gfx: ^plat.Gfx, text: ^plat.Text, doc: ^Document, px, winw, winh, split_frac: f32) -> f32 {
	c, ok := md_scroll_ctx(gfx, text, doc, px, winw, winh, split_frac)
	if !ok {return 0}
	return md_scroll_frac(&c, doc.md_top)
}

// The cover strip a pixel-anchored preview owes its own pane, painted over
// [0, ytop) of the pane's columns.
//
// There is no scissor rect in this renderer -- clipping is a strip painted after
// the content (see main.odin's bottom strip and Split's right-half repaint) --
// and a pixel offset means the anchor block is routinely drawn PARTIALLY above
// the pane. Under the byte anchor nothing could sit above ytop, so this is
// net-new and it is not optional: without it the top of the anchor block draws
// across the tab rail's band. Called immediately after the preview's content
// pass and before any chrome, exactly like the bottom strip.
md_preview_clip :: proc(gfx: ^plat.Gfx, qp: ^plat.Quad_Pipeline, doc: ^Document, winw, winh, split_frac: f32) {
	x0, x1, ytop, _, ok := md_pane_box(doc, winw, winh, split_frac)
	if !ok || ytop <= 0 {return}
	l := max(0, x0 - TEXT_MARGIN_X)
	plat.quads_draw(gfx, qp, []plat.Quad{{pos = {l, 0}, size = {x1 + SCROLLBAR_W - l, ytop}, color = doc_canvas_clear()}})
}

// --- the pixel scroll model ------------------------
//
// Everything below moves an Md_Anchor. It is deliberately ALL in this file and
// all built on md_walk: main.odin owns the gestures (wheel, drag, keys) and this
// file owns what a pixel of preview means, so there is no second place that
// knows how tall a block is.
//
// The one rule every procedure here obeys: no walk is unbounded, and no walk is
// seeded from the document's start "to find out where we are". A position is
// resolved from the anchor outwards, over a pane's worth of blocks.

// The inputs every scroll query needs, taken ONCE from md_pane_box -- the same
// producer markdown_draw and markdown_links take their box from. A scroll query
// that measured a different pane than the draw would put the thumb somewhere the
// content is not.
Md_Scroll_Ctx :: struct {
	gfx:     ^plat.Gfx,
	text:    ^plat.Text,
	doc:     ^Document,
	m:       Md_Metrics,
	measure: f32,
	ytop:    f32,
	pane:    f32,
}

md_scroll_ctx :: proc(gfx: ^plat.Gfx, text: ^plat.Text, doc: ^Document, px, winw, winh, split_frac: f32) -> (c: Md_Scroll_Ctx, ok: bool) {
	if html_unready(doc) {return} // nothing to scroll or sync yet
	x0, x1, ytop, ybot, box_ok := md_pane_box(doc, winw, winh, split_frac)
	if !box_ok {return}
	c = {gfx = gfx, text = text, doc = doc, m = md_metrics(text, px), ytop = ytop, pane = max(1, ybot - ytop)}
	_, c.measure = md_content_span(&c.m, x0, x1)
	return c, true
}

// `k` line starts back from `p`, bounded by the line-start scan cap. Safe only
// because its caller bounds `k`.
//
// It used to be the preview's ONLY backward motion; md_para_bounds' backward scan
// is the other one now, and md_runup_start (this proc's single caller) composes
// the two. Both are bounded -- `k` here, md_para_budget / md_para_max_lines there.
@(private = "file")
md_line_start_back :: proc(doc: ^Document, p, k: int) -> int {
	q := clamp(p, 0, doc.pt.length)
	for _ in 0 ..< k {
		if q <= 0 {break}
		s, _ := base.pt_line_start_cap(&doc.pt, q - 1, RENDER_LINE_CAP)
		if s >= q {break}
		q = s
	}
	return q
}

// A byte at or before `p` that IS a block start, and from which a forward walk
// reaches `p`.
//
// That is the invariant, and it is deliberately weaker than "the first byte of
// the block containing `p`", which this used to claim and does not deliver in two
// cases its own body describes below: inside a fence it can answer an earlier
// fence-body line, and inside a collapsed blank run it answers a line that is not
// the chunked block's start. Both are OVERSHOOTS -- a real block start, above
// `p`, costing the walk a little extra distance -- which is all a walk needs and
// all any caller here asks for.
//
// The reason it exists: any byte handed to md_walk -- and so to md_layout_ensure,
// whose cache key is `e.start != p` -- as a block start must actually BE a block
// start. Every resolver that turns a raw byte into a walk entry goes through here
// (md_runup_start below), so a walk always enters a block at its real beginning
// and a block never claims to start where it does not.
//
// This is the fix for the regression the paragraph join shipped. md_layout_build
// is reached not only from a forward block walk, where the entry byte is always a
// real block start, but from md_block_at_byte and md_anchor_walk, whose entry is
// MD_RUNUP_LINES of run-up back from an arbitrary byte. A fixed line run-up
// cannot find the start of a construct of unbounded length: on a hard-wrapped
// document the run-up lands INSIDE the paragraph, md_para_bounds hands back a
// start above it, and the block then claimed `start = p` while holding text from
// the run's true beginning. MEASURED, on md_scroll_selftest's 200-line prose
// fixture: with the editor top at byte 1200, md_anchor_from_top answered block
// 912 -- 1200 minus MD_RUNUP_LINES lines of 12 bytes, exactly -- and the preview
// pane drew from line 0 while the editor half sat at line 100.
//
// Three constructs start above their own first line. This handles two:
//
//   * a PARAGRAPH run, INCLUDING the list item or blockquote it lazily continues.
//     md_para_run produces it and nothing else does, and only when that run is
//     JOINABLE -- a capped run comes back `ok = false` and this falls through to
//     the line start. The refusal is not repeated here: it lives inside
//     md_para_run precisely so this and md_join_run cannot get out of step about
//     which runs are one block. The continuation case is why the count in the line
//     above is unchanged at three rather than four: a wrapped list item is the
//     SAME construct as a wrapped paragraph, one produced by one procedure, and
//     the only thing that changed is where its run is allowed to begin.
//   * FRONT MATTER, which is always [0, md_front_matter_end) and so contains no
//     other block start at all. MD_RUNUP_LINES is 24 and MD_FM_MAX_LINES is 64,
//     so the run-up alone could never clear a card of 25-64 lines -- a divergence
//     md_wheel_selftest measures directly (its 30- and 50-line front-matter
//     fixtures each had exactly one non-reversible up-step) and this closes.
//   * a COLLAPSED BLANK RUN is NOT handled, and that is a decision rather than an
//     oversight. Its block is chunked at MD_BLANK_RUN_MAX, so "the run's first
//     blank line" is not in general the containing block's start, and answering
//     properly means modeling the chunking. The MD_RUNUP_LINES run-up still
//     covers runs up to 24 lines, which is every run in mdtest's fixtures;
//     nothing has yet measured a longer one misbehaving. Recorded as known.
//
// THE ONE STATED EXCEPTION to "returns a block start": a `p` inside a line longer
// than RENDER_LINE_CAP. The line-start scan is capped, so there is no line start
// to return, and the early exit hands `p` itself back -- a byte that is a segment
// boundary of markdown_draw's capped walk, not a block start. It is deliberate
// and bounded, and nothing joins across it (md_para_bounds forces `capped` on
// such an entry, so md_para_run answers `ok = false`), which is what keeps the
// answer usable. mdjointest's pj_case_overlong_line drives it directly.
//
// Cheap on the common path: md_front_matter_end reads exactly one line and
// returns when the document does not open with `---`, and md_para_run's memo
// usually answers without a scan at all.
md_block_start_at :: proc(doc: ^Document, p: int) -> int {
	if doc == nil {return 0}
	q := clamp(p, 0, doc.pt.length)
	if fm_end, _ := md_front_matter_end(doc); fm_end > 0 && q < fm_end {return 0}
	ls, exact := base.pt_line_start_cap(&doc.pt, q, RENDER_LINE_CAP)
	// No line start inside the scan cap: `q` is within a line longer than
	// RENDER_LINE_CAP, which markdown_draw walks in capped segments. Hand back what
	// the caller had rather than a position that is not a line start either -- see
	// the stated exception above.
	if !exact || ls > q {return q}
	if ps, _, _, ok := md_para_run(doc, ls); ok {return ps}
	return ls
}

// The byte a walk RESOLVING `p` must start at: `k` lines of run-up for the
// collapsed gap (see MD_RUNUP_LINES), snapped back to a real block start.
//
// One producer, so the three walks that resolve a byte -- md_anchor_walk,
// md_block_at_byte and md_probe_back -- cannot enter a block at three different
// places. That was the shape of the defect: each of them derived its own entry
// and two of them derived one that was not a block start at all.
@(private = "file")
md_runup_start :: proc(doc: ^Document, p, k: int) -> int {
	return md_block_start_at(doc, md_line_start_back(doc, p, k))
}

// The starting point a forward walk needs so that laying out [s, stop_at) yields
// at least `want_h` pixels -- 9.1's "a screen above", and the only way to move a
// pixel anchor UPWARDS without a document-wide layout.
//
// It works by guessing a line count, walking forward, and doubling out if the
// guess was short. The guess grows geometrically and is capped, so a blank-heavy
// region (where a screen of height can cost thousands of source lines) simply
// stops producing more height rather than walking to the top of the file -- the
// anchor then clamps at the furthest point actually measured, and the next
// scroll step continues from there. The walk that produced the height is
// RETURNED, not thrown away, so the caller pays for one walk and the blocks land
// in the layout cache warm for the frames that follow.
@(private = "file")
md_probe_back :: proc(c: ^Md_Scroll_Ctx, at, stop_at: int, want_h: f32, out: []Md_Walk_Block) -> (n, s: int, total: f32) {
	s = clamp(at, 0, c.doc.pt.length)
	lines := MD_RUNUP_LINES
	// The snap can pin two different line counts to the SAME block start -- a
	// 100-line paragraph swallows both 24 and 96 lines of run-up -- and re-walking
	// an identical span three more times measures nothing new. Breaking keeps
	// (n, s, total) and `out` describing the walk that DID run, which is the same
	// contract the `!reached` branch below protects.
	prev_try := -1
	for _ in 0 ..< 4 {
		try := md_runup_start(c.doc, at, lines)
		if try == prev_try {break}
		prev_try = try
		tn, tt, reached := md_walk(c.gfx, c.text, c.doc, &c.m, c.measure, try, stop_at, try, max(f32), out)
		// The walk could not span [try, stop_at) inside one walk's block budget,
		// so `try` is further back than this model can represent. Keep the last
		// span that did span, which is what the caller's arithmetic assumes --
		// but THIS walk already overwrote `out` with the failed span's blocks,
		// so `out` and (n, s, total) would otherwise describe two different
		// walks. Re-walk the last good `s` to put `out` back in agreement with
		// the numbers being returned.
		if !reached {
			if n > 0 {md_walk(c.gfx, c.text, c.doc, &c.m, c.measure, s, stop_at, s, max(f32), out)}
			break
		}
		n, s, total = tn, try, tt
		// Enough height means enough USABLE height. Both callers refuse to resolve
		// onto the walk's first block unless it is the document's (it has no
		// predecessor here, so its gap is not the document's), so that block's slot
		// does not count. Counting it stopped the probe one block short whenever
		// that block alone covered the request -- a 40-line paragraph, once soft
		// breaks render (6dr) -- and an up-step then clamped onto the second block
		// and lost its remainder: mdjointest's round trip came back 16 px short.
		usable := total
		if try > 0 && tn > 0 {usable -= out[0].gap + out[0].h}
		if usable >= want_h || try <= 0 {break}
		lines *= 4
	}
	return
}

// One wheel step, in preview pixels: the preview's OWN body line height, so a
// notch moves a line of what is on screen rather than a line of the source the
// preview no longer lays out in rows. The notch count the platform reports is
// unchanged, which keeps the feel identical at the default type scale.
md_wheel_px :: proc(c: ^Md_Scroll_Ctx) -> f32 {
	return c.m.body_lead
}

// The block containing byte `b`, and the height of its slot.
//
// Blocks tile the document ([start, next) with no gaps), so "the last block that
// starts at or before b" IS the block containing b -- which a forward walk with
// a stop_at of b+1 produces without a search.
md_block_at_byte :: proc(c: ^Md_Scroll_Ctx, b: int) -> (start, next: int, slot: f32) {
	if c.doc == nil {return}
	target := clamp(b, 0, c.doc.pt.length)
	out := make([]Md_Walk_Block, MD_WALK_BLOCKS, context.temp_allocator)
	// The run-up is what makes the slot returned here the same number md_pass
	// will use; without it the gap above the block would be its own `above`
	// rather than the document's collapsed one. md_runup_start then snaps that
	// run-up onto a real block start, which is what makes the `last.start` this
	// returns a block start too -- a walk entered mid-paragraph produces a first
	// block that begins where nothing begins, and this procedure would hand that
	// straight back as an anchor. See md_block_start_at.
	from := md_runup_start(c.doc, target, MD_RUNUP_LINES)
	n, _, _ := md_walk(c.gfx, c.text, c.doc, &c.m, c.measure, from, target + 1, from, max(f32), out)
	if n == 0 {return target, target + 1, 0}
	last := out[n - 1]
	return last.start, last.next, last.gap + last.h
}

// The cache key for one block's slot, from a context. One producer, so the key
// md_pass writes and the key md_slot_at looks up cannot drift apart.
@(private = "file")
md_slot_key_of :: proc(c: ^Md_Scroll_Ctx, block: int) -> Md_Slot_Key {
	return {
		block    = block,
		rev      = c.doc.revision,
		measure  = c.measure,
		px       = c.m.s,
		ui_scale = c.m.ui_scale,
		faces    = c.m.faces,
		valid    = true,
	}
}

// Record one block's slot on the document, for md_slot_at to find. Called by the
// pass that has just walked it -- see md_pass.
@(private = "file")
md_slot_store :: proc(c: ^Md_Scroll_Ctx, block: int, b: Md_Walk_Block) {
	c.doc.md_slot_key = md_slot_key_of(c, block)
	c.doc.md_slot_next, c.doc.md_slot_h = b.next, b.gap + b.h
}

// Walks md_slot_at had to make because nothing had already measured the block.
// Test-visible on purpose: "the scrollbar's fraction rides the draw's own walk"
// is not observable from the fraction -- a cached and an uncached answer are the
// same number -- so the only honest way to assert it is to count the walks.
md_slot_walks: int

// One block's slot height and extent. Goes through md_anchor_walk for the run-up
// (see MD_RUNUP_LINES): this number is the denominator of the scrollbar's
// fraction and the divisor of its inverse, so it has to be the one the draw uses.
//
// Reads the cache md_pass fills, which is what makes "the one the draw uses"
// literal rather than "computed the same way the draw computes it". On a hit
// this costs a struct compare; on a miss it is the walk it always was.
@(private = "file")
md_slot_at :: proc(c: ^Md_Scroll_Ctx, start: int) -> (next: int, slot: f32) {
	if c.doc == nil {return start + 1, 0}
	if key := md_slot_key_of(c, start); c.doc.md_slot_key == key {
		return c.doc.md_slot_next, c.doc.md_slot_h
	}
	md_slot_walks += 1
	out := make([]Md_Walk_Block, MD_WALK_BLOCKS, context.temp_allocator)
	n, idx := md_anchor_walk(c, start, 1, out)
	if n == 0 {return start + 1, 0}
	md_slot_store(c, start, out[idx])
	return out[idx].next, out[idx].gap + out[idx].h
}

// The scroll position as ONE monotone scalar: bytes, with the fraction of the
// anchor block that is scrolled past.
//
// This is what the scrollbar maps and what its drag inverts, and the two are
// EXACT inverses by construction -- md_scroll_to_fraction rebuilds an anchor
// whose scalar is the number it was given, so grabbing the thumb and holding
// still moves nothing. (That property is vscrollbar_geo's, hard won; see its
// comment. The fraction is here rather than plain bytes for the same reason
// vscrollbar_geo divides by doc_max_top and not pt.length: without it the thumb
// reads 1.0 while a block of travel is still left.)
md_scroll_scalar :: proc(c: ^Md_Scroll_Ctx, a: Md_Anchor) -> f32 {
	next, slot := md_slot_at(c, a.block)
	f := clamp(a.px / max(1, slot), 0, 1)
	return f32(a.block) + f * f32(max(1, next - a.block))
}

// The last anchor with content still to show: the position at which the document
// ends exactly at the pane's bottom edge. The preview's own doc_max_top.
//
// This is the fix for the measured defect 2b recorded: the preview covers about
// three times as much SOURCE per screen as the editor does (a blank run is one
// zero-height block), so the editor's doc_max_top let the preview scroll a long
// way past its own last block and show nothing new. Its ceiling is its own now.
//
// Computed from the document's END, backwards -- one pane of layout, never the
// document -- and cached on the key every term of it depends on, so scrolling
// (which moves none of them) costs nothing after the first frame.
md_max_anchor :: proc(c: ^Md_Scroll_Ctx) -> Md_Anchor {
	doc := c.doc
	if doc == nil || doc.pt.length <= 0 {return {}}
	key := Md_Max_Key {
		rev      = doc.revision,
		measure  = c.measure,
		px       = c.m.s,
		ui_scale = c.m.ui_scale,
		pane     = c.pane,
		faces    = c.m.faces,
		valid    = true,
	}
	if doc.md_max_key == key {return doc.md_max}
	out := make([]Md_Walk_Block, MD_WALK_BLOCKS, context.temp_allocator)
	n, s, total := md_probe_back(c, doc.pt.length, max(int), c.pane, out)
	a := Md_Anchor{s, 0}
	if rel := total - c.pane; rel > 0 && n > 0 {
		// Same rule as md_scroll_px's upward branch: the walk's first block has no
		// predecessor here, so it is only a legitimate anchor when it is the
		// document's own first block.
		lo := 0 if s <= 0 else min(1, n - 1)
		a = md_at_offset(out[:n], lo, max(rel, out[lo].slot_top))
	}
	// The fraction's denominator, computed here because this is where the key is
	// written and because it is a function of exactly the same terms. Costs one
	// md_slot_at on a miss -- a resize, a zoom, a monitor change or an edit -- and
	// nothing on the scroll frames in between, which is the case that matters.
	doc.md_max, doc.md_max_key = a, key
	doc.md_max_scalar = md_scroll_scalar(c, a)
	return a
}

// Is `a` at or past `b` in scroll order? Byte first, pixels inside a block --
// the same order md_scroll_scalar is monotone in, without its walk.
@(private = "file")
md_anchor_ge :: #force_inline proc(a, b: Md_Anchor) -> bool {
	return a.block > b.block || (a.block == b.block && a.px >= b.px)
}

// Clamp an anchor into [{0,0}, md_max_anchor]. Every producer of an anchor ends
// here, so "you cannot scroll past the end" is one expression and not five.
md_scroll_clamp :: proc(c: ^Md_Scroll_Ctx, a: Md_Anchor) -> Md_Anchor {
	mx := md_max_anchor(c)
	if md_anchor_ge(a, mx) {return mx}
	if a.block <= 0 && a.px <= 0 {return {}}
	return a
}

// Move the preview by `dy` PIXELS. Positive is down. 9.1 item 4, as a gesture.
md_scroll_px :: proc(c: ^Md_Scroll_Ctx, a: Md_Anchor, dy: f32) -> Md_Anchor {
	if c.doc == nil || dy == 0 {return a}
	out := make([]Md_Walk_Block, MD_WALK_BLOCKS, context.temp_allocator)
	res := a
	if dy > 0 {
		// One pane past the target, so the blocks the next frame draws are laid
		// out here and the frame after it is a cache hit -- 9.1's "a screen
		// below", on the gesture that needs it.
		n, idx := md_anchor_walk(c, a.block, a.px + dy + c.pane, out)
		if n == 0 {return a}
		target := out[idx].slot_top + a.px + dy
		// A step larger than the walk could span lands at the furthest position
		// the walk actually MEASURED, and the next step continues from there --
		// md_probe_back's header states the same rule for the other direction. The
		// height limit above normally makes this a no-op (the walk is asked for the
		// step plus a pane, so the target is inside it); what it bounds is the walk
		// truncating on its block budget or on MD_MAX_EMPTY_BLOCKS instead, where
		// the offset past the last slot names a distance over blocks nothing has
		// laid out. Without it md_at_offset's past-the-walk case below would carry
		// that unmeasured distance into `px`.
		last := out[n - 1]
		res = md_at_offset(out[:n], idx, min(target, last.slot_top + last.gap + last.h))
	} else {
		// 9.1's "a screen above": ask the probe for the step PLUS a pane, so the
		// blocks above the new position are warm rather than rebuilt next frame.
		n, s, total := md_probe_back(c, a.block, a.block, -dy + c.pane, out)
		target := total + a.px + dy
		if n == 0 {
			// The probe could not move: md_line_start_back(doc, p, k) returns `p`
			// only for p == 0, so n == 0 IS "the anchor is in the document's first
			// block", and `target` is then simply a.px + dy measured from byte 0.
			// This used to return {s, 0} and DISCARD the target, which teleported
			// every up-step taken inside block 0 to the top of the document --
			// reachable on any file whose first block is taller than one wheel
			// notch, which is any heading, any fence, any front-matter card and any
			// wrapping paragraph. The clamp at 0 is the top of the document; the
			// clamp at the other end is md_scroll_clamp's, as everywhere else.
			res = {s, max(0, target)}
		} else {
			// Never resolve onto the walk's FIRST block unless it is the document's
			// -- that one has no predecessor here, so its gap is its own `above`
			// and not the document's collapsed one (MD_RUNUP_LINES). Clamping to
			// the second block instead costs one block of travel on a jump larger
			// than the probe could reach; the next step continues from there.
			lo := 0 if s <= 0 else min(1, n - 1)
			res = md_at_offset(out[:n], lo, max(target, out[lo].slot_top))
		}
	}
	return md_scroll_clamp(c, res)
}

// The anchor naming the position `target` in a walk's own space, searched from
// `lo` forward. One place resolves an offset to an anchor, so the invariant
// px in [0, gap + h) holds however the offset was arrived at.
//
// A target past everything the walk measured names a position in the block
// AFTER the last one -- which is what `next` is, and which on the UPWARD path is
// the anchor block itself, since md_probe_back's walk deliberately stops at it
// (stop_at == a.block). So a step smaller than the anchor's own offset has no
// entry in the walk to land in, and that is the common case, not an edge: it is
// every up-step of less than px.
//
// This used to clamp the offset into the last entry's slot instead, which
// emitted px == gap + h: the next block's {start, 0} written in the previous
// block's coordinates. That is the same PLACE on screen, so it looked harmless,
// and it is not -- it breaks the [0, gap + h) invariant this procedure's header
// claims to be the one guarantor of, it loses the sub-block remainder (a notch
// up from px = 32 returned the previous block's last pixel rather than px = 2),
// and md_scroll_scalar's `px / slot` then reads 1.0, putting the scrollbar thumb
// a whole block ahead of the content.
@(private = "file")
md_at_offset :: proc(w: []Md_Walk_Block, lo: int, target: f32) -> Md_Anchor {
	for i in lo ..< len(w) {
		b := w[i]
		if target < b.slot_top + b.gap + b.h {
			return {b.start, max(0, target - b.slot_top)}
		}
		if i == len(w) - 1 {
			return {b.next, max(0, target - (b.slot_top + b.gap + b.h))}
		}
	}
	if lo < len(w) {return {w[lo].start, 0}}
	return {}
}

// The scroll position as a fraction of the scrollable range, for the scrollbar.
// 0 at the top, exactly 1 at md_max_anchor -- so the thumb's BOTTOM meets the
// track's bottom when the document's last block does the pane's, which is the
// property vscrollbar_geo's comment exists to protect.
// The denominator comes from md_max_anchor's cache and not from a second
// md_scroll_scalar. This used to call md_scroll_scalar TWICE, each one an
// md_slot_at -> md_anchor_walk with a 24-line run-up and a 256-entry
// Md_Walk_Block array, from inside render_frame, over blocks markdown_draw had
// laid out three lines earlier -- 3.322 ms a frame against the draw's 1.660.
// Both halves are now lookups: the denominator on Md_Max_Key (a scroll moves no
// term of it) and the numerator on the slot md_pass published.
md_scroll_frac :: proc(c: ^Md_Scroll_Ctx, a: Md_Anchor) -> f32 {
	if c.doc == nil {return 0}
	md_max_anchor(c) // ensures md_max_scalar holds this key's denominator
	den := c.doc.md_max_scalar
	if den <= 0 {return 0}
	return clamp(md_scroll_scalar(c, a) / den, 0, 1)
}

// The inverse of md_scroll_frac, for a scrollbar drag. Exact: the anchor this
// returns has the scalar it was asked for (see md_scroll_scalar).
md_scroll_to_fraction :: proc(c: ^Md_Scroll_Ctx, frac: f32) -> Md_Anchor {
	if c.doc == nil {return {}}
	// md_max_anchor's cached scalar, the same field md_scroll_frac divides by --
	// so the map and its inverse multiply and divide by literally one number
	// rather than by two walks that have to agree. (It also takes the drag off
	// the walk: a held thumb asks for this every frame.)
	md_max_anchor(c)
	t := clamp(frac, 0, 1) * c.doc.md_max_scalar
	start, next, slot := md_block_at_byte(c, int(t))
	px := (t - f32(start)) / f32(max(1, next - start)) * slot
	return md_scroll_clamp(c, {start, clamp(px, 0, slot)})
}

// 9.4, "scroll sync by block, not by line": the preview position that
// corresponds to the editor's top line. The editor stays byte-anchored and the
// preview is pixel-anchored, so the sync is a MAPPING -- this is the map, and
// md_anchor_top_byte below is its inverse.
md_anchor_from_top :: proc(c: ^Md_Scroll_Ctx, top: int) -> Md_Anchor {
	start, _, _ := md_block_at_byte(c, top)
	return md_scroll_clamp(c, {start, 0})
}

// The other direction of 9.4's sync: the source line the editor should put at
// its top when the preview is at `a`.
//
// THE MAPPING IS STILL BY BLOCK, AND NOW IT INTERPOLATES INSIDE ONE. The owner, live
// use 2026-09-03: *"the scroll is weird, it's blocky… it should be smooth"*. This
// returned the block's own first line and threw `a.px` away, so scrolling the
// preview left the editor STILL until the anchor crossed into the next block and
// then jumped it a whole paragraph or fence at once. The preview moved smoothly
// and the pane beside it lurched, which is what "blocky" describes.
//
// the design's rule survives intact, because it is a rule about IDENTITY: *"scroll sync
// by block, not by line. Line-based sync drifts the moment a heading or a code
// fence changes height."* The anchor is still a block -- nothing here counts
// lines from the top of the document, so nothing can drift -- and the pixels are
// resolved only WITHIN that block, where the two views describe the same bytes.
// Recorded as C9 in the gap register: the effect is overruled, the reason is kept.
//
// The interpolation matches **`md_scroll_to_fraction`** (:5989), which maps the
// other way — a scalar position to `{block, px}` — by the same proportion of the
// same `md_block_at_byte` slot. They are deliberately the same arithmetic so the
// two cannot disagree about what "half way through this block" means.
//
// NOT an exact inverse, and the comment here used to claim one under a procedure
// name (`md_anchor_from_frac`) that does not exist — the whole-branch review
// caught both. `px` is lossy through the round trip, because this collapses to a
// LINE start below. That is harmless in the only direction it runs: the sync
// re-anchors the preview from the editor only when the EDITOR moved, and
// md_anchor_from_top (the procedure that actually sits directly above) discards
// `px` outright when it does. A future reader should not look here for an
// invariant no code provides.
//
// A LINE START, not the interpolated byte itself: doc.top is the byte of a
// visible ROW, so an arbitrary interior byte is not a legal value for it. With
// wrap on (Split forces it) a logical line start is still a valid visual row
// start -- the first one of that line -- so this is coarser than per-visual-row
// and never invalid, which is the right way round for a value the editor's whole
// coordinate system reads.
md_anchor_top_byte :: proc(c: ^Md_Scroll_Ctx, a: Md_Anchor) -> int {
	if c.doc == nil {return 0}
	blk := clamp(a.block, 0, c.doc.pt.length)
	if a.px <= 0 {return base.pt_line_start(&c.doc.pt, blk)}
	start, next, slot := md_block_at_byte(c, blk)
	// A zero-height or empty block has no interior to be part way through.
	if slot <= 0 || next <= start {return base.pt_line_start(&c.doc.pt, blk)}
	frac := clamp(a.px / slot, 0, 1)
	target := start + int(frac * f32(next - start))
	return base.pt_line_start(&c.doc.pt, clamp(target, start, max(start, next - 1)))
}

// 9.1's one surviving pixel -> content mapping: "click-to-sync-scroll, which
// only needs the nearest BLOCK, not the nearest glyph. Store each block's y
// range and binary-search it."
//
// The y ranges are the walk's, so they are the ranges the draw used; the search
// is a binary one over them because they are sorted by construction. Returns the
// start byte of the block under `y`, and false when the pane holds nothing.
md_block_at_y :: proc(c: ^Md_Scroll_Ctx, a: Md_Anchor, y: f32) -> (start: int, ok: bool) {
	if c.doc == nil {return}
	// Outside the pane: refused here rather than left to the clamp below, which
	// otherwise answers for a y meant for the status bar or the find bar just as
	// readily as it does for an actual block.
	//
	// This is the ONLY copy of that predicate now. md_split_click_gate carried a
	// second one and no longer does (see its comment): it called nothing but this
	// procedure, so its copy could never refuse a press this one would accept.
	// MEASURED, so the division of labor is on the record rather than assumed:
	// of the three "gate:" cases that read as pane-bound checks, only the FIND BAR
	// is actually refused by this line. The status bar and the empty strip below
	// the last drawn block are both inside or below the pane's rows and are
	// refused by the PLACEMENT further down instead (2026-07-29 review, F5:
	// there is no "fit test" left to refuse them -- md_place_next's admit
	// decision does, via the `rel >= last.blk...admit.h` bound just past the
	// binary search below; its twin in main.odin, md_split_click_gate, already
	// says it this way). Deleting this line therefore costs exactly one case --
	// which is one more than zero, which is why it stays here while the
	// duplicate went.
	if y < c.ytop || y >= c.ytop + c.pane {return}
	out := make([]Md_Walk_Block, MD_WALK_BLOCKS, context.temp_allocator)
	n, idx := md_anchor_walk(c, a.block, a.px + c.pane, out)
	if n == 0 {return}
	// The blocks the pane PUT ON SCREEN come from md_place_next, the same
	// procedure md_pass paints from -- not from a fit test written out again here.
	// md_anchor_walk's budget is a HEIGHT limit, not "did this block fit inside
	// ybot", so a block that straddles the pane's bottom edge is walked (and
	// cached) but only partly painted; without consulting the placement, a click
	// in the strip below the last PAINTED line clamps onto lines that were never
	// drawn -- the same "clamps to whatever the binary search's last entry is"
	// shape the pane bound above exists to close off, just for a y still inside
	// the pane.
	//
	// This used to be a hand-written mirror of md_pass's loop, and its own comment
	// said so. Under per-line admission a mirror is not survivable: the two copies
	// would have to agree about how many LINES of the last block were painted, not
	// just about one height. See md_place_next.
	y0 := c.ytop - a.px - out[idx].slot_top
	pl := md_placer(out, idx, n, y0, c.ytop, c.ytop + c.pane)
	last: Md_Placed
	cnt := 0
	// The last placed block's index in `out`, for the binary search below: the
	// placer walks `out` in order from `idx`, so this is idx + cnt - 1.
	for {
		p, ok := md_place_next(&pl)
		if !ok {break}
		last = p
		cnt += 1
	}
	if cnt == 0 {return}
	rel := (y - c.ytop) + a.px + out[idx].slot_top // into the walk's own space
	// `admit.h`, not `blk.h`: the last block on screen may be a partial one, and
	// the rows below its admitted lines hold nothing to click.
	if rel >= last.blk.slot_top + last.blk.gap + last.admit.h {return}
	lo, hi := idx, idx + cnt - 1
	for lo < hi {
		mid := (lo + hi + 1) / 2
		if out[mid].slot_top <= rel {lo = mid} else {hi = mid - 1}
	}
	return out[lo].start, true
}

// Collect one block's link rectangles, gated exactly as the editor pane's are:
// underlined implies openable. The color a link's TEXT draws in is not gated
// -- a markdown link is a link in the document whether or not the target
// resolves -- but the affordance and the click are, which is the invariant
// links.odin's header states.
// Where a block's GLYPHS start, horizontally. The single producer: the draw
// places the shaped run at this x and the link rects are offset from this x, so
// the underline, the hit-test and the ink are the same geometry by
// construction rather than by two call sites agreeing.
md_block_origin :: #force_inline proc(lay: ^Md_Layout, cx: f32) -> f32 {return cx + lay.indent}

@(private = "file")
md_block_links :: proc(doc: ^Document, lay: ^Md_Layout, cx, ytop: f32, ad: Md_Admit, out: ^[dynamic]Md_Link_Hit) {
	x := md_block_origin(lay, cx)
	for b in lay.boxes {
		// A line the pane did not admit has no glyphs on screen, so it has no link
		// either. Same `ad.lines` the draw filters its glyphs by, out of the same
		// Md_Admit -- so an unpainted line cannot be clickable.
		if b.line >= ad.lines {continue}
		if b.span < 0 || b.span >= len(lay.spans) {continue}
		sp := lay.spans[b.span]
		if .Wiki in sp.style && len(sp.url) > 0 {
			// `[[#heading]]` names a place in this note and no file: no link yet.
			if md_wiki_file(sp.url) == "" {continue}
			// P1: Ctrl+click opens the project notes beside this file, or says there is none.
			append(out, md_wiki_hit(doc, sp.url, {pos = {x + b.x, ytop + b.y}, size = {b.w, b.h}}, ytop + b.baseline))
			continue
		}
		if .Allow in sp.style {
			// H5: the placeholder's action, from the SAME box the glyphs
			// are drawn in. Only a shadow lays one out (html_embed).
			if act := html_action_of(doc, sp.url); act != .None {
				append(out, Md_Link_Hit{rect = {pos = {x + b.x, ytop + b.y}, size = {b.w, b.h}}, base_y = ytop + b.baseline, url = sp.url, text = sp.url, action = act})
			}
			continue
		}
		if .Link not_in sp.style || len(sp.url) == 0 {continue}
		url, anchor := sp.url, ""
		l: Link
		lok: bool
		if is_shadow(doc) {
			// H5: the HTML reader's shadow names its targets `nwt:N` (or `#id`);
			// resolved HERE, the one producer every consumer of these hits reads.
			url, l, anchor, lok = html_link_target(doc, sp.url)
		} else {
			l, lok = link_whole(sp.url)
		}
		if !lok || (anchor == "" && !link_gate_visible(doc, url, l)) {continue}
		w := b.w
		// The external-link icon is part of the link (it sits in the <a>'s padding):
		// the span's LAST box reaches over it, from the icon's own rectangle.
		if .Ext in sp.style && md_span_last_box(lay, b) {
			ix, _, is := md_link_icon_rect(b, lay.shape[b.span].px)
			w = max(w, ix + is - b.x)
		}
		append(out, Md_Link_Hit {
			text_w = b.w,
			rect   = {pos = {x + b.x, ytop + b.y}, size = {w, b.h}},
			base_y = ytop + b.baseline,
			url    = url,
			text   = url,
			link   = l,
			anchor = anchor,
		})
	}
}

// Is `b` the last box of its span (the fragment a wrapped span ENDS on)?
md_span_last_box :: proc(lay: ^Md_Layout, b: Md_Span_Box) -> bool {
	for o in lay.boxes {
		if o.span == b.span && o.line > b.line {return false}
	}
	return true
}

// Paint one laid-out block at (cx, ytop), as much of it as `ad` admitted.
// Consumes the layout and produces no geometry of its own beyond the decorations
// that are not text: every glyph position comes from lay.sh, every span
// rectangle from lay.boxes.
//
// `ad` is md_block_admit's answer, handed down rather than recomputed here. Its
// two consequences: `ad.h` is the height every FULL-WIDTH band this block paints
// (a fence body's background, a quote's bars) must use, since the band may not
// run past the last admitted line; and `ad.lines` is the line cutoff for the
// glyphs and for every rectangle in lay.boxes. A band drawn to lay.h under a
// partial admit is exactly the overhang the admit test exists to prevent.
@(private = "file")
// `x1` here is THE COLUMN'S RIGHT EDGE (cx + the width md_content_span returned),
// not the pane's. The caller resolves it; everything in this procedure that
// stretches to "the right" -- the fence bands, the rule, the front-matter card,
// the table extent clamp and its column rules -- therefore stops where the
// reader's column stops.
//
// It used to be the pane's own x1, which was harmless while the column was always
// the pane. C7 made the column a choice, and under .Center at a wide window the
// difference is 222px: a fenced block's background, a thematic break and a
// front-matter card all painted a fifth of the pane past the text they belong to,
// and past the right margin as well. The whole-branch review caught it; the seam
// assertion that should have caught it compared md_content_span's own output
// against md_content_span's own output for another state, which is the producer
// agreeing with itself.
md_block_draw :: proc(gfx: ^plat.Gfx, qp: ^plat.Quad_Pipeline, text: ^plat.Text, doc: ^Document, m: ^Md_Metrics, lay: ^Md_Layout, cx, x1, ytop: f32, ad: Md_Admit, blk_start := -1, trow := -1) {
	x := md_block_origin(lay, cx)
	pal := md_palette()
	// The selection, UNDER everything this block draws (the UI design: "Selection
	// uses selection_doc"). First so the glyphs, the rules and the quote bars all
	// read on top of it, the same ordering the current-line tint uses in the
	// editor and for the same reason.
	//
	// ONE QUAD PER VISUAL LINE, not per glyph -- the design's "Selection is a run of
	// rects, not per-glyph. One instance per visual line, so only visible lines
	// cost anything." The run is [first selected glyph's left, last selected
	// glyph's right] on each line, which for a full line is the whole line.
	// The zebra band goes UNDER the selection, which goes under everything else:
	// a selected cell has to read as selected, and at 1.05:1 against Bg_Base the
	// band would otherwise wash out the highlight sitting on it. Same layering
	// argument the editor's current-line tint makes for going first.
	//
	// ad.h, not lay.h -- a row whose second wrapped line the pane refused must not
	// have its band painted below the glyphs that were admitted, the same bound
	// the fence body's background and the quote bar take.
	if qp != nil && md_zebra_row(trow) && ad.h > 0 {
		w := min(md_table_extent(lay.tcols), x1 - x)
		if w > 0 {
			plat.quads_draw(gfx, qp, []plat.Quad{{pos = {x, ytop}, size = {w, ad.h}, color = pal.table_zebra}})
		}
	}
	// (The selection itself is painted further down, AFTER every background this
	// block owns -- see the call above shaped_draw.)	// PAIRING GUARD. The kinds that `return` inside the
	// switch below must be EXACTLY the kinds md_kind_lines calls indivisible, and
	// the kinds that fall through to shaped_draw (below the switch) must be
	// exactly the ones it calls divisible -- two hand-written expressions of the
	// same fact, and until now nothing checked they agreed. `reached_shaped` is
	// set true at the one place shaped_draw is actually called; the deferred
	// check fires for EVERY block this proc ever draws, so a kind added to one
	// side without the other panics the first time that kind is painted, rather
	// than silently reducing `shaped_draw`'s `lines` to 1 and dropping every
	// visual line but the first (see F4: the very next task shapes table cells,
	// which turns `.Table` from an early return into a fall-through, and this is
	// what stops `.Table` landing on only one side of the pairing).
	reached_shaped := false
	defer if reached_shaped != md_kind_lines(lay.cls.kind) {
		fmt.panicf(
			"md_block_draw: kind %v reaches shaped_draw=%v but md_kind_lines says divisible=%v -- add/remove it on BOTH sides (see F4)",
			lay.cls.kind, reached_shaped, md_kind_lines(lay.cls.kind),
		)
	}
	// The kinds that return inside this switch are the ones md_kind_lines calls
	// indivisible, so md_block_lines is 1 for them, so an admitted one is always
	// `whole` and ad.h == lay.h. They keep reading lay.h: it says "the block's own
	// height", which for them is the truth, and swapping in ad.h would only
	// obscure that they cannot be partial.
	switch lay.cls.kind {
	case .Blank:
		return
	case .Front_Matter:
		// The properties panel is text and its pills (md_cont_draw): nothing of its
		// own to paint under the glyphs, which fall through to shaped_draw.
	case .Rule:
		plat.quads_draw(gfx, qp, []plat.Quad{{pos = {cx + lay.cbox, md_cont_px(ytop)}, size = {x1 - lay.crpad - cx - lay.cbox, md_cont_px(ytop + lay.h) - md_cont_px(ytop)}, color = pal.rule}})
		return
	case .Fence_Open:
		r := m.fence_radius
		md_box_part(gfx, qp, cx + lay.cbox, md_cont_px(ytop), x1 - lay.crpad - cx - lay.cbox, md_cont_px(ytop + lay.h), r, true, false, pal.code_bg)
		if lay.label != "" {
			lpx := md_label_px(m)
			asc, _, _ := plat.text_vmetrics(text, lpx, .Body)
			plat.text_draw(gfx, text, lay.label, cx + lay.cbox + m.fence_pad_x, ytop + m.fence_pad + asc, lpx, g_theme[.Md_Muted], .Body)
		}
		return
	case .Fence_Close:
		r := m.fence_radius
		md_box_part(gfx, qp, cx + lay.cbox, md_cont_px(ytop), x1 - lay.crpad - cx - lay.cbox, md_cont_px(ytop + lay.h - lay.ctail), r, false, true, pal.code_bg) // not the closing callouts' tail
		return
	case .Table:
		// Decoration only. The CELLS fall through to shaped_draw below, from
		// lay.sh -- there is no table-specific text path left, which is what made
		// links in cells work again and what removed the second producer of cell
		// geometry that md_col_x / md_draw_table_row were.
		//
		// Both quads below read lay.tcols, the geometry the layout fitted and the
		// shaper placed the glyphs against, and ad.h, the height the pane actually
		// admitted -- a rule or a column rule painted to lay.h under a partial
		// admit is the overhang the admit test exists to prevent (same reason as
		// Fence_Body's band).
		// OBSIDIAN'S GRID: every cell in a 1 px --table-border-color border that
		// collapses with its neighbors' -- so a rule at the top of every row, one at
		// each column boundary, the two outer edges, and the bottom only on the last
		// row. Square corners, and the header row on --table-header-background.
		// Built per row, because a table arrives as one block per row.
		//
		// ad.h, never lay.h, for every quad here. A partially admitted last row
		// must not paint a bottom edge below the glyphs the pane accepted, which is
		// the same overhang rule Fence_Body's band follows -- and a bottom edge drawn
		// mid-table says "the table ends here" about a table that does not.
		{
			tw := min(md_table_extent(lay.tcols), x1 - x)
			if tw > 0 && !lay.cls.is_sep {
				edge := md_table_border()
				rule := pal.table_rule
				if lay.cls.tbl_first {
					plat.quads_draw(gfx, qp, []plat.Quad{{pos = {x, ytop}, size = {tw, ad.h}, color = pal.table_head}})
				}
				qs := make([dynamic]plat.Quad, 0, len(lay.tcols) + 4, context.temp_allocator)
				append(&qs, plat.Quad{pos = {x, ytop}, size = {tw, edge}, color = rule})
				append(&qs, plat.Quad{pos = {x, ytop}, size = {edge, ad.h}, color = rule})
				append(&qs, plat.Quad{pos = {x + tw - edge, ytop}, size = {edge, ad.h}, color = rule})
				// Each column's LEFT border, from the one geometry the shaper placed the
				// text against: its text edge less the padding and the border.
				for col, i in lay.tcols {
					if i == 0 {continue}
					bx := col.x - md_table_cell_pad() - edge
					if bx < tw {append(&qs, plat.Quad{pos = {x + bx, ytop}, size = {edge, ad.h}, color = rule})}
				}
				if lay.cls.tbl_last {
					append(&qs, plat.Quad{pos = {x, ytop + ad.h - edge}, size = {tw, edge}, color = rule})
				}
				plat.quads_draw(gfx, qp, qs[:])
			}
		}
		if lay.cls.is_sep {
			// NOTHING. The separator used to draw its own md_rule, centered in a
			// full-height row -- which was right when the table had no card around
			// it. The design draws the header on bg_raised with the body plain beneath and
			// NO line between them: the band's color change is the boundary, and a
			// rule on top of it is a second answer to the same question.
			//
			// The row is a hairline tall now (see md_layout_build), so there is also
			// nowhere left to center anything in.
		}
		// The column rules are the grid's above (one producer: each column's left
		// border from lay.tcols), not a second set down the middle of a gutter.
	case .Para:
		// A `$$` math block (P10) sits on the code background, as a fence body does.
		if lay.label != "" {
			r := m.fence_radius
			plat.quads_draw(gfx, qp, []plat.Quad{{pos = {cx + lay.cbox, md_cont_px(ytop)}, size = {x1 - lay.crpad - cx - lay.cbox, md_cont_px(ytop + ad.h) - md_cont_px(ytop)}, color = pal.code_bg, radius = {r, r, r, r}}})
		}
		// An embed's notice sits on a card, as Obsidian's .mod-empty does.
		if lay.embed_msg {
			r := m.fence_radius
			plat.quads_draw(gfx, qp, []plat.Quad{{pos = {cx + lay.cbox, md_cont_px(ytop)}, size = {x1 - lay.crpad - cx - lay.cbox, md_cont_px(ytop + ad.h) - md_cont_px(ytop)}, color = pal.code_bg, radius = {r, r, r, r}}})
		}
		// A note embed (P2): the accent bar down its left edge, its admitted height.
		if lay.embed.kind == .Note && !lay.embed_msg {
			plat.quads_draw(gfx, qp, []plat.Quad{{pos = {cx + lay.cbox, md_cont_px(ytop)}, size = {sx(MD_EMBED_BORDER), md_cont_px(ytop + ad.h) - md_cont_px(ytop)}, color = g_theme[.Md_Accent]}})
		}
		// A decoded image (item 1), cropped to what the pane admitted.
		if lay.img_key != "" && lay.img_h > 0 {
			if img := md_img_peek(lay.img_key); img != nil {
				v1 := clamp(ad.h / lay.img_h, 0, 1)
				md_img_draw(gfx, img, md_cont_px(cx + lay.cbox), md_cont_px(ytop), lay.img_w, lay.img_h, v1)
			}
		}
	case .Fence_Body:
		// ad.h, not lay.h: a wrapped code line whose second half the pane refused
		// must not have its background band painted below the glyphs that were.
		plat.quads_draw(gfx, qp, []plat.Quad{{pos = {cx + lay.cbox, md_cont_px(ytop)}, size = {x1 - lay.crpad - cx - lay.cbox, md_cont_px(ytop + ad.h) - md_cont_px(ytop)}, color = pal.code_bg}})
	case .Quote:
		// The bars are the CONTAINER's now, not the block's: md_cont_draw paints one
		// per enclosing blockquote from the path, bridging the gap to the block above
		// when it shares the quote, so consecutive quote paragraphs read as one quote
		// with one continuous bar. They were drawn here per block, with a
		// gap in the bar at every block boundary.
	case .List:
		lx := cx + lay.marker // md_layout_build's own number, not a second copy
		if lay.cls.task {
			// A real box, not literal brackets, and the TICK carries the state as
			// well as the tone -- never color alone.
			bs := m.task_box
			asc, _, _ := plat.text_vmetrics(text, m.body, .Body)
			ltop, _, lh := md_marker_line(lay, asc)
			by := ytop + md_task_box_dy(ltop, lh, bs)
			edge := hairline()
			bq: [4 + MD_TICK_STEPS * 2]plat.Quad
			nq := 0
			if lay.cls.task_done {
				// FILLED, with the tick knocked out in the page color -- the design's mockup
				// is `bg=#d99b62 fg=#221f1c r=3px`. A done item should read as done from
				// across the pane; an outline reads as a control nobody has touched.
				r := edge * 3
				bq[0] = {pos = {lx, by}, size = {bs, bs}, color = pal.box_fill, radius = {r, r, r, r}}
				nq = 1 + md_tick_quads(lx, by, bs, pal.box_tick, bq[1:])
			} else {
				bc := pal.box_border
				bq[0] = {pos = {lx, by}, size = {bs, edge}, color = bc}
				bq[1] = {pos = {lx, by + bs - edge}, size = {bs, edge}, color = bc}
				bq[2] = {pos = {lx, by}, size = {edge, bs}, color = bc}
				bq[3] = {pos = {lx + bs - edge, by}, size = {edge, bs}, color = bc}
				nq = 4
			}
			plat.quads_draw(gfx, qp, bq[:nq])
		} else if len(lay.cls.bullet) > 0 {
			asc, _, _ := plat.text_vmetrics(text, m.body, .Body)
			_, base_y, _ := md_marker_line(lay, asc)
			plat.text_draw(gfx, text, lay.cls.bullet, lx, ytop + base_y, md_bullet_px(m), pal.marker, .Body) // --list-marker-color is --text-faint, the dimmest text tier (6dr; was Accent)
		}
	case .Heading:
	}

	// --- span decorations, then the glyphs -----------------------------------
	//
	// Every rectangle below comes from lay.boxes, which md_span_boxes produced
	// from the shaper's own glyph positions. The inline-code background, the
	// strike rule and the link underline are therefore the SAME geometry the
	// link hit-test accepts; there is no second derivation anywhere.
	//
	// `b.line >= ad.lines` is the line cutoff. It is applied to every box loop
	// here, to the glyphs through shaped_draw's own `lines` argument, and to the
	// link rects in md_block_links -- all off the one `ad.lines`, so a refused line
	// has neither ink nor decoration nor a hit rectangle.
	for b in lay.boxes {
		if b.line >= ad.lines {continue}
		if b.span < 0 || b.span >= len(lay.spans) {continue}
		sp := lay.spans[b.span]
		bx, by := x + b.x, ytop + b.y
		if sp.style & {.Code, .Kbd, .Math} != {} && .Link not_in sp.style {
			r := m.code_radius
			// 0.3 em of the CODE size -- Obsidian's `code { padding: 0.15em 0.3em }`.
			// It used to be half the corner radius, which is a coincidence rather than
			// a reason: the two moved together whenever the radius was tuned, and at
			// radius 3 that left 1.5px, so a code span touched the words either side.
			// THE SHAPER'S padding since batch 4 (lay.shape[i].pad_l, md_inline_box):
			// the chip paints exactly the room the text around it was moved by.
			pad := lay.shape[b.span].pad_l
			plat.quads_draw(gfx, qp, []plat.Quad{{pos = {bx - pad, by}, size = {b.w + pad * 2, b.h}, color = pal.code_bg, radius = {r, r, r, r}}})
		}
	}
	// THE SELECTION, over every background of this block and under its glyphs.
	// It used to be painted first, under everything -- and Selection_Doc is
	// opaque, so the fence body's code_bg band, the math and embed cards and the
	// inline-code chip each painted over it: a selection from a heading across a
	// code block lit the heading and the line after and left the code dark, while
	// Ctrl+C copied the code. Only the glyphs and the hairline decorations
	// below (underline, strike, rule) go on top of it.
	if qp != nil && blk_start >= 0 {
		md_draw_selection(gfx, qp, doc, lay, cx, ytop, ad, blk_start)
	}
	colors := make([][4]f32, len(lay.spans), context.temp_allocator)
	for s, i in lay.spans {colors[i] = s.color}
	reached_shaped = true // the pairing guard's flag -- see the defer above
	// The text on the selection band has its colors from theme_on_selection, as in the editor.
	// md_sel_glyphs is the band's own predicate (md_glyph_selected), so the recolored
	// glyphs are the banded ones. nil with no selection.
	sel_on := md_sel_glyphs(doc, lay, blk_start) if qp != nil && blk_start >= 0 else nil
	on_colors: [][4]f32
	if sel_on != nil {
		on_colors = make([][4]f32, len(colors), context.temp_allocator)
		for c, i in colors {on_colors[i] = theme_on_selection(c)}
	}
	plat.shaped_draw(gfx, text, &lay.sh, lay.shape, x, ytop, g_theme[.Md_Text], colors, ad.lines, sel_on, on_colors)
	// Synthetic emphasis, only where a real face is missing. With Georgia loaded
	// this never runs; on a machine whose body family ships no bold it is what
	// keeps a heading from rendering at weight 400. The second pass draws ONLY
	// the emphasized spans -- shaped_draw skips a glyph whose color is fully
	// transparent -- so it cannot embolden the prose around them.
	if !plat.text_has_style(text, .Body, .Bold) {
		any := false
		for s, i in lay.spans {
			if .Bold in s.style && .Code not_in s.style {
				colors[i] = s.color
				any = true
			} else {
				colors[i] = {0, 0, 0, 0}
			}
		}
		if any {plat.shaped_draw(gfx, text, &lay.sh, lay.shape, x + hairline(), ytop, g_theme[.Md_Text], colors, ad.lines, sel_on, on_colors)}
	}
	for b in lay.boxes {
		if b.line >= ad.lines {continue}
		if b.span < 0 || b.span >= len(lay.spans) {continue}
		sp := lay.spans[b.span]
		spx := lay.shape[b.span].px
		// A link is ALWAYS underlined, as Obsidian draws `.external-link` (6dr): the
		// preview has no Ctrl affordance to reveal it, so the line is the cue that
		// the run is clickable. Just under the baseline, where Chromium puts it.
		if .Link in sp.style || .Under in sp.style {
			plat.quads_draw(gfx, qp, []plat.Quad{{pos = {x + b.x, ytop + b.baseline + max(1, spx * 0.1)}, size = {b.w, hairline()}, color = sp.color}})
		}
		// The external-link icon, in the padding after the link's last fragment
		// (md_link_icon_rect: the same square the hit-test reaches over).
		if .Ext in sp.style && md_span_last_box(lay, b) {
			ix, iy, is := md_link_icon_rect(b, spx)
			iq: [16]plat.Quad
			n := md_link_icon_quads(x + ix, ytop + iy, is, pal.link_icon, iq[:])
			plat.quads_draw(gfx, qp, iq[:n])
		}
		// A DONE task is struck through as well as muted, as Obsidian does (6dr).
		// (Not through a code span: its own background already sets it apart, and a
		// line across a code chip reads as a rendering fault.)
		if .Strike not_in sp.style && !(lay.cls.kind == .List && lay.cls.task_done && .Code not_in sp.style) {continue}
		// At the x-height center per the UI design 9.2 -- through the middle of the
		// lowercase, not through the baseline, or it reads as a slipped
		// underline.
		plat.quads_draw(gfx, qp, []plat.Quad{{pos = {x + b.x, ytop + b.baseline - spx * 0.28}, size = {b.w, hairline()}, color = sp.color}})
	}
	// h1 and h2 carry a rule (9.2 item 1), on the LAST row of the block's own
	// height -- md_layout_build already made room for it, so this consumes that
	// height rather than reaching past it.
	//
	// `ad.whole` gates it, and md_line_bottom is why that is the right gate: the
	// last line's admitted bottom IS lay.h, so a heading whose rule the pane cannot
	// hold is not `whole` and the rule is not painted. A wrapped h2 with three of
	// four lines on screen would otherwise get its rule under line three.
	if ad.whole && lay.cls.kind == .Heading && md_head_rules(lay.cls.level) {
		plat.quads_draw(gfx, qp, []plat.Quad{{pos = {cx, ytop + lay.h - hairline()}, size = {x1 - cx, hairline()}, color = g_theme[.Md_Rule]}})
	}
}


@(private = "file")
md_heading_level :: proc(s: string) -> int {
	n := 0
	for n < len(s) && s[n] == '#' {n += 1}
	if n >= 1 && n <= 6 && n < len(s) && s[n] == ' ' {return n}
	return 0
}

md_is_rule :: proc(s: string) -> bool {
	t := strings.trim_space(s)
	if len(t) < 3 {return false}
	c := t[0]
	if c != '-' && c != '*' && c != '_' {return false}
	for i in 0 ..< len(t) {
		if t[i] != c && t[i] != ' ' {return false}
	}
	return true
}

@(private = "file")
md_quote :: proc(s: string) -> (bool, string) {
	q, c, _ := md_quote_depth(s)
	return q, c
}

// A blockquote, with its NESTING DEPTH. `>> a` is a quote inside a quote and
// used to render exactly like `> a` -- md_quote stripped one marker and returned
// the rest verbatim, so the second ">" became part of the text. The UI design 9.2
// lists "blockquote, nested" as one item for that reason.
md_quote_depth :: proc(s: string) -> (is_quote: bool, content: string, depth: int) {
	rest := s
	for {
		t := strings.trim_left(rest, " ")
		if !strings.has_prefix(t, ">") {break}
		rest = t[1:]
		depth += 1
	}
	if depth == 0 {return false, "", 0}
	return true, strings.trim_left(rest, " "), depth
}

// A list item: returns the bullet to draw ("•" or "1."), the content, and the
// nesting depth from the leading indent.
@(private = "file")
md_list :: proc(line: string) -> (bullet, content: string, depth: int) {
	i := 0
	for i < len(line) && (line[i] == ' ' || line[i] == '\t') {
		depth += 2 if line[i] == '\t' else 1
		i += 1
	}
	depth /= 2
	rest := line[i:]
	if len(rest) >= 2 && (rest[0] == '-' || rest[0] == '*' || rest[0] == '+') && rest[1] == ' ' {
		return "•", strings.trim_left(rest[2:], " "), depth
	}
	// ordered: digits then '.' or ')'
	j := 0
	for j < len(rest) && rest[j] >= '0' && rest[j] <= '9' {j += 1}
	// A SLICE of `line`, not a clone: the block layout cache holds an owned copy
	// of the source line and every field of Md_Class points into it, so a marker
	// cloned into the frame arena here would dangle the moment the cache outlived
	// the frame that built it.
	if j > 0 && j + 1 < len(rest) && (rest[j] == '.' || rest[j] == ')') && rest[j + 1] == ' ' {
		return rest[:j + 1], strings.trim_left(rest[j + 2:], " "), depth
	}
	return "", "", 0
}

@(private = "file")
md_is_table_sep :: proc(s: string) -> bool {
	for i in 0 ..< len(s) {
		switch s[i] {
		case '|', '-', ':', ' ', '\t':
		case:
			return false
		}
	}
	return strings.contains(s, "-")
}

// Single source for "is this row a separator": the measure and the draw used to
// each trim their own copy of the line before checking, which agreed only
// incidentally. Both now call this on the same untrimmed line.
@(private = "file")
md_row_is_sep :: proc(line: string) -> bool {
	return md_is_table_sep(strings.trim_left(line, " \t"))
}

// md_draw_table_row and md_col_x are GONE (2026-07-29). They were the second
// producer of table cell geometry -- a row's glyphs placed from character cells at
// the draw site, while the widths those cells came from were computed in
// md_table_measure -- and that is precisely why a link inside a table cell could
// not be given a rectangle. A table row's cells now go through the shaper
// (plat.shape_columns, from md_layout_build's .Table case), so the glyph positions,
// the wrap points, the column rules and the link rects all come out of one place.
// The only thing this removal loses is the "│" glyph, replaced by a quad that can
// span a wrapped row's full height.

// --- the parity dump ---------------------------------------------------
//
// The preview as a box tree in Obsidian's vocabulary, for tools/obsidian-ref's
// comparer. Two halves, and the split is the point:
//
//   md_dump_capture  rides md_pass (its `dump` argument) and COPIES what the walk
//                    placed -- md_block_origin, the placed y, the layout's own
//                    height, span boxes and glyphs. No coordinate is computed
//                    here that the draw did not already use (Shape B).
//   md_dump_tree     is pure over those copies: it groups the flat per-line blocks
//                    into the containers they imply (blockquote, ul/ol > li, pre,
//                    table) and serializes. Unit-tested by `mddumptest`.
//
// The grouping is the dump's, not the preview's: the preview has no containers
// (that is batch 2's container path), and the dump states what the flat model
// amounts to so the comparer can show where it differs from Obsidian's tree.

Md_Dump_Box :: struct {
	line:       int,
	x, y, w, h: f32, // client pixels
	first:      rune, // the first glyph of this span on this line
}

Md_Dump_Run :: struct {
	style:  Md_Styles,
	color:  [4]f32,
	px:     f32,
	set:    plat.Font_Set,
	family: string,
	text:   string,
	boxes:  []Md_Dump_Box,
}

Md_Dump_Block :: struct {
	kind:       Md_Kind,
	level:      int,
	bullet:     string,
	task, done: bool,
	is_sep:     bool,
	tbl_first:  bool,
	start, end: int,
	x, y, w, h: f32, // glyph origin, placed top, wrap width at the origin, height
	gap:        f32,
	marker:     [4]f32, // list bullet / checkbox box; zero when none
	lines:      int,
	tcols:      []Md_Table_Col,
	runs:       []Md_Dump_Run,
	glyphs:     []Md_Dump_Glyph, // only when Md_Dump.want_glyphs
	// The block's base face, for the leaf element's own css.
	px, lead:   f32,
	set:        plat.Font_Set,
	family:     string,
	color:      [4]f32,
	// --- containers: md_cont_dump_nodes groups by these ---
	path:       Md_Path,
	ctitle:     bool,
	fnote:      int,
	ctail:      f32, // h includes this much closing-callout margin + padding
	folded:     bool, // a collapsed callout's title (its body is not in the walk)
	lpad:       f32, // a list item's padding on each edge (m.list_pad), inside h
	label:      string, // lay.label: a math or mermaid block (P10)
}

Md_Dump :: struct {
	blocks:           [dynamic]Md_Dump_Block,
	cx, ytop, column: f32,
	m:                Md_Metrics,
	want_glyphs:      bool, // also copy every drawn glyph (the hit-test seam tests)
	// Where the blocks are, and no text of them: what the pointer asks in every frame. The
	// text costs all glyphs of a block for each of its lines.
	places_only:      bool,
}

when NEWTPAD_TESTS {
	md_dump_runs_made: int // the runs of text that md_dump_capture copied
}

// One DRAWN glyph: where shaped_draw put it (md_block_origin + g.x), the middle of
// its line box, its advance, and the position it is.
Md_Dump_Glyph :: struct {
	x, y, adv: f32,
	span, off: int,
	r:         rune,
}

// The base face a block's leaf is set in -- the same choices md_layout_build makes.
@(private = "file")
md_dump_base :: proc(text: ^plat.Text, m: ^Md_Metrics, lay: ^Md_Layout) -> (px, lead: f32, set: plat.Font_Set, col: [4]f32) {
	px, lead, set, col = m.body, m.body_lead, .Body, g_theme[.Md_Text]
	#partial switch lay.cls.kind {
	case .Heading:
		lv := clamp(lay.cls.level, 1, 6)
		px, lead, col = m.head[lv], m.head_lead[lv], g_theme[.Md_Heading]
		set = md_heading_set(text, lv)
	case .Fence_Body, .Fence_Open, .Fence_Close:
		px, lead, set, col = m.code, m.body_lead, md_code_set(text), g_theme[.Md_Code]
	case .Table:
		px, lead = m.body, md_table_lead(m)
	case .Quote:
		col = g_theme[.Md_Quote]
	}
	if len(lay.spans) > 0 && lay.cls.kind != .Fence_Body && lay.cls.kind != .Table {
		// The first prose span's color is what the leaf's own text is drawn in.
		for sp in lay.spans {
			if sp.style == {} || sp.style == {.Bold} {col = sp.color;break}
		}
	}
	return
}

@(private = "file")
md_dump_capture :: proc(text: ^plat.Text, d: ^Md_Dump, blk: Md_Walk_Block, cx, y: f32) {
	lay := blk.lay
	if lay == nil {return}
	a := context.temp_allocator
	b := Md_Dump_Block {
		kind      = lay.cls.kind,
		level     = lay.cls.level,
		task      = lay.cls.task,
		done      = lay.cls.task_done,
		is_sep    = lay.cls.is_sep,
		tbl_first = lay.cls.tbl_first,
		start     = blk.start,
		end       = blk.end,
		gap       = blk.gap,
	}
	b.bullet = strings.clone(lay.cls.bullet, a)
	b.path, b.ctitle, b.ctail, b.fnote = lay.cls.path, lay.cls.ctitle, blk.ctail, lay.cls.fnote
	b.folded = blk.folded
	b.label = lay.label // "math" / "mermaid": dumped as Obsidian's div, not a p or pre
	if lay.cls.kind == .List {b.lpad = lay.px * 0.075} // = md_metrics' list_pad at this S
	b.x = md_block_origin(lay, cx)
	b.y = y
	b.w = max(0, lay.wrap_w - lay.indent)
	b.h = blk.h
	b.lines = len(lay.sh.line_boxes)
	b.px, b.lead, b.set, b.color = md_dump_base(text, &d.m, lay)
	b.family = plat.text_set_family(text, b.set)
	if len(lay.tcols) > 0 {
		b.tcols = make([]Md_Table_Col, len(lay.tcols), a)
		copy(b.tcols, lay.tcols)
	}
	if lay.cls.kind == .List {
		m := &d.m
		asc, _, _ := plat.text_vmetrics(text, m.body, .Body)
		lx := cx + lay.marker // md_block_draw's own expression
		ltop, _, lh := md_marker_line(lay, asc)
		if lay.cls.task {
			b.marker = {lx, y + md_task_box_dy(ltop, lh, m.task_box), m.task_box, m.task_box}
		} else if len(lay.cls.bullet) > 0 {
			w := f32(0)
			for r in lay.cls.bullet {w += plat.text_advance(nil, text, r, md_bullet_px(m), .Body)}
			b.marker = {lx, y + ltop, w, lh}
		}
	}
	if d.places_only {
		append(&d.blocks, b)
		return
	}
	when NEWTPAD_TESTS {md_dump_runs_made += len(lay.shape)}
	runs := make([]Md_Dump_Run, len(lay.shape), a)
	for sp, i in lay.shape {
		r := &runs[i]
		r.text = strings.clone(sp.text, a)
		r.px, r.set = sp.px, sp.set
		r.family = plat.text_set_family(text, sp.set)
		if i < len(lay.spans) {r.style, r.color = lay.spans[i].style, lay.spans[i].color}
		// A heading's weight is the ELEMENT's (h1-h6 css), not a <strong> run: md_layout_build
		// adds .Bold to every heading span, which is that weight, not emphasis.
		if lay.cls.kind == .Heading {r.style -= {.Bold}}
		bx := make([dynamic]Md_Dump_Box, 0, 1, a)
		for bb in lay.boxes {
			if bb.span != i {continue}
			first: rune
			for g in lay.sh.glyphs {
				if int(g.span) == i && int(g.line) == bb.line {first = g.r;break}
			}
			if sp.rise != 0 {
				// A raised or lowered span (a footnote ref, <sup>, <sub>) reports its OWN
				// text box, as Chromium's getClientRects does: the face's ascent+descent
				// (Segoe UI: 1.079 + 0.251 em) about the shifted baseline. The line box
				// would put it on the line's center, which is not where its ink is.
				// Reported in the SAME convention as the line's plain text, whose box top
				// stands for its text top: offset by the difference of the two text tops
				// (the raised face is 1/1.2 of the line's, md_inline_box).
				top := y + bb.y + (sp.px * 1.2 - sp.px) * 1.079 - sp.rise
				append(&bx, Md_Dump_Box{line = bb.line, x = b.x + bb.x, y = top, w = bb.w, h = sp.px * 1.33, first = first})
				continue
			}
			append(&bx, Md_Dump_Box{line = bb.line, x = b.x + bb.x, y = y + bb.y, w = bb.w, h = bb.h, first = first})
		}
		r.boxes = bx[:]
	}
	b.runs = runs
	if d.want_glyphs {
		gs := make([]Md_Dump_Glyph, len(lay.sh.glyphs), a)
		for g, i in lay.sh.glyphs {
			li := int(g.line)
			adv := f32(0)
			if i + 1 < len(lay.sh.glyphs) && int(lay.sh.glyphs[i + 1].line) == li {
				adv = lay.sh.glyphs[i + 1].x - g.x
			} else if li < len(lay.sh.line_boxes) {
				adv = max(0, lay.sh.line_boxes[li].width - g.x)
			}
			lb := lay.sh.line_boxes[li] if li < len(lay.sh.line_boxes) else plat.Shaped_Line{}
			// b.x is md_block_origin, the x md_block_draw hands shaped_draw.
			gs[i] = {x = b.x + g.x, y = y + lb.top + lb.h * 0.5, adv = adv, span = int(g.span), off = int(g.off), r = g.r}
		}
		b.glyphs = gs
	}
	append(&d.blocks, b)
}

// The dump of `doc` from its top in an explicit pane, for headless tests.
md_dump_for_test :: proc(gfx: ^plat.Gfx, text: ^plat.Text, doc: ^Document, px, x0, x1, ytop, ybot: f32, glyphs := false) -> Md_Dump {
	d := Md_Dump {
		blocks      = make([dynamic]Md_Dump_Block, 0, 64, context.temp_allocator),
		want_glyphs = glyphs,
	}
	md_pass(gfx, nil, text, doc, px, x0, x1, ytop, ybot, Md_Anchor{}, nil, nil, &d)
	return d
}

// THE SEAM TEST FOR MD-04: every glyph the draw placed, probed a quarter of the way
// into its advance through the selection hit-test's own pass, must resolve to that
// glyph's own position. Returns the probe count, the misses and the first miss.
md_hit_roundtrip_for_test :: proc(gfx: ^plat.Gfx, text: ^plat.Text, doc: ^Document, px, x0, x1, ytop, ybot: f32) -> (probes, bad: int, first: string) {
	d := md_dump_for_test(gfx, text, doc, px, x0, x1, ytop, ybot, true)
	for b in d.blocks {
		for g in b.glyphs {
			if g.r == ' ' || g.r == '\n' || g.adv <= 0 {continue}
			pr := Md_Sel_Probe {
				x = g.x + g.adv * 0.25,
				y = g.y,
			}
			md_pass(gfx, nil, text, doc, px, x0, x1, ytop, ybot, Md_Anchor{}, nil, &pr)
			probes += 1
			want := Md_Pos{block = b.start, span = g.span, off = g.off}
			if !pr.ok || !md_pos_eq(pr.pos, want) {
				bad += 1
				if first == "" {
					first = fmt.tprintf("%v block %d glyph %q at x=%.1f -> %d/%d/%d (want %d/%d/%d)", b.kind, b.start, g.r, g.x, pr.pos.block, pr.pos.span, pr.pos.off, want.block, want.span, want.off)
				}
			}
		}
	}
	return
}

// One node of the serialized tree. `parent` is an index into the same list.
Md_Dump_Node :: struct {
	d, parent:  int,
	tag, cls:   string,
	x, y, w, h: f32,
	text:       string,
	lines:      []Md_Dump_Box,
	css:        bool,
	px, lead:   f32,
	set:        plat.Font_Set,
	family:     string,
	color:      [4]f32,
	weight:     int, // the CSS weight asked for, where it is not the face's own (a heading)
	// The decoration colors md_block_draw paints for this element, from the same
	// md_palette() (6dt); alpha 0 = not painted. `fg` is a marker glyph's color,
	// `tick` a checked box's tick.
	deco:       bool,
	fg, bg:     [4]f32,
	border:     [4]f32,
	tick:       [4]f32,
}

// The weight a node reports: the one it ASKED for when it has one (a heading's
// md_heading_weight, which is also what chose its face), otherwise its face's.
@(private = "file")
md_dump_weight :: proc(n: Md_Dump_Node) -> int {
	if n.weight > 0 {return n.weight}
	#partial switch n.set {
	case .Heading:
		return 700
	case .Body_Bold, .Body_Bold_Italic:
		return 600 if strings.has_suffix(n.family, "Semibold") else 700
	}
	return 400
}

@(private = "file")
// EVERY role whose color this is, joined by '|'. A color carries no role of its
// own once it is baked into a span, and several roles share a value (a plain fence
// and a link can both be one hue), so naming only the first would report a role
// that was never asked for. compare.py treats the field as a set.
md_dump_role :: proc(c: [4]f32) -> string {
	sb := strings.builder_make(context.temp_allocator)
	for col, r in g_theme {
		if col != c {continue}
		if strings.builder_len(sb) > 0 {strings.write_byte(&sb, '|')}
		fmt.sbprintf(&sb, "%v", r)
	}
	return strings.to_string(sb)
}

// Group the captured blocks into containers and return the nodes, pre-order.
// Pure: reads only `d`. Container rects are the union of their children.
md_dump_nodes :: proc(d: ^Md_Dump, allocator := context.temp_allocator) -> []Md_Dump_Node {
	// Batch 2: the grouping follows each block's CONTAINER PATH (markdown_containers.odin)
	// instead of inferring containers from a kind and a level.
	return md_cont_dump_nodes(d, allocator)
}

@(private = "file")
md_dump_num :: proc(sb: ^strings.Builder, v: f32) {
	r := f64(int(f64(v) * 10 + (0.5 if v >= 0 else -0.5))) / 10
	if r == f64(int(r)) {fmt.sbprintf(sb, "%d", int(r))} else {fmt.sbprintf(sb, "%.1f", r)}
}

@(private = "file")
md_dump_str :: proc(sb: ^strings.Builder, s: string) {
	strings.write_byte(sb, '"')
	for r in s {
		switch r {
		case '"':
			strings.write_string(sb, "\\\"")
		case '\\':
			strings.write_string(sb, "\\\\")
		case '\n':
			strings.write_string(sb, "\\n")
		case '\r':
			strings.write_string(sb, "\\r")
		case '\t':
			strings.write_string(sb, "\\t")
		case:
			if r < 0x20 {fmt.sbprintf(sb, "\\u%04x", int(r))} else {strings.write_rune(sb, r)}
		}
	}
	strings.write_byte(sb, '"')
}

@(private = "file")
md_dump_rgb :: proc(c: [4]f32) -> string {
	ch :: proc(v: f32) -> int {return clamp(int(v * 255 + 0.5), 0, 255)}
	return fmt.tprintf("rgb(%d, %d, %d)", ch(c[0]), ch(c[1]), ch(c[2]))
}

// A node's decoration colors as css keys (no braces, no trailing comma). A
// background that is not painted is `transparent`, as Chromium reports it.
@(private = "file")
md_dump_deco :: proc(sb: ^strings.Builder, n: Md_Dump_Node) {
	strings.write_string(sb, "\"background-color\":")
	md_dump_str(sb, md_dump_rgb(n.bg) if n.bg.a > 0 else "rgba(0, 0, 0, 0)")
	if n.border.a > 0 {
		strings.write_string(sb, ",\"border-left-color\":")
		md_dump_str(sb, md_dump_rgb(n.border))
	}
	if n.tick.a > 0 {
		strings.write_string(sb, ",\"--tick\":")
		md_dump_str(sb, md_dump_rgb(n.tick))
	}
	if n.fg.a > 0 && !n.css {
		strings.write_string(sb, ",\"color\":")
		md_dump_str(sb, md_dump_rgb(n.fg))
	}
}

// The nodes as JSON, in refresh.mjs's shape: one object per line, keys sorted,
// coordinates relative to the column's top-left (cx, ytop), one decimal.
md_dump_tree :: proc(d: ^Md_Dump, sb: ^strings.Builder) {
	nodes := md_dump_nodes(d)
	strings.write_string(sb, "[")
	for n, i in nodes {
		strings.write_byte(sb, '{')
		if n.deco && !n.css {
			// A decoration-only element (pre, blockquote, a marker): its painted
			// colors and nothing else.
			strings.write_string(sb, "\"css\":{")
			md_dump_deco(sb, n)
			strings.write_string(sb, "},")
		}
		if n.css {
			strings.write_string(sb, "\"css\":{")
			if n.deco {md_dump_deco(sb, n);strings.write_byte(sb, ',')}
			strings.write_string(sb, "\"color\":")
			md_dump_str(sb, md_dump_rgb(n.color))
			strings.write_string(sb, ",\"font-size\":\"")
			md_dump_num(sb, n.px)
			strings.write_string(sb, "px\",\"font-style\":")
			italic := n.set == .Body_Italic || n.set == .Body_Bold_Italic
			md_dump_str(sb, "italic" if italic else "normal")
			fmt.sbprintf(sb, ",\"font-weight\":\"%d\"", md_dump_weight(n))
			if n.lead > 0 {
				strings.write_string(sb, ",\"line-height\":\"")
				md_dump_num(sb, n.lead)
				strings.write_string(sb, "px\"")
			}
			strings.write_string(sb, "},")
		}
		strings.write_string(sb, "\"cls\":")
		md_dump_str(sb, n.cls)
		fmt.sbprintf(sb, ",\"d\":%d", n.d)
		if n.css {
			strings.write_string(sb, ",\"font\":")
			md_dump_str(sb, n.family)
		}
		if n.tag == "#text" {
			strings.write_string(sb, ",\"lines\":[")
			for l, k in n.lines {
				if k > 0 {strings.write_byte(sb, ',')}
				strings.write_byte(sb, '[')
				md_dump_num(sb, l.x - d.cx);strings.write_byte(sb, ',')
				md_dump_num(sb, l.y - d.ytop);strings.write_byte(sb, ',')
				md_dump_num(sb, l.w);strings.write_byte(sb, ',')
				md_dump_num(sb, l.h);strings.write_byte(sb, ',')
				buf: [4]u8
				eb, en := utf8.encode_rune(l.first)
				copy(buf[:], eb[:en])
				md_dump_str(sb, string(buf[:en]) if l.first != 0 else "")
				strings.write_byte(sb, ']')
			}
			strings.write_byte(sb, ']')
		} else {
			strings.write_string(sb, ",\"r\":[")
			md_dump_num(sb, n.x - d.cx);strings.write_byte(sb, ',')
			md_dump_num(sb, n.y - d.ytop);strings.write_byte(sb, ',')
			md_dump_num(sb, n.w);strings.write_byte(sb, ',')
			md_dump_num(sb, n.h)
			strings.write_byte(sb, ']')
		}
		if n.css {
			strings.write_string(sb, ",\"role\":")
			md_dump_str(sb, md_dump_role(n.color))
		}
		strings.write_string(sb, ",\"tag\":")
		md_dump_str(sb, n.tag)
		if n.tag == "#text" {
			strings.write_string(sb, ",\"text\":")
			md_dump_str(sb, n.text)
		}
		// No newline between nodes: a driver reply is ONE line on the pipe. The
		// comparer writes the one-node-per-line file form.
		strings.write_string(sb, "}," if i + 1 < len(nodes) else "}")
	}
	strings.write_string(sb, "]")
}

// The preview of `doc` from its top, as the driver's `preview` command answers it:
// the pane md_pane_box gives this window, walked by md_pass with the dump on.
// Refuses (ok=false) unless the whole document was placed -- a reference fixture
// that does not fit the pane would be compared against half of itself.
md_preview_dump :: proc(gfx: ^plat.Gfx, text: ^plat.Text, doc: ^Document, px, winw, winh, split_frac: f32, sb: ^strings.Builder) -> (ok: bool, why: string) {
	x0, x1, ytop, ybot, pok := md_pane_box(doc, winw, winh, split_frac)
	if !pok {return false, "no preview pane (the document is not in Preview or Split)"}
	d := Md_Dump {
		blocks = make([dynamic]Md_Dump_Block, 0, 64, context.temp_allocator),
	}
	_, shown := md_pass(gfx, nil, text, doc, px, x0, x1, ytop, ybot, Md_Anchor{}, nil, nil, &d)
	// `shown` is the last placed block's END, which sits ON its newline: a document
	// ending in one is wholly placed at length - 1.
	if shown + 1 < doc.pt.length {
		return false, fmt.tprintf("the document does not fit the pane: placed %d of %d bytes", shown, doc.pt.length)
	}
	total := f32(0)
	if n := len(d.blocks); n > 0 {total = d.blocks[n - 1].y + d.blocks[n - 1].h - ytop}
	strings.write_string(sb, ",\"head\":{\"column\":[")
	md_dump_num(sb, d.cx);strings.write_byte(sb, ',')
	md_dump_num(sb, ytop);strings.write_byte(sb, ',')
	md_dump_num(sb, d.column);strings.write_byte(sb, ',')
	md_dump_num(sb, total)
	fmt.sbprintf(sb, "],\"md_column\":%q,\"px\":", fmt.tprintf("%v", d.m.column))
	md_dump_num(sb, d.m.s)
	fmt.sbprintf(sb, ",\"ui_scale\":%v,\"blocks\":%d", UI_SCALE, len(d.blocks))
	// The page color, so a caller can tell which theme drew this (run.py refuses a
	// dump whose page is not the reference's --background-primary, 6dt).
	strings.write_string(sb, ",\"page\":")
	md_dump_str(sb, md_dump_rgb(doc_canvas_clear()))
	// Image decodes still in flight: a caller re-asks rather than compare placeholders.
	fmt.sbprintf(sb, ",\"images_pending\":%v", md_images_pending())
	strings.write_byte(sb, '}')
	strings.write_string(sb, ",\"nodes\":")
	md_dump_tree(&d, sb)
	return true, ""
}
