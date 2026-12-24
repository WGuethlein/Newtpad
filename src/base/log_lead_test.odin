#+build-project-name !product
package base

import "core:fmt"
import "core:strings"
import "core:testing"

@(private = "file")
Lead_Case :: struct {
	line:  string,
	parts: string, // the parts, joined by ` / `; "" = no lead
	text:  string, // the last part
	level: string,
}

// THE RULE of field wrap and of the level colors: which part of a line is what.
@(test)
log_lead_test :: proc(t: ^testing.T) {
	cases := []Lead_Case {
		// the shapes that people have
		{"[2026-12-24 10:00:01] [error] [client 1.2.3.4] text here", "[2026-12-24 10:00:01] / [error] / [client 1.2.3.4]", "text here", "error"},
		{"[2026-12-24 10:00:01] [error] text here", "[2026-12-24 10:00:01] / [error]", "text here", "error"},
		{"[2026-12-24 10:00:01][warn][db] text", "[2026-12-24 10:00:01] / [warn] / [db]", "text", "warn"},
		{"[Wed Dec 24 10:00:01.123 2026] [core:error] [pid 1:tid 2] [client [::1]:80] AH00124: text", "[Wed Dec 24 10:00:01.123 2026] / [core:error] / [pid 1:tid 2] / [client [::1]:80]", "AH00124: text", "error"},
		{"time=2026-12-24T10:00:01Z level=error msg=\"disk is slow\" path=/x", "time=2026-12-24T10:00:01Z / level=error", "msg=\"disk is slow\" path=/x", "error"},
		{"level=info ts=2026-12-24T10:00:01Z caller=main.go:12 msg=\"x\"", "level=info / ts=2026-12-24T10:00:01Z / caller=main.go:12", "msg=\"x\"", "info"},
		{"time=\"2026-12-24T10:00:01Z\" level=\"warning\" method=GET path=/x", "time=\"2026-12-24T10:00:01Z\" / level=\"warning\"", "method=GET path=/x", "warning"},
		{"2026-12-24 10:00:01 | ERROR | worker 3 | text", "2026-12-24 10:00:01 / ERROR / worker 3", "text", "ERROR"},
		{"2026-12-24 10:00:01.123 | info     | app:run:12 | text", "2026-12-24 10:00:01.123 / info / app:run:12", "text", "info"},
		{"2026-12-21T02:00:00.166Z WARN  [gateway] pool at 91% conn=6428 trace=a", "2026-12-21T02:00:00.166Z / WARN / [gateway]", "pool at 91% conn=6428 trace=a", "WARN"},
		{"2026-12-24 10:00:01,123 [main] INFO  com.acme.Orders - text", "2026-12-24 10:00:01,123 / [main] / INFO", "com.acme.Orders - text", "INFO"},
		{"2026-12-24 10:00:01,123 - orders - ERROR - text - more", "2026-12-24 10:00:01,123 / orders / ERROR", "text - more", "ERROR"},
		{"2026/12/24 10:00:01 [error] 1234#0: *5 open() failed", "2026/12/24 10:00:01 / [error]", "1234#0: *5 open() failed", "error"},
		{"[10:00:01 ERR] text", "[10:00:01 ERR]", "text", "ERR"},
		{"[error] text", "[error]", "text", "error"},
		{"ERROR: text", "ERROR", "text", "ERROR"},
		{"2026-12-24 10:00:01 level=warn msg=x", "2026-12-24 10:00:01 / level=warn", "msg=x", "warn"},
		{"2026-12-24 10:00:01 text", "2026-12-24 10:00:01", "text", ""},
		{"[2026-12-24 10:00:01] [info]", "[2026-12-24 10:00:01] / [info]", "", "info"},
		// the last part is first: there is nothing to hang it under, but its level counts
		{"msg=\"x y\" level=error time=2026-12-24T10:00:01Z", "", "msg=\"x y\" level=error time=2026-12-24T10:00:01Z", "error"},
		// no log line
		{"error handling is hard", "", "", ""},
		{"[1-2] pick up milk", "", "", ""},
		{"[todo] call Bob", "", "", ""},
		{"NAME=value", "", "", ""},
		{"a=1 b=2 c=3", "", "", ""},
		{"    at acme.Worker.run(Worker.java:88)", "", "", ""},
		{"=== the server starts again ===", "", "", ""},
		{"name | size | price", "", "", ""},
		{"", "", "", ""},
	}
	for c in cases {
		for cr in ([]string{"", "\r"}) {
			line := strings.concatenate({c.line, cr}, context.temp_allocator)
			L, ok := log_lead(transmute([]u8)line)
			parts := make([dynamic]string, context.temp_allocator)
			for k in 0 ..< L.n {append(&parts, line[L.lo[k]:L.hi[k]])}
			got := strings.join(parts[:], " / ", context.temp_allocator)
			level := line[L.level_lo:L.level_hi] if L.level_lo >= 0 else ""
			testing.expectf(t, ok == (c.level != "" || c.parts != ""), "%q: a log line %v", c.line, ok)
			if !ok {continue}
			testing.expectf(t, got == c.parts, "%q: parts %q, want %q", c.line, got, c.parts)
			testing.expectf(t, line[L.text:len(c.line)] == c.text, "%q: the last part is %q, want %q", c.line, line[L.text:len(c.line)], c.text)
			testing.expectf(t, level == c.level, "%q: level %q, want %q", c.line, level, c.level)
		}
	}
}

