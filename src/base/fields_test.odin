#+build-project-name !product
package base

import "core:fmt"
import "core:strings"
import "core:testing"

// Field wrap's grammar and split (fields.odin, the project notes).

@(private = "file")
F_FG := []string{"Text_Primary", "Text_Muted", "Accent", "Warning", "Danger", "Syn_Keyword", "Syn_String", "Syn_Number", "Syn_Type"}
@(private = "file")
F_ROLES := Lang_Roles{F_FG, {"Bg_Base"}}

@(private = "file")
F_HEAD :: "format = 1\nid = \"t\"\nname = \"T\"\n"

@(private = "file")
F_VENDOR :: F_HEAD + `[levels]
debug = "Text_Muted"
error = "Danger"

[fields]
pattern = '^(<\d{4}-\d\d-\d\d[^>]*>),(<[^>]*>),(<[^>]*>),(<[^>]*>),(<[^>]*>),(<[^>]*>),(<[^>]*>),\s*'
names = ["time", "ids", "exe", "source", "function", "module", "level"]
roles = ["Text_Muted", "Syn_Number", "Syn_Type", "Syn_String", "Syn_Type", "Syn_Keyword", "@level"]
header = "exe"
indent = 4
`

@(private = "file")
F_LINE :: "<2026-12-02 10:20:02.574-05:00>,<0:51200:7312>,<LumenAgent.exe>,<TaskBroker.cpp(412)>,<acme::lumen::core::TaskBroker::OnTaskFinished>,<TASK_BROKER>,<error>, Evaluating task completion: pid=2210 state=done"

@(private = "file")
f_parse :: proc(t: ^testing.T, src: string) -> (Lang_Def, bool) {
	d, errs, _, ok := lang_parse(src, F_ROLES)
	for e in errs {testing.expectf(t, false, "unexpected error line %d: %s", e.line, e.msg)}
	return d, ok
}

@(private = "file")
f_err :: proc(t: ^testing.T, src: string, line: int, frag: string) {
	d, errs, _, ok := lang_parse(src, F_ROLES)
	if ok {
		testing.expectf(t, false, "want an error containing %q on line %d, the definition loaded", frag, line)
		lang_destroy(&d)
		return
	}
	testing.expectf(t, len(errs) > 0 && errs[0].line == line && strings.contains(errs[0].msg, frag), "want line %d %q, got %v", line, frag, errs[:])
}

@(test)
fields_vendor_split_test :: proc(t: ^testing.T) {
	d, ok := f_parse(t, F_VENDOR)
	defer lang_destroy(&d)
	testing.expect(t, ok && d.has_fields, "the vendor [fields] compiles")
	steps := 0
	s, sok := lang_fields_split(&d, transmute([]u8)string(F_LINE), &steps)
	testing.expect(t, sok, "the vendor line splits")
	want := []string{"<2026-12-02 10:20:02.574-05:00>", "<0:51200:7312>", "<LumenAgent.exe>", "<TaskBroker.cpp(412)>", "<acme::lumen::core::TaskBroker::OnTaskFinished>", "<TASK_BROKER>", "<error>"}
	testing.expectf(t, int(s.n) == len(want), "7 fields (%d)", s.n)
	line := F_LINE
	for w, k in want {
		testing.expectf(t, line[s.lo[k]:s.hi[k]] == w, "field %d is %q (%q)", k, w, line[s.lo[k]:s.hi[k]])
	}
	// The header is stamp, ids, exe; every later field and the message break.
	testing.expect(t, s.header == 3, "the header ends at exe")
	msg := strings.index(F_LINE, "Evaluating")
	testing.expectf(t, int(s.msg) == msg, "the message begins after ', ' (%d, want %d)", s.msg, msg)
	wb := []int{strings.index(F_LINE, "<TaskBroker"), strings.index(F_LINE, "<acme"), strings.index(F_LINE, "<TASK"), strings.index(F_LINE, "<error"), msg}
	testing.expectf(t, int(s.nb) == len(wb), "5 breaks (%d)", s.nb)
	for b, k in wb {testing.expectf(t, int(s.breaks[k]) == b, "break %d at %d (%d)", k, b, s.breaks[k])}
	// @level, trimmed of its <>, found in [levels].
	danger, _ := lang_role_index(F_ROLES, "Danger")
	testing.expectf(t, s.role[6] == danger, "<error> takes [levels]' error role (%d)", s.role[6])
	testing.expect(t, s.indent == 4, "indent carried")
	// A CRLF twin splits identically.
	s2, ok2 := lang_fields_split(&d, transmute([]u8)strings.concatenate({F_LINE, "\r"}, context.temp_allocator), &steps)
	testing.expect(t, ok2 && s2.nb == s.nb && s2.msg == s.msg, "a trailing CR changes nothing")
}

