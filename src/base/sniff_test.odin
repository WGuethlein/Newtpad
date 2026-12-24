#+build-project-name !product
package base

import "core:fmt"
import "core:strings"
import "core:testing"
import "core:time"

@(private = "file")
Sniff_Case :: struct {
	name:  string,
	text:  string,
	whole: bool,
	kind:  Sniff_Kind,
	delim: u8, // checked when kind == .Delimited
}

@(private = "file")
SNIFF_CASES := []Sniff_Case {
	{"comma csv, quoted commas, multi-line record", "id,name,note\n1,\"Smith, J\",ok\n2,Bob,\"line one\nline two\"\n3,Ann,fine\n4,\"Lee, K\",x\n5,Kim,y\n", true, .Delimited, ','},
	{"semicolon csv with decimal commas", "name;price;qty\napple;1,5;3\npear;2,25;4\nplum;0,75;10\nfig;3,5;1\nkiwi;1,1;2\n", true, .Delimited, ';'},
	{"semicolon csv, every row a decimal comma", "a;1,5;x\nb;2,5;y\nc;3,5;z\nd;4,5;w\ne;5,5;v\n", true, .Delimited, ';'},
	// Two decimal columns and no header: the comma split has MORE fields (3) than
	// the semicolon one (2) and is just as consistent, so only the decimal-comma
	// rule picks ';' here.
	{"decimal commas, two numeric columns", "1,5;2,25\n3,5;4,75\n0,5;9,0\n7,25;1,5\n2,0;3,0\n", true, .Delimited, ';'},
	{"tsv", "id\tname\tvalue\n1\talpha\t10\n2\tbeta\t20\n3\tgamma\t30\n4\tdelta\t40\n", true, .Delimited, '\t'},
	{"psv", "id|name|value\n1|alpha|10\n2|beta|20\n3|gamma|30\n4|delta|40\n", true, .Delimited, '|'},
	{"markdown pipe table", "| a | b | c |\n|---|---|---|\n| 1 | 2 | 3 |\n| 4 | 5 | 6 |\n| 7 | 8 | 9 |\n", true, .Unknown, 0},
	{"prose with commas", "It was late, and the rain, which had not stopped all day, kept on.\n\nShe said yes, then no, then yes again, and nobody knew why.\n\nIn the end, of course, they went home, tired, wet and happy.\n", true, .Unknown, 0},
	{"prose with regular commas", "First, we go.\nThen, we stop.\nAfter, we rest.\nLater, we eat.\nFinally, we sleep.\n", true, .Unknown, 0},
	{"iso log", "2026-12-09 10:00:01 INFO started\n2026-12-09 10:00:02 INFO listening on 8080\n2026-12-09 10:00:05 WARN slow request\n2026-12-09 10:00:09 ERROR failed\n", true, .Log, 0},
	{"bracketed log", "[2026-12-09 10:00:01] started\n[2026-12-09 10:00:02] ready\n[2026-12-09 10:00:03] request /a\n[2026-12-09 10:00:04] request /b\n", true, .Log, 0},
	{"syslog", "Dec  9 10:00:01 host sshd[1]: Accepted\nDec  9 10:00:02 host sshd[1]: session opened\nDec 10 10:00:03 host cron[2]: job ran\n", true, .Log, 0},
	{"level-only log", "INFO starting worker\nDEBUG config loaded\nINFO worker ready\nWARN queue is deep\nERROR job 7 failed\n", true, .Log, 0},
	{"log with stack traces", "2026-12-09 10:00:01 ERROR boom\njava.lang.NullPointerException: x\n    at a.b.C.d(C.java:10)\n    at a.b.C.e(C.java:20)\n2026-12-09 10:00:02 INFO recovered\n2026-12-09 10:00:03 INFO ok\n", true, .Log, 0},
	{"log with commas in messages", "2026-12-09 10:00:01 INFO user=bob, action=login, ok\n2026-12-09 10:00:02 INFO user=amy, action=view, ok\n2026-12-09 10:00:03 WARN user=bob, action=edit, slow\n2026-12-09 10:00:04 INFO user=amy, action=quit, ok\n", true, .Log, 0},
	{"sensor csv, timestamp first field", "2026-12-09 10:00,temp,42\n2026-12-09 10:01,temp,43\n2026-12-09 10:02,temp,41\n2026-12-09 10:03,temp,44\n2026-12-09 10:04,temp,45\n", true, .Delimited, ','},
	{"ts | INFO | msg", "2026-12-09 10:00:01 | INFO | started\n2026-12-09 10:00:02 | INFO | ready\n2026-12-09 10:00:03 | WARN | slow\n2026-12-09 10:00:04 | INFO | done\n", true, .Log, 0},
	{"json object", "{\n  \"a\": 1,\n  \"b\": [true, false, null],\n  \"c\": {\"d\": \"e\\\"f\"}\n}\n", true, .Json, 0},
	{"json array", "[1, 2.5, -3e4, \"x\", {\"k\": []}]\n", true, .Json, 0},
	{"ndjson", "{\"a\":1}\n{\"a\":2}\n{\"a\":3}\n", true, .Json, 0},
	{"[INFO] started", "[INFO] started\n[INFO] ready\n[WARN] slow\n", true, .Log, 0},
	{"[date] log is not json", "[2026-01-01 10:00:00] a\n[2026-01-01 10:00:01] b\n[2026-01-01 10:00:02] c\n", true, .Log, 0},
	{"xml declaration", "<?xml version=\"1.0\"?>\n<root><a/></root>\n", true, .Xml, 0},
	{"svg without declaration", "<!-- logo -->\n<svg xmlns=\"http://www.w3.org/2000/svg\"><rect/></svg>\n", true, .Xml, 0},
	{"html doctype", "<!DOCTYPE html>\n<html><body><p>x</p></body></html>\n", true, .Html, 0},
	{"yaml with ---", "---\nname: app\nversion: 1\nitems:\n  - a\n  - b\n", true, .Yaml, 0},
	{"k8s yaml", "apiVersion: v1\nkind: Pod\nmetadata:\n  name: web\nspec:\n  containers:\n    - name: web\n", true, .Yaml, 0},
	{"markdown front matter is not yaml", "---\ntitle: Notes\ndate: 2026-12-09\n---\n\n# Notes\n\nSome text here about the day.\nAnother line of prose.\nAnd a third one.\n", true, .Unknown, 0},
	{"Note: x prose", "Note: this is a reminder.\nTodo: buy milk\nAlso: call Bob\n", true, .Unknown, 0},
	{"ini", "; settings\n[general]\nname = app\ncolor = blue\n\n[window]\nwidth = 800\nheight = 600\n", true, .Ini, 0},
	{"toml", "# config\n[package]\nname = \"newtpad\"\nversion = \"0.1.0\"\n\n[[bin]]\nname = \"np\"\n", true, .Ini, 0},
	{"env -S bash", "#!/usr/bin/env -S bash -e\necho hi\n", true, .Shell, 0},
	{"pwsh", "#!/usr/bin/pwsh\nWrite-Host hi\n", true, .PowerShell, 0},
	{"python", "#!/usr/bin/env python3\nprint('hi')\n", true, .Python, 0},
	{"node", "#!/usr/bin/env node\nconsole.log(1)\n", true, .JavaScript, 0},
	{"@echo off", "@ECHO OFF\r\nset X=1\r\n", true, .Batch, 0},
	{"empty", "", true, .Unknown, 0},
	{"one line, whole", "a,b,c\n", true, .Unknown, 0},
	{"blank lines only", "\n\n   \n\t\n\n", true, .Unknown, 0},
	{"one-column list", "apples\npears\nplums\nfigs\nkiwis\nlimes\n", true, .Unknown, 0},
	{"readme", "# Project\n\nA small tool, written in Odin, for editing text.\n\n## Install\n\n- download it\n- run it, then enjoy\n\nSee LICENSE for details.\n", true, .Unknown, 0},
	{"c source as txt", "#include <stdio.h>\n\nint main(void) {\n    int a = 1, b = 2;\n    printf(\"%d\\n\", a + b);\n    return 0;\n}\n", true, .Unknown, 0},
	{"js statements", "let a = 1;\nlet b = 2;\nconst c = a + b;\nconsole.log(c);\nfoo(a, b);\n", true, .Unknown, 0},
	{"csv preamble of 20 lines", "", true, .Unknown, 0}, // built below
	{"binary-ish", "abc\x00def\x01\x02\x03\n", true, .Unknown, 0},
	// Ordinary notes the first version mis-called.
	// Each costs only coloring and an offered Ctrl+T, but a notepad must not look
	// confused by a shopping list.
	{"thousands-separated amounts", "1,234\n5,678\n12,345\n987,654\n1,000\n2,500\n", true, .Unknown, 0},
	{"millions with thousands separators", "1,234,567\n2,345,678\n12,345,678\n987,654,321\n1,000,000\n", true, .Unknown, 0},
	{"decimal-comma amounts", "1,5\n2,25\n0,75\n3,5\n1,1\n", true, .Unknown, 0},
	{"bare markdown table", "a | b\n---|---\n1 | 2\n3 | 4\n5 | 6\n", true, .Unknown, 0},
	{"aligned bare markdown table", "Name | Qty\n:--- | ---:\napple | 3\npear | 4\nplum | 5\n", true, .Unknown, 0},
	{"prose opening with an inline tag", "<b>Note</b>: the office is closed on Friday.\nPlease send the reports by Thursday.\nThanks, and see you <i>Monday</i>.\n", true, .Unknown, 0},
	{"html fragment with text after the first tag", "<p>Hello there</p>\n<p>Second paragraph</p>\n", true, .Unknown, 0},
	{"notes with times of day", "Monday\n09:15:00 standup ran long\n10:30:00 dentist\n12:00:00 lunch with Sam\n15:45:00 pick up parcel\n", true, .Unknown, 0},
	{"to-do list with level words", "Todo\n- check the ERROR in the tax form\n- WARNING: rent due Friday\n- INFO desk closes at 5\n- ask Sam about the DEBUG build\n- DEBUG the printer again\n", true, .Unknown, 0},
	{"numbered list in brackets", "[1-2] pick up keys\n[2-3] post office\n[3-4] call Ann\n[4-5] gym\n", true, .Unknown, 0},
	// ...and the true positives those rules sit next to, which must stay.
	{"time-of-day log with levels", "10:00:01 INFO started\n10:00:02 WARN slow\n10:00:03 ERROR boom\n10:00:04 INFO ok\n", true, .Log, 0},
	{"python logging", "INFO:root:started\nWARNING:root:slow disk\nERROR:app:boom\nINFO:root:done\n", true, .Log, 0},
	{"irc-style bracketed times", "[10:00:01] <amy> hi\n[10:00:05] <bob> hello\n[10:01:00] <amy> lunch?\n[10:01:30] <bob> sure\n", true, .Log, 0},
	{"csv with a quoted thousands amount", "id,item,amount\n1,rent,\"1,200\"\n2,food,300\n3,fuel,\"1,050\"\n4,gym,40\n", true, .Delimited, ','},
	{"xml root with children", "<config>\n  <item key=\"a\">1</item>\n  <item key=\"b\">2</item>\n</config>\n<!-- end -->\n", true, .Xml, 0},
	{"html root without doctype", "<html lang=\"en\">\n<head><title>x</title></head>\n<body><p>y</p></body>\n</html>\n", true, .Html, 0},
}