// Any cut of any line: no byte outside of it, parts in order, never a partial split.
@(test)
log_lead_cut_test :: proc(t: ^testing.T) {
	for l in ([]string{"[2026-12-24 10:00:01] [error] [client [::1]:4] text", "time=\"2026-12-24T10:00:01Z\" level=\"er\\\"ror\" msg=\"a \\\" b\" x=", "2026-12-24 10:00:01 | ERROR | w 3 | text | more", "2026-12-24 10:00:01,123 - a - b - ERROR - text"}) {
		for a in 0 ..= len(l) {
			for b in a ..= len(l) {
				s := transmute([]u8)l[a:b]
				L, ok := log_lead(s)
				if !ok {continue}
				last := 0
				for k in 0 ..< L.n {
					testing.expectf(t, int(L.lo[k]) >= last && L.hi[k] > L.lo[k], "%q part %d", string(s), k)
					last = int(L.hi[k])
				}
				testing.expectf(t, L.text >= last && L.text <= len(s) && L.level_hi <= len(s) && L.stamp_hi <= len(s), "%q text %d", string(s), L.text)
				toks: [32]Token
				n := lex_log(s, toks[:])
				end := 0
				for k in toks[:n] {
					testing.expectf(t, k.start >= end && k.len > 0 && k.start + k.len <= len(s), "%q token at %d", string(s), k.start)
					end = k.start + k.len
				}
			}
		}
	}
}

// A file that mixes the shapes is a log, line by line; a file of prose is none.
@(test)
fields_log_mixed_test :: proc(t: ^testing.T) {
	sb := strings.builder_make(context.temp_allocator)
	for i in 0 ..< 40 {
		switch i % 5 {
		case 0:
			fmt.sbprintf(&sb, "[2026-12-24 10:00:%02d] [error] [client 1.2.3.4] text\n", i)
		case 1:
			fmt.sbprintf(&sb, "time=2026-12-24T10:00:%02dZ level=info msg=\"x\"\n", i)
		case 2:
			fmt.sbprintf(&sb, "2026-12-24 10:00:%02d | WARN | worker 3 | a | b\n", i)
		case 3:
			fmt.sbprintf(&sb, "2026-12-24 10:00:%02d | WARN | worker 4 | text\n", i)
		case 4:
			fmt.sbprintf(&sb, "=== the server starts again ===\n")
		}
	}
	a, und := fields_auto_detect(transmute([]u8)strings.to_string(sb), true)
	testing.expectf(t, a.kind == .Log && !und, "mixed shapes: Log (%v)", a)
	s, ok := fields_auto_split(a, transmute([]u8)string("2026-12-24 10:00:02 | WARN | worker 3 | a | b"))
	testing.expectf(t, ok && s.n >= 3, "a pipe line splits (%v)", s.n)
	_, ok = fields_auto_split(a, transmute([]u8)string("=== the server starts again ==="))
	testing.expect(t, !ok, "a line of another shape has no split")
	// Half of the row at most, for the whole file.
	testing.expect(t, fields_columns(a, a.lead * 2) && !fields_columns(a, a.lead * 2 - 1), "the last part has half of the row, or a row of its own")
	testing.expect(t, sniff_type(transmute([]u8)string("time=2026-12-24T10:00:01Z level=info msg=a\ntime=2026-12-24T10:00:02Z level=info msg=b\ntime=2026-12-24T10:00:03Z level=warn msg=c\n"), true).kind == .Log, "a key=value log is a log without its name")
	testing.expect(t, sniff_type(transmute([]u8)string("LEVEL=info\nTIME=2026-12-24\nNAME=x\nPORT=1\n"), true).kind != .Log, "a settings file is none")
}