@(test)
fields_no_partial_test :: proc(t: ^testing.T) {
	d, _ := f_parse(t, F_VENDOR)
	defer lang_destroy(&d)
	// `Foo<int>` ends the [^>]* early: the pattern misses, so NO split.
	tmpl := "<2026-12-02 11:00:00.000-05:00>,<0:51200:1>,<LumenAgent.exe>,<Pool.h(12)>,<acme::Pool<int>::Take>,<POOL>,<warn>, pool exhausted"
	steps := 0
	_, ok := lang_fields_split(&d, transmute([]u8)tmpl, &steps)
	testing.expect(t, !ok, "a Foo<int> function field gives no split")

	// Out of steps: no split, n = 0, counted on the definition.
	slow, sok := f_parse(t, F_HEAD + "[fields]\npattern = '^(<[^>]*>)'\nnames = [\"a\"]\n")
	defer lang_destroy(&slow)
	testing.expect(t, sok, "the slow definition loads")
	line := strings.concatenate({"<", strings.repeat("a", 4000, context.temp_allocator)}, context.temp_allocator)
	steps = 0
	before := slow.budget_hits
	s, ok2 := lang_fields_split(&slow, transmute([]u8)line, &steps)
	testing.expectf(t, !ok2 && s.n == 0, "out of steps is no split at all (ok %v, n %d)", ok2, s.n)
	testing.expect(t, slow.budget_hits == before + 1 && slow.hot_rule == LANG_HOT_FIELDS, "...and the hit is counted on the definition, naming [fields]")
	testing.expectf(t, steps <= FIELD_SPLIT_STEPS + 1, "...within the row budget (%d steps)", steps)

	// An absent optional group is no break.
	sys, yok := f_parse(t, F_HEAD + "[fields]\npattern = '^(<\\d+>)?(\\a+) ([\\w.]+):\\s*'\nnames = [\"pri\", \"prog\", \"host\"]\nheader = \"pri\"\n")
	defer lang_destroy(&sys)
	testing.expect(t, yok, "the optional-group definition loads")
	ln := "sshd web01: Failed password"
	steps = 0
	ss, ssok := lang_fields_split(&sys, transmute([]u8)ln, &steps)
	testing.expectf(t, ssok && ss.lo[0] == -1 && ss.nb == 2 && int(ss.breaks[0]) == 0 + strings.index(ln, "web01") && int(ss.breaks[1]) == strings.index(ln, "Failed"), "the absent <pri> breaks nothing (%v)", ss.breaks[:ss.nb])
}

@(private = "file")
f_lines :: proc(n: int, f: proc(i: int) -> string) -> []u8 {
	sb := strings.builder_make(context.temp_allocator)
	for i in 0 ..< n {strings.write_string(&sb, f(i));strings.write_byte(&sb, '\n')}
	return transmute([]u8)strings.to_string(sb)
}

@(private = "file")
F_LV := [5]string{"debug", "info", "warn", "error", "trace"}

