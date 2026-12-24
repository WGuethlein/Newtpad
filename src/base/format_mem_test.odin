#+build-project-name !product
package base

import "base:runtime"
import "core:strings"
import "core:testing"

// An allocator over another that counts its requests, records the largest, and
// refuses request number `fail_at` and every one after it (0: none).
@(private = "file")
Fmt_Probe :: struct {
	inner:   runtime.Allocator,
	n:       int,
	largest: int,
	fail_at: int,
}

@(private = "file")
fmt_probe_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	p := (^Fmt_Probe)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if size > 0 {
			p.n += 1
			p.largest = max(p.largest, size)
			if p.fail_at > 0 && p.n >= p.fail_at {return nil, .Out_Of_Memory}
		}
	}
	return p.inner.procedure(p.inner.data, mode, size, alignment, old, old_size, loc)
}

@(private = "file")
Fmt_Kind :: enum {
	Json,
	Css,
	Xml,
	Html,
}

@(private = "file")
Fmt_Result :: enum {
	Done,
	Too_Large,
	No_Memory,
	Refused, // any reason in the text
}

@(private = "file")
fmt_run :: proc(kind: Fmt_Kind, src: string, max_out: int, allocator: runtime.Allocator) -> (out: []u8, r: Fmt_Result) {
	s := transmute([]u8)src
	switch kind {
	case .Json:
		e: Json_Error
		out, e, _ = json_format(s, 4, allocator, max_out)
		r = .Done if e == .None else .Too_Large if e == .Output_Too_Large else .No_Memory if e == .No_Memory else .Refused
	case .Css:
		e: Css_Error
		out, e, _ = css_format(s, 4, allocator, max_out)
		r = .Done if e == .None else .Too_Large if e == .Output_Too_Large else .No_Memory if e == .No_Memory else .Refused
	case .Xml, .Html:
		e: Xml_Error
		if kind == .Xml {out, e, _ = xml_format(s, 4, allocator, max_out)} else {out, e, _ = html_format(s, 4, allocator, max_out)}
		r = .Done if e == .None else .Too_Large if e == .Output_Too_Large else .No_Memory if e == .No_Memory else .Refused
	}
	return
}

@(private = "file")
FMT_SMALL := [Fmt_Kind]string {
	.Json = `{"a":[1,2,{"b":null,"c":[true,false,"x y"]}],"d":{"e":{"f":[[[[[[1]]]]]]}}}`,
	.Css  = `a:hover,b{color:red;margin:0 1px}@media (min-width:600px){.x{.y{.z{color:rgba(1,2,3,.5)}}}}/* end */`,
	.Xml  = `<r><a x="1"><b><c/><d>text</d></b></a><!-- c --><e><f><g/></f></e></r>`,
	.Html = `<div><p>text <b>bold</b></p><ul><li>one</li><li>two</li></ul><section><div><hr/></div></section></div>`,
}

// The limit is the output's length, to the byte.
@(test)
format_limit_is_exact :: proc(t: ^testing.T) {
	for src, kind in FMT_SMALL {
		whole, r := fmt_run(kind, src, FORMAT_OUT_MAX, context.allocator)
		defer delete(whole)
		testing.expectf(t, r == .Done && len(whole) > len(src), "%v: the control formats (%v, %d bytes from %d)", kind, r, len(whole), len(src))
		same, r2 := fmt_run(kind, src, len(whole), context.allocator)
		defer delete(same)
		testing.expectf(t, r2 == .Done && string(same) == string(whole), "%v: a limit of exactly %d bytes is enough (%v)", kind, len(whole), r2)
		for cut in ([]int{1, 2, len(whole) / 2, len(whole) - 1}) {
			less, r3 := fmt_run(kind, src, len(whole) - cut, context.allocator)
			testing.expectf(t, r3 == .Too_Large && less == nil, "%v: a limit %d bytes short stops it (%v, %d bytes)", kind, cut, r3, len(less))
			delete(less)
		}
	}
}