@(private = "file")
sniff_case_text :: proc(c: Sniff_Case) -> string {
	if c.name != "csv preamble of 20 lines" {return c.text}
	b := strings.builder_make(context.temp_allocator)
	for i in 0 ..< 20 {fmt.sbprintf(&b, "Report line %d of the preamble that describes the export\n", i)}
	strings.write_string(&b, "id,name,value\n")
	for i in 0 ..< 30 {fmt.sbprintf(&b, "%d,name%d,%d\n", i, i, i * 7)}
	return strings.to_string(b)
}

@(private = "file")
sniff_check :: proc(t: ^testing.T, c: Sniff_Case, text: string, label: string) -> Sniff_Result {
	r := sniff_type(transmute([]u8)text, c.whole)
	testing.expectf(t, r.kind == c.kind, "%s [%s]: kind %v, want %v (%v)", c.name, label, r.kind, c.kind, r)
	if c.kind == .Delimited {
		testing.expectf(t, r.delim == c.delim, "%s [%s]: delim %q, want %q", c.name, label, rune(r.delim), rune(c.delim))
	}
	return r
}

@(test)
test_sniff_corpus :: proc(t: ^testing.T) {
	for c in SNIFF_CASES {
		text := sniff_case_text(c)
		r := sniff_check(t, c, text, "LF")
		// The CRLF twin of every fixture gives the same verdict, field for field.
		crlf, _ := strings.replace_all(text, "\n", "\r\n", context.temp_allocator)
		if c.name == "@echo off" {crlf = text} // already CRLF
		r2 := sniff_check(t, c, crlf, "CRLF")
		testing.expectf(t, r == r2, "%s: CRLF twin diverges: %v vs %v", c.name, r, r2)
	}
}