@(test)
fields_auto_corpus_test :: proc(t: ^testing.T) {
	angle := f_lines(40, proc(i: int) -> string {
		return fmt.tprintf("<2026-12-02 10:20:%02d.574-05:00>,<0:51200:%d>,<LumenAgent.exe>,<TaskBroker.cpp(412)>,<acme::Broker::Run>,<TASK_BROKER>,<%s>, Evaluating task %d, state=done", i % 60, i, F_LV[i % 5], i)
	})
	a, und := fields_auto_detect(angle, true)
	testing.expectf(t, !und && a.kind == .Bracketed && a.count == 7 && a.open == '<' && a.sep == ',', "angle-comma log: Bracketed, 7 (%v, undecided %v)", a, und)
	testing.expectf(t, a.header == 1, "...its first two fields are a stamp and ids, so header 1 (%d)", a.header)
	{
		ln := transmute([]u8)string("<2026-12-02 10:20:02.574-05:00>,<0:1:2>,<A.exe>,<a.cpp(1)>,<f>,<M>,<info>, message, with, commas")
		s, ok := fields_auto_split(a, ln)
		msg := strings.index(string(ln), "message")
		testing.expectf(t, ok && s.n == 7 && int(s.msg) == msg && int(s.breaks[s.nb - 1]) == msg, "...and a line splits with its message after the seventh ', ' (msg %d want %d)", s.msg, msg)
		tm := transmute([]u8)string("<2026-12-02 11:00:00.000-05:00>,<0:1:2>,<A.exe>,<a.cpp(1)>,<acme::Pool<int>::Take>,<M>,<warn>, x")
		_, tok := fields_auto_split(a, tm)
		testing.expect(t, !tok, "...a Foo<int> line reproduces only 4 fields: no split, never a partial one")
	}
	brk := f_lines(30, proc(i: int) -> string {return fmt.tprintf("[2026-12-02 10:20:%02d] [%s] [net] connection %d reset by peer, retrying", i % 60, F_LV[i % 5], i)})
	a, und = fields_auto_detect(brk, true)
	testing.expectf(t, a.kind == .Log, "[ts] [lvl] [mod] msg: a log, each line for itself (%v)", a)
	tab := f_lines(30, proc(i: int) -> string {return fmt.tprintf("2026-12-02T10:20:%02d\t%s\tworker-%d\tjob finished in %d ms", i % 60, F_LV[i % 5], i % 4, i * 3)})
	a, und = fields_auto_detect(tab, true)
	testing.expectf(t, a.kind == .Tab && a.count == 3 && a.header == 2, "tab log: Tab 3 (%v)", a)
	pipe := f_lines(30, proc(i: int) -> string {return fmt.tprintf("2026-12-02 10:20:%02d | %s | auth | user %d signed in", i % 60, F_LV[i % 5], i)})
	a, und = fields_auto_detect(pipe, true)
	testing.expectf(t, a.kind == .Log && a.count == 3, "pipe log: Log, 3 parts before the text (%v)", a)
	{
		ln := transmute([]u8)string("2026-12-02 10:20:02 | info | auth | a | b")
		s, ok := fields_auto_split(a, ln)
		testing.expectf(t, ok && int(s.msg) == strings.index(string(ln), "a | b"), "...extra separators belong to the message (%v)", s.msg)
	}
	prose := f_lines(30, proc(i: int) -> string {return fmt.tprintf("We met on day %d, talked about the plan, and agreed, mostly, to ship.", i)})
	a, und = fields_auto_detect(prose, true)
	testing.expectf(t, a.kind == .None && !und, "prose with commas: None (%v)", a)
	csv := f_lines(30, proc(i: int) -> string {return fmt.tprintf("%d,alpha,beta,%d,gamma", i, i * 2)})
	a, _ = fields_auto_detect(csv, true)
	testing.expectf(t, a.kind == .None, "CSV: None (%v)", a)
	mixed := f_lines(30, proc(i: int) -> string {
		if i % 5 < 2 {return fmt.tprintf("[2026-12-02 10:20:%02d] [info] [net] reset %d", i % 60, i)}
		return fmt.tprintf("free text line %d without fields", i)
	})
	a, _ = fields_auto_detect(mixed, true)
	testing.expectf(t, a.kind == .None, "40%% log lines: None (%v)", a)
	// Bracketed and Tab both qualify, with different counts: what a log line looks like decides.
	amb := f_lines(30, proc(i: int) -> string {return fmt.tprintf("[2026-12-02 10:20:%02d] [info] [net]\tx\ty z %d", i % 60, i)})
	a, _ = fields_auto_detect(amb, true)
	testing.expectf(t, a.kind == .Log, "two qualifying candidates with different counts: the log line (%v)", a)
	three := f_lines(3, proc(i: int) -> string {return fmt.tprintf("[2026-12-02 10:20:%02d] [info] [net] reset %d", i % 60, i)})
	a, und = fields_auto_detect(three, true)
	testing.expectf(t, und && a.kind == .Log, "3-line whole sample: undecided, provisionally Log (%v, %v)", a, und)
	a, und = fields_auto_detect(three[:len(three) - 1], false)
	testing.expectf(t, !und && a.kind == .None, "...a CUT head of 3 lines is not undecided, just None (%v, %v)", a, und)
	// A log line with fewer parts hangs its text under what it has.
	b, _ := fields_auto_detect(brk, true)
	s, ok := fields_auto_split(b, transmute([]u8)string("[2026-12-02 10:20:02] only one field here"))
	testing.expectf(t, ok && s.n == 1 && s.msg == 22, "a log line with fewer parts: the ones it has (%v)", s.n)
}

