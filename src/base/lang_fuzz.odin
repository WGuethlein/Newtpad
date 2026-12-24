#+build-project-name !product
// Layer: base -- the language-definition fuzzer, shared by `odin test src\base`
// (a small seeded run) and the program's `langfuzztest` mode (the 10,000-
// definition run). Grammar-aware: it writes definitions that mostly PARSE, so
// the engine rather than the parser takes the beating, and lines drawn from the
// bytes those definitions care about.
//
// Asserted on every (definition, line): never a crash; tokens sorted, non-empty,
// in bounds and of kind .Lang; steps within LANG_ROW_STEPS; the same answer
// twice; and a state that does not depend on `out` (nil) or on the step budget
// (0) -- matches never change state. The resync validator is run on every line
// for crashes. Uses context.random_generator and the temp allocator.
package base

import "core:fmt"
import "core:math/rand"
import "core:strings"
import "core:time"

@(private = "file")
FUZZ_ATOMS := []string{"a", "b", `\d`, `\w`, `\s`, ".", "[a-c]", "[^x]", `\b`, "(a|b)", "(", ")", "|", "*", "+", "?", "{2,3}", "^", `\]`, "x", "é", "(a*)*", "(\\w+\\s?)+"}
@(private = "file")
FUZZ_BYTES := "ab x/*\"'#-;=<>{}()[]\\\t09_é\r!"

lang_tokens_valid :: proc(toks: []Token, line_len: int) -> bool {
	prev := 0
	for t in toks {
		if t.start < prev || t.len <= 0 || t.start + t.len > line_len || t.kind != .Lang {return false}
		prev = t.start + t.len
	}
	return true
}

// Returns the number of failures; `report`, when given, hears each one.
lang_fuzz :: proc(defs, lines_per: int, roles: Lang_Roles, report: proc(msg: string)) -> (bad: int) {
	toks: [512]Token
	parsed := 0
	for di in 0 ..< defs {
		// One in eight is built to escape the budget: near-miss begins and markers
		// on one byte, and lines of that byte (lang_fuzz_adversarial).
		adv := di % 8 == 7
		src: string
		adv_bytes: string
		if adv {src, adv_bytes = lang_fuzz_adversarial()} else {src = lang_fuzz_def()}
		d, perrs, _, ok := lang_parse(src, roles)
		if !ok {
			// An adversarial definition is written to parse: if it does not, the
			// fuzzer has stopped testing what it says it tests.
			if adv {
				bad += 1
				if report != nil {report(fmt.tprintf("an adversarial definition did not parse: %v\n%s", perrs, src))}
			}
			continue
		}
		parsed += 1
		state := Lex_State.Normal
		for li in 0 ..< lines_per {
			line := lang_fuzz_adv_line(adv_bytes) if adv && li % 4 == 0 else lang_fuzz_line()
			ln := line
			if len(ln) > 0 && ln[len(ln) - 1] == '\r' {ln = ln[:len(ln) - 1]}
			n, s := lex_lang(&d, line, state, toks[:])
			if lang_last_steps > LANG_ROW_STEPS + 1 {
				bad += 1
				if report != nil {report(fmt.tprintf("steps %d over the budget on %q", lang_last_steps, line))}
			}
			if len(line) >= 2048 {
				// The work must be the charged steps plus something linear with a
				// small constant: the best of three runs within 100 us + 60 ns a
				// byte + 150 ns a step (a step that emits a token costs most) in an
				// unoptimized build. The worst uncharged shape measured ~12 ns a
				// byte; the budget escape this exists for (a match re-checked byte by
				// byte against 16 begins) was ~170 ns a byte, ~1.4 ms an 8 KB row.
				best := max(i64)
				for _ in 0 ..< 3 {
					t0 := time.tick_now()
					lex_lang(&d, line, state, toks[:])
					best = min(best, i64(time.tick_since(t0)))
				}
				bound := i64(100_000 + 60 * len(line) + 150 * lang_last_steps)
				// Beside other work a run is interrupted, and three in a row can be. What is
				// slow by itself is slow in every one of them.
				for _ in 0 ..< 40 {
					if best <= bound {break}
					time.sleep(time.Millisecond)
					t0 := time.tick_now()
					lex_lang(&d, line, state, toks[:])
					best = min(best, i64(time.tick_since(t0)))
				}
				if best > bound {
					bad += 1
					if report != nil {report(fmt.tprintf("a %d-byte row took %d ns (bound %d ns, %d steps)\n%s", len(line), best, bound, lang_last_steps, src))}
				}
			}
			if !lang_tokens_valid(toks[:n], len(ln)) {
				bad += 1
				if report != nil {
					why := ""
					prev := 0
					for t, k in toks[:n] {
						if t.start < prev || t.len <= 0 || t.start + t.len > len(ln) || t.kind != .Lang {
							why = fmt.tprintf("token %d %v after end %d (line %d bytes)", k, t, prev, len(ln))
							break
						}
						prev = t.start + t.len
					}
					report(fmt.tprintf("bad tokens on %q: %s\n%s", line, why, src))
				}
			}
			_, s0 := lex_lang(&d, line, state, nil)
			_, s1 := lex_lang_limit(&d, line, state, toks[:], 0)
			n2, s2 := lex_lang(&d, line, state, toks[:])
			if s0 != s || s1 != s || n2 != n || s2 != s {
				bad += 1
				if report != nil {report(fmt.tprintf("state depends on out/budget or is not deterministic on %q\n%s", line, src))}
			}
			_ = lang_resync_valid(&d, line, rand.int_max(len(line) + 2))
			state = s
		}
		lang_destroy(&d)
	}
	if parsed < defs / 4 {
		bad += 1
		if report != nil {report(fmt.tprintf("only %d of %d generated definitions parsed -- the fuzzer is testing the parser, not the engine", parsed, defs))}
	}
	return
}