@(test)
test_sniff_undecided :: proc(t: ^testing.T) {
	// Empty and one line, whole: Unknown and decided -- there is nothing more to see.
	r := sniff_type(nil, true)
	testing.expect(t, r.kind == .Unknown && !r.undecided, "empty whole is decided Unknown")
	r = sniff_type(transmute([]u8)string("hello\n"), true)
	testing.expect(t, r.kind == .Unknown && !r.undecided, "one line whole is decided Unknown")
	// Three log lines in a sample that is not the whole file: too little to judge.
	three := "2026-12-09 10:00:01 INFO a\n2026-12-09 10:00:02 INFO b\n2026-12-09 10:00:03 INFO c\n"
	r = sniff_type(transmute([]u8)three, false)
	testing.expectf(t, r.kind == .Unknown && r.undecided, "3 log lines, not whole: undecided (%v)", r)
	// ...and the same three, whole, are a log.
	r = sniff_type(transmute([]u8)three, true)
	testing.expectf(t, r.kind == .Log, "3 log lines, whole: Log (%v)", r)
	// A truncated sample drops its partial last line: a cut half-record must not
	// count against a CSV.
	csv := "a,b,c\n1,2,3\n4,5,6\n7,8,9\n10,11,12\n13,14,15\n16,1"
	r = sniff_type(transmute([]u8)csv, false)
	testing.expectf(t, r.kind == .Delimited && r.cols == 3 && r.lines == 6 && r.hits == 6, "partial last line dropped (%v)", r)
	// A JSON document cut mid-structure, not whole, is still JSON; whole, it is not.
	cut := "{\"a\": [1, 2, {\"b\": \"x"
	testing.expect(t, sniff_type(transmute([]u8)cut, false).kind == .Json, "truncated JSON, not whole: Json")
	testing.expect(t, sniff_type(transmute([]u8)cut, true).kind == .Unknown, "truncated JSON, whole: Unknown")
}