@(test)
fields_grammar_errors_test :: proc(t: ^testing.T) {
	f_err(t, F_HEAD + "[fields]\npattern = '(<[^>]*>)'\nnames = [\"a\"]\n", 5, "must start with ^")
	f_err(t, F_HEAD + "[fields]\npattern = '^(<[^>]*>),(<[^>]*>)'\nnames = [\"a\"]\n", 6, "names lists 1")
	f_err(t, F_HEAD + "[fields]\npattern = '^(<([^>]*)>)'\nnames = [\"a\", \"b\"]\n", 5, "fields are flat")
	f_err(t, F_HEAD + "[fields]\npattern = '^(<[^>]*>),(<[^>]*>)'\nnames = [\"a\", \"a\"]\n", 6, "appears twice")
	f_err(t, F_HEAD + "[fields]\npattern = '^(<[^>]*>)'\nnames = [\"a\"]\nheader = \"b\"\n", 7, "not in names")
	f_err(t, F_HEAD + "[fields]\npattern = '^(<[^>]*>)'\nnames = [\"a\"]\nindent = 9\n", 7, "indent must be")
	f_err(t, F_HEAD + "[fields]\npattern = '^(<[^>]*>)'\nnames = [\"A\"]\n", 6, "may only hold")
	f_err(t, F_HEAD + "[fields]\npattern = '^(<[^>]*>)'\nnames = [\"a\"]\n[fields]\n", 7, "appears twice")
	// A [[sample]] whose fields do not split as written is a WARNING.
	src := F_VENDOR + "[[sample]]\nline = \"" + F_LINE + "\"\nfields = [\"<2026-12-02 10:20:02.574-05:00>\", \"<0:51200:9999>\"]\n"
	d, errs, warns, ok := lang_parse(src, F_ROLES)
	defer lang_destroy(&d)
	testing.expectf(t, ok && len(errs) == 0, "a sample mismatch still loads (%v)", errs[:])
	found := false
	for w in warns {if strings.contains(w.msg, "field 2") {found = true}}
	testing.expectf(t, found, "...and warns which field differs (%v)", warns[:])
}