lang_fuzz_def :: proc() -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "format = 1\nid = \"fuzz\"\nname = \"Fuzz\"\n")
	if rand.int_max(2) == 0 {strings.write_string(&b, "[syntax]\nline_comment = [\"#\", \"//\"]\noperators = \"=<>-\"\npunctuation = \";{}\"\n")}
	for _ in 0 ..< rand.int_max(5) {
		begins := []string{`"`, "'", "/*", `"""`, "<!--", "[["}
		ends := []string{`"`, "'", "*/", `"""`, "-->", "]]"}
		k := rand.int_max(len(begins))
		ml := rand.int_max(2) == 0
		fmt.sbprintf(&b, "[[region]]\nrole = \"Syn_String\"\nbegin = '%s'\nend = '%s'\nmultiline = %v\n", begins[k], ends[k], ml)
		if rand.int_max(3) == 0 {strings.write_string(&b, "escape = '\\'\n")}
		if rand.int_max(4) == 0 {strings.write_string(&b, "prefix = \"ab\"\n")}
		if ml && begins[k] != ends[k] && rand.int_max(3) == 0 {strings.write_string(&b, "nest = true\n")}
	}
	for _ in 0 ..< rand.int_max(8) {
		p := strings.builder_make(context.temp_allocator)
		if rand.int_max(4) == 0 {strings.write_byte(&p, '^')}
		if rand.int_max(5) == 0 {
			// Raw atom soup: mostly compile errors, which must be errors and
			// never crashes.
			for _ in 0 ..< 1 + rand.int_max(10) {strings.write_string(&p, FUZZ_ATOMS[rand.int_max(len(FUZZ_ATOMS))])}
		} else {
			fuzz_seq(&p, 0)
		}
		ps := strings.to_string(p)
		groups := strings.count(ps, "(") - strings.count(ps, `\(`)
		switch {
		case groups == 0:
			fmt.sbprintf(&b, "[[match]]\npattern = '%s'\nrole = \"Accent\"\n", ps)
		case groups == 1:
			fmt.sbprintf(&b, "[[match]]\npattern = '%s'\nroles = [\"\", \"@level\"]\n", ps)
		case:
			fmt.sbprintf(&b, "[[match]]\npattern = '%s'\nroles = [\"Accent\", \"Danger\", \"@level\"]\n", ps)
		}
		if rand.int_max(5) == 0 {strings.write_string(&b, "to_eol = true\n")}
		if rand.int_max(3) == 0 {strings.write_string(&b, "case = \"insensitive\"\n")}
	}
	strings.write_string(&b, "[levels]\nA = \"Warning\"\n[[keywords]]\nrole = \"Syn_Keyword\"\nwords = [\"ab\", \"x\"]\n")
	return strings.to_string(b)
}

// A well-formed pattern: a sequence of units, each an atom or a group of
// alternatives, each optionally quantified -- the shapes that compile, so the
// engine (not the parser) is what gets exercised.
@(private = "file")
FUZZ_UNITS := []string{"a", "b", "x", `\d`, `\w`, `\s`, `\h`, ".", "[a-c]", "[^x]", `\]`, `\(`, "é", `\b`}
@(private = "file")
FUZZ_QUANTS := []string{"", "", "", "*", "+", "?", "{2,3}", "{1,}", "{0,2}"}