@(test)
test_sniff_evidence :: proc(t: ^testing.T) {
	// The picker shows "cols in hits of lines": the numbers must be the verdict's own.
	text := "a;b;c;d;e;f\n1;2;3;4;5;6\n1;2;3;4;5;6\n1;2;3;4;5;6\n1;2;3;4;5;6\n1;2;3;4;5;6\n"
	r := sniff_type(transmute([]u8)text, true)
	testing.expectf(t, r.kind == .Delimited && r.delim == ';' && r.cols == 6 && r.lines == 6 && r.hits == 6, "evidence %v", r)
	// The record count is bounded by SNIFF_TYPE_LINES.
	b := strings.builder_make(context.temp_allocator)
	for i in 0 ..< 400 {fmt.sbprintf(&b, "%d,%d,%d\n", i, i, i)}
	r = sniff_type(transmute([]u8)strings.to_string(b), true)
	testing.expectf(t, r.kind == .Delimited && r.lines == SNIFF_TYPE_LINES, "bounded at %d records (%v)", SNIFF_TYPE_LINES, r)
}

@(test)
test_sniff_cost :: proc(t: ^testing.T) {
	// 64 KiB of one byte: Unknown, and timed. The time is a WARN, not a failure
	// (the project notes section 6: a bare ms threshold reddens on load).
	big := make([]u8, SNIFF_TYPE_BYTES, context.temp_allocator)
	for i in 0 ..< len(big) {big[i] = 'a'}
	t0 := time.tick_now()
	r := sniff_type(big, true)
	ms := time.duration_milliseconds(time.tick_since(t0))
	testing.expectf(t, r.kind == .Unknown, "64 KiB of 'a': %v", r)
	// And 64 KiB of short CSV-ish lines, the most work any verdict does.
	b := strings.builder_make(context.temp_allocator)
	for strings.builder_len(b) < SNIFF_TYPE_BYTES {strings.write_string(&b, "a,b;c|d\te,f\n")}
	t1 := time.tick_now()
	_ = sniff_type(transmute([]u8)strings.to_string(b)[:SNIFF_TYPE_BYTES], false)
	ms2 := time.duration_milliseconds(time.tick_since(t1))
	fmt.printfln("sniff cost: 64 KiB one line %.3f ms; 64 KiB short lines %.3f ms", ms, ms2)
	if ms > 5 || ms2 > 5 {fmt.printfln("WARN sniff cost over 5 ms (%.3f, %.3f)", ms, ms2)}
}