// It stops WHILE it writes: a small text whose result would be 30 times the limit
// never asks for more memory than the limit and its next doubling.
@(test)
format_limit_stops_early :: proc(t: ^testing.T) {
	MAX :: 1 << 20
	sb := strings.builder_make(context.temp_allocator)
	deep :: proc(sb: ^strings.Builder, s: string, n: int) {for _ in 0 ..< n {strings.write_string(sb, s)}}
	texts: [Fmt_Kind]string
	deep(&sb, "[", 200)
	deep(&sb, "1,", 40_000)
	deep(&sb, "1", 1)
	deep(&sb, "]", 200)
	texts[.Json] = strings.clone(strings.to_string(sb), context.temp_allocator)
	strings.builder_reset(&sb)
	deep(&sb, "a{", 100)
	deep(&sb, "b:1;", 80_000)
	deep(&sb, "}", 100)
	texts[.Css] = strings.clone(strings.to_string(sb), context.temp_allocator)
	strings.builder_reset(&sb)
	deep(&sb, "<a>", 200)
	deep(&sb, "<b/>", 40_000)
	deep(&sb, "</a>", 200)
	texts[.Xml] = strings.clone(strings.to_string(sb), context.temp_allocator)
	strings.builder_reset(&sb)
	deep(&sb, "<div>", 200)
	deep(&sb, "<hr/>", 40_000)
	deep(&sb, "</div>", 200)
	texts[.Html] = strings.clone(strings.to_string(sb), context.temp_allocator)
	for src, kind in texts {
		p := Fmt_Probe{inner = context.allocator}
		out, r := fmt_run(kind, src, MAX, {fmt_probe_proc, &p})
		testing.expectf(t, r == .Too_Large && out == nil, "%v: %d bytes in, stopped (%v)", kind, len(src), r)
		testing.expectf(t, p.largest <= 3 * MAX, "%v: the largest request was %d bytes under a limit of %d", kind, p.largest, MAX)
		delete(out)
	}
}

// Request number 1, 2, 3... fails, for the output and for the check's own memory:
// the answer is "no memory" or the right text, never a text with a hole.
@(test)
format_no_memory_is_noticed :: proc(t: ^testing.T) {
	for src, kind in FMT_SMALL {
		// Long enough that every buffer grows several times.
		sb := strings.builder_make()
		defer strings.builder_destroy(&sb)
		if kind == .Json {strings.write_byte(&sb, '[')}
		if kind == .Xml {strings.write_string(&sb, "<root>")}
		if kind == .Html {strings.write_string(&sb, "<main>")}
		for k in 0 ..< 40 {
			if kind == .Json && k > 0 {strings.write_byte(&sb, ',')}
			strings.write_string(&sb, src)
		}
		if kind == .Json {strings.write_byte(&sb, ']')}
		if kind == .Xml {strings.write_string(&sb, "</root>")}
		if kind == .Html {strings.write_string(&sb, "</main>")}
		long := strings.to_string(sb)
		whole, r := fmt_run(kind, long, FORMAT_OUT_MAX, context.allocator)
		defer delete(whole)
		testing.expectf(t, r == .Done, "%v: the control formats (%v)", kind, r)
		heap, temp := context.allocator, context.temp_allocator
		for which in 0 ..< 2 { 	// 0: the output's allocator fails; 1: the check's
			failed := 0
			for k := 1; k < 4000; k += 1 {
				p := Fmt_Probe{inner = heap if which == 0 else temp, fail_at = k}
				context.temp_allocator = temp if which == 0 else {fmt_probe_proc, &p}
				out, got := fmt_run(kind, long, FORMAT_OUT_MAX, {fmt_probe_proc, &p} if which == 0 else heap)
				context.temp_allocator = temp
				hit := p.n >= k // the failing request was made
				bad := (hit && got != .No_Memory) || (!hit && (got != .Done || string(out) != string(whole)))
				testing.expectf(t, !bad, "%v, %s, request %d fails: %v, %d bytes (whole is %d)", kind, "output" if which == 0 else "check", k, got, len(out), len(whole))
				delete(out, heap)
				free_all(temp)
				if !hit {break}
				failed += 1
			}
			// JSON has no check of its own, and HTML's takes its memory where the output does.
			testing.expectf(t, failed > 0 || ((kind == .Json || kind == .Html) && which == 1), "%v: %d failures tried", kind, failed)
		}
	}
}