@(private = "file")
fuzz_seq :: proc(b: ^strings.Builder, depth: int) {
	for _ in 0 ..< 1 + rand.int_max(5) {
		if depth < 3 && rand.int_max(4) == 0 {
			strings.write_byte(b, '(')
			fuzz_seq(b, depth + 1)
			for _ in 0 ..< rand.int_max(3) {
				strings.write_byte(b, '|')
				fuzz_seq(b, depth + 1)
			}
			strings.write_byte(b, ')')
		} else {
			u := FUZZ_UNITS[rand.int_max(len(FUZZ_UNITS))]
			strings.write_string(b, u)
			if u == `\b` {continue} // \b cannot be repeated
		}
		strings.write_string(b, FUZZ_QUANTS[rand.int_max(len(FUZZ_QUANTS))])
	}
}

// A definition shaped to make uncharged work expensive: up to 16 regions and 4
// comment markers that all agree for several bytes on one or two bytes, maybe a
// prefix of them, nesting, and a rule that matches or fails long. Returns the
// bytes its lines should be made of.
lang_fuzz_adversarial :: proc() -> (src: string, alphabet: string) {
	ABS := [6]string{"a", "<", "-", "a<", "/*", "\"a"}
	ab := ABS[rand.int_max(6)]
	c := ab[0]
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "format = 1\nid = \"adv\"\nname = \"Adv\"\n[syntax]\noperators = \"<-/*\"\n")
	// Half of them at the extreme: 16 begins agreeing for all but their last byte.
	agree := 7 if rand.int_max(2) == 0 else 1 + rand.int_max(7)
	nreg := LANG_REGIONS_MAX if rand.int_max(2) == 0 else 1 + rand.int_max(LANG_REGIONS_MAX)
	if rand.int_max(2) == 0 {
		strings.write_string(&b, "line_comment = [")
		for k in 0 ..< 1 + rand.int_max(4) {
			if k > 0 {strings.write_string(&b, ", ")}
			fmt.sbprintf(&b, "'%s%c'", strings.repeat(ab[:1], agree, context.temp_allocator), '1' + k)
		}
		strings.write_string(&b, "]\n")
	}
	for k in 0 ..< nreg {
		begin := fmt.tprintf("%s%c", strings.repeat(ab[:1], agree, context.temp_allocator), 'A' + k)
		ml := rand.int_max(2) == 0
		fmt.sbprintf(&b, "[[region]]\nrole = \"Syn_String\"\nbegin = '%s'\nend = '%s%c'\nmultiline = %v\n", begin, strings.repeat(ab[:1], agree, context.temp_allocator), 'a' + k, ml)
		if rand.int_max(2) == 0 {fmt.sbprintf(&b, "prefix = '%c'\n", c)}
		if ml && rand.int_max(2) == 0 {strings.write_string(&b, "nest = true\n")}
	}
	switch rand.int_max(3) {
	// Written without fmt: its verbs read `{` (the pattern came out mangled).
	case 0: strings.write_string(&b, strings.concatenate({"[[match]]\npattern = '", ab[:1], "{1,255}'\nrole = \"Accent\"\n"}, context.temp_allocator))
	case 1: strings.write_string(&b, strings.concatenate({"[[match]]\npattern = '", ab[:1], "{1,255}x'\nrole = \"Accent\"\n"}, context.temp_allocator))
	case:
	}
	strings.write_string(&b, "[[keywords]]\nrole = \"Syn_Keyword\"\nwords = [\"a\"]\n")
	return strings.to_string(b), ab
}

// 8 KB (the longest row a frame lexes) of the adversarial alphabet, sometimes
// with a sprinkle of spaces and closers.
lang_fuzz_adv_line :: proc(alphabet: string) -> []u8 {
	out := make([]u8, 8192, context.temp_allocator)
	noisy := rand.int_max(2) == 0
	noise := " xA1"
	for k in 0 ..< len(out) {
		out[k] = alphabet[rand.int_max(len(alphabet))] if len(alphabet) > 1 else alphabet[0]
		if noisy && rand.int_max(64) == 0 {out[k] = noise[rand.int_max(4)]}
	}
	return out
}

lang_fuzz_line :: proc() -> []u8 {
	n := rand.int_max(80)
	if rand.int_max(20) == 0 {n = 2048}
	out := make([]u8, n, context.temp_allocator)
	for k in 0 ..< n {out[k] = FUZZ_BYTES[rand.int_max(len(FUZZ_BYTES))]}
	return out
}