// --- Markdown on paste (sniff_markdown, the project notes) ---
//
// Each case names the marks it must find, so a case that passes for the wrong
// reason (one mark counted twice, a mark from inside a fence) fails here.
@(private = "file")
Md_Case :: struct {
	name:  string,
	text:  string,
	marks: Md_Marks,
}

@(private = "file")
MD_CASES := []Md_Case {
	// Positive: a README excerpt, and each pair of kinds.
	{"README excerpt", "# Newtpad\n\nA fast notepad.\n\n## Install\n\n- Download the exe\n- Run it\n\nSee [the docs](https://example.com/docs).\n\n```sh\n# not a heading\nnewtpad file.txt\n```\n", {.Heading, .List, .Link, .Fence}},
	{"heading and table", "## Prices\n\n| item | cost |\n|------|-----:|\n| tea  | 3    |\n", {.Heading, .Table}},
	{"front matter and heading", "---\ntitle: Notes\ndate: 2026-12-11\n---\n\n# Notes\n\nSome prose.\n", {.Front_Matter, .Heading}},
	{"numbered list and link", "Steps:\n1. open [the page](http://x.test/a)\n2. click save\n", {.List, .Link}},
	{"fence and list", "Do this:\n\n~~~\nmake all\n~~~\n\n* one\n* two\n", {.Fence, .List}},
	// Negative: one mark, or none, or marks that are not Markdown's.
	{"plain notes with one heading-like line", "# shopping\neggs\nmilk\nbread\n", {.Heading}},
	{"plain notes with one dash line", "call Sam back\n- maybe tomorrow\nthen the bank\n", {}},
	{"plain notes, two dash lines apart", "todo\n- eggs\nand also\n- milk\n", {}},
	{"shell script with comments", "# build everything\nset -e\n# clean first\nrm -rf out\n# then build\nmake -j8 # see [x](y) later\n", {.Heading}},
	{"python with comments and a link in one", "# see [docs](http://x.test)\nimport os\n# main\nprint(os.getcwd())\n", {.Heading}},
	{"yaml with comments and a list", "# services\nimage: nginx\nports:\n  - 80\n  - 443\nrestart: always\nname: web\n", {}},
	{"ansible-style tasks", "# tasks\n- name: install\n  apt: pkg=nginx\n- name: start\n  service: name=nginx\n", {.Heading}},
	{"unclosed fence gives nothing after it", "```\n# a\n- b\n- c\n", {}},
	{"a heading inside a fence is no heading", "```\n# comment\n```\n", {.Fence}},
	{"regex with brackets and parens", "match [a-z](foo|bar) here\n", {}},
	{"hashtag is no heading", "#todo call mom\n#work\n", {}},
}

@(test)
test_sniff_markdown_corpus :: proc(t: ^testing.T) {
	for c in MD_CASES {
		m := sniff_markdown(transmute([]u8)c.text, true)
		// The YAML veto clears everything, so a vetoed case states {}.
		testing.expectf(t, m == c.marks, "%s: marks %v, want %v", c.name, m, c.marks)
		md := card(m) >= SNIFF_MD_MIN_MARKS
		want := card(c.marks) >= SNIFF_MD_MIN_MARKS
		testing.expectf(t, md == want, "%s: Markdown %v, want %v", c.name, md, want)
	}
}

@(test)
test_sniff_markdown_not_in_sniff_type :: proc(t: ^testing.T) {
	// sniff_type never says Markdown, README or not: the paste event asks
	// sniff_markdown separately, and only when this said Unknown.
	r := sniff_type(transmute([]u8)MD_CASES[0].text, true)
	testing.expectf(t, r.kind == .Unknown, "a README is Unknown to sniff_type (%v)", r)
}