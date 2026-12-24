// Layer: say -- text from a format string, for everything the program shows, writes
// and logs. It stands in for core:fmt, under the same names, so a file asks for it with
//
//	import fmt "src:say"
//
// Why not core:fmt: that package can print any type there is, and to do that it brings
// the names of all 2,732 Windows error codes and the description of every type they
// touch. That was about 0.3 MB of the exe (tools\exe_map.py). This one prints what the
// program prints: text, whole numbers, floats, characters, yes/no, enums, pointers.
//
// The words are the same ones. say_test.odin asks both for the same line and compares,
// widths and quoting included, also where core:fmt is odd: %5d pads with zeros, and a
// precision does not cut a text. The numbers behind %f are core:strconv's.
//
// A type it does not know prints as %!(type), and so does a wrong verb. Test code keeps
// core:fmt.
package say

import "base:runtime"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"

@(private)
Spec :: struct {
	width, prec:                         int,
	width_set, prec_set:                 bool,
	minus, zero, plus, space, hash:      bool,
}

// `tprintf` and the others are never copied into their caller: 600 places call them,
// and none is in a loop that a frame waits for.

@(optimization_mode = "favor_size")
tprintf :: #force_no_inline proc(format: string, args: ..any) -> string {
	b := strings.builder_make(context.temp_allocator)
	return sbprintf(&b, format, ..args)
}

@(optimization_mode = "favor_size")
aprintf :: #force_no_inline proc(format: string, args: ..any, allocator := context.allocator) -> string {
	b: strings.Builder
	strings.builder_init(&b, allocator)
	return sbprintf(&b, format, ..args)
}

// Into the caller's bytes. What does not fit is left out.
@(optimization_mode = "favor_size")
bprintf :: #force_no_inline proc(buf: []u8, format: string, args: ..any) -> string {
	b := strings.builder_from_bytes(buf)
	return sbprintf(&b, format, ..args)
}

@(optimization_mode = "favor_size")
sbprint :: #force_no_inline proc(b: ^strings.Builder, args: ..any) -> string {
	for a, i in args {
		if i > 0 {strings.write_byte(b, ' ')}
		write_any(b, a, 'v', {})
	}
	return strings.to_string(b^)
}

@(optimization_mode = "favor_size")
sbprintfln :: #force_no_inline proc(b: ^strings.Builder, format: string, args: ..any) -> string {
	sbprintf(b, format, ..args)
	strings.write_byte(b, '\n')
	return strings.to_string(b^)
}

@(optimization_mode = "favor_size")
sbprintf :: #force_no_inline proc(b: ^strings.Builder, format: string, args: ..any) -> string {
	next := 0
	for i := 0; i < len(format); {
		from := i
		for i < len(format) && format[i] != '%' && format[i] != '{' && format[i] != '}' {i += 1}
		strings.write_string(b, format[from:i])
		if i >= len(format) {break}
		c := format[i]
		i += 1
		if c != '%' { 	// "{{" is one brace, as in core:fmt. "{}" is not a verb here.
			strings.write_byte(b, c)
			if i < len(format) && format[i] == c {i += 1}
			continue
		}
		s: Spec
		flags: for ; i < len(format); i += 1 {
			switch format[i] {
			case '+': s.plus = true
			case '-': s.minus, s.zero = true, false
			case ' ': s.space = true
			case '#': s.hash = true
			case '0': s.zero = !s.minus
			case: break flags
			}
		}
		s.width, i, s.width_set = digits(format, i)
		if i < len(format) && format[i] == '.' {
			s.prec, i, _ = digits(format, i + 1)
			s.prec_set = true
		}
		if i >= len(format) {
			strings.write_string(b, "%!(NO VERB)")
			break
		}
		verb, n := utf8.decode_rune_in_string(format[i:])
		i += n
		if verb == '%' {
			strings.write_byte(b, '%')
			continue
		}
		if next >= len(args) {
			strings.write_string(b, "%!(MISSING ARGUMENT)")
			continue
		}
		write_any(b, args[next], verb, s)
		next += 1
	}
	if next < len(args) {
		strings.write_string(b, "%!(EXTRA ")
		for a, k in args[next:] {
			if k > 0 {strings.write_string(b, ", ")}
			write_any(b, a, 'v', {})
		}
		strings.write_byte(b, ')')
	}
	return strings.to_string(b^)
}

// --- to the console, for a build or a caller that has one ------------------------------

// Where those lines go. The platform layer sets it (platform/args.odin); without it
// they go nowhere.
console_write: proc(to_stderr: bool, text: []u8)

@(optimization_mode = "favor_size")
printfln :: #force_no_inline proc(format: string, args: ..any) {
	b := strings.builder_make(context.temp_allocator)
	sbprintfln(&b, format, ..args)
	if console_write != nil {console_write(false, b.buf[:])}
}

@(optimization_mode = "favor_size")
println :: #force_no_inline proc(args: ..any) {
	b := strings.builder_make(context.temp_allocator)
	sbprint(&b, ..args)
	strings.write_byte(&b, '\n')
	if console_write != nil {console_write(false, b.buf[:])}
}

@(optimization_mode = "favor_size")
eprintfln :: #force_no_inline proc(format: string, args: ..any) {
	b := strings.builder_make(context.temp_allocator)
	sbprintfln(&b, format, ..args)
	if console_write != nil {console_write(true, b.buf[:])}
}

@(optimization_mode = "favor_size")
eprintln :: #force_no_inline proc(args: ..any) {
	b := strings.builder_make(context.temp_allocator)
	sbprint(&b, ..args)
	strings.write_byte(&b, '\n')
	if console_write != nil {console_write(true, b.buf[:])}
}

@(optimization_mode = "favor_size")
eprint :: #force_no_inline proc(args: ..any) {
	b := strings.builder_make(context.temp_allocator)
	sbprint(&b, ..args)
	if console_write != nil {console_write(true, b.buf[:])}
}

@(optimization_mode = "favor_size")
panicf :: #force_no_inline proc(format: string, args: ..any, loc := #caller_location) -> ! {
	panic(tprintf(format, ..args), loc)
}

// --- one value -------------------------------------------------------------------------

@(private)
digits :: proc(s: string, from: int) -> (v, to: int, ok: bool) {
	to = from
	for to < len(s) && s[to] >= '0' && s[to] <= '9' {
		v = v * 10 + int(s[to] - '0')
		to += 1
	}
	return v, to, to > from
}

@(private, optimization_mode = "favor_size")
write_any :: #force_no_inline proc(b: ^strings.Builder, a: any, verb: rune, s: Spec) {
	if a.data == nil || a.id == nil {
		strings.write_string(b, "<nil>")
		return
	}
	ti := runtime.type_info_base(type_info_of(a.id))
	#partial switch v in ti.variant {
	case runtime.Type_Info_String:
		t: string
		if v.encoding != .UTF_8 {break}
		if v.is_cstring {t = string((^cstring)(a.data)^)} else {t = (^string)(a.data)^}
		if write_text(b, t, verb, s) {return}
	case runtime.Type_Info_Integer:
		if ti.size == 16 && !v.signed && (verb == 'd' || verb == 'v') { // a file's id
			buf: [40]u8
			at := len(buf)
			for u := (^u128)(a.data)^; ; u /= 10 {
				at -= 1
				buf[at] = '0' + u8(u % 10)
				if u < 10 {break}
			}
			strings.write_string(b, string(buf[at:]))
			return
		}
		if u, ok := whole(a.data, ti.size, v.signed); ok && v.endianness == .Platform && write_int(b, u, v.signed, verb, s) {return}
	case runtime.Type_Info_Rune:
		r := (^rune)(a.data)^
		switch verb {
		case 'c', 'r', 'v':
			strings.write_rune(b, r)
			return
		case 'q':
			strings.write_quoted_rune(b, r)
			return
		}
		if write_int(b, u64(u32(r)), false, verb, s) {return}
	case runtime.Type_Info_Boolean:
		on, _ := whole(a.data, ti.size, false)
		if verb == 'v' || verb == 't' {
			write_text(b, "true" if on != 0 else "false", 's', s)
			return
		}
	case runtime.Type_Info_Float:
		f: f64
		switch ti.size {
		case 4: f = f64((^f32)(a.data)^)
		case 8: f = (^f64)(a.data)^
		}
		if (ti.size == 4 || ti.size == 8) && v.endianness == .Platform && write_float(b, f, ti.size * 8, verb, s) {return}
	case runtime.Type_Info_Enum:
		base := runtime.type_info_base(v.base)
		signed := false
		if k, is := base.variant.(runtime.Type_Info_Integer); is {signed = k.signed}
		u, _ := whole(a.data, base.size, signed)
		switch verb {
		case 'd', 'i':
			write_int(b, u, signed, verb, s)
			return
		case 's', 'v', 'q':
			for value, i in v.values {
				if u64(value) == u {
					write_text(b, v.names[i], verb, s)
					return
				}
			}
			strings.write_string(b, "%!(BAD ENUM VALUE=")
			write_int(b, u, signed, 'd', s)
			strings.write_byte(b, ')')
			return
		}
	case runtime.Type_Info_Pointer:
		u := (^u64)(a.data)^
		switch verb {
		case 'p', 'v':
			if !s.hash {strings.write_string(b, "0x")}
			write_int(b, u, false, 'X', s)
			return
		case 'x', 'X':
			write_int(b, u, false, verb, s)
			return
		}
	}
	strings.write_string(b, "%!")
	strings.write_rune(b, verb)
	strings.write_string(b, "(type)")
}

// The bits of a whole number of this size, sign-extended when it has a sign.
@(private)
whole :: proc(p: rawptr, size: int, signed: bool) -> (u: u64, ok: bool) {
	switch size {
	case 1: return u64((^i8)(p)^) if signed else u64((^u8)(p)^), true
	case 2: return u64((^i16)(p)^) if signed else u64((^u16)(p)^), true
	case 4: return u64((^i32)(p)^) if signed else u64((^u32)(p)^), true
	case 8: return (^u64)(p)^, true
	}
	return 0, false
}

@(private, optimization_mode = "favor_size")
write_text :: proc(b: ^strings.Builder, t: string, verb: rune, s: Spec) -> bool {
	switch verb {
	case 's', 'v':
		if s.minus {strings.write_string(b, t)}
		for _ in len(t) ..< s.width {strings.write_byte(b, ' ')}
		if !s.minus {strings.write_string(b, t)}
	case 'q':
		strings.write_quoted_string(b, t)
	case:
		return false
	}
	return true
}

@(private, optimization_mode = "favor_size")
write_int :: proc(b: ^strings.Builder, u: u64, signed: bool, verb: rune, s: Spec) -> bool {
	base := u64(10)
	hex := "0123456789abcdef"
	switch verb {
	case 'd', 'i', 'v':
	case 'x': base = 16
	case 'X': base, hex = 16, "0123456789ABCDEF"
	case 'c', 'r':
		strings.write_rune(b, rune(u))
		return true
	case:
		return false
	}
	if s.hash && base == 16 && !signed {strings.write_string(b, "0x")}
	if s.prec_set && s.prec == 0 && u == 0 {
		fill(b, s.width, s)
		return true
	}
	neg := signed && i64(u) < 0
	buf: [24]u8
	at := len(buf)
	for v := -u if neg else u; ; v /= base {
		at -= 1
		buf[at] = hex[v % base]
		if v < base {break}
	}
	if s.hash && base == 16 && signed && !s.zero {
		buf[at - 1], buf[at - 2] = 'x', '0'
		at -= 2
	}
	if neg || s.plus {
		at -= 1
		buf[at] = '-' if neg else '+'
	}
	pad(b, string(buf[at:]), s)
	return true
}

@(private, optimization_mode = "favor_size")
write_float :: proc(b: ^strings.Builder, f: f64, bits: int, verb: rune, s: Spec) -> bool {
	form, prec := byte('g'), -1
	switch verb {
	case 'g', 'v':
	case 'f': form, prec = 'f', 3
	case 'e': form, prec = 'e', 6
	case: return false
	}
	if s.prec_set {prec = s.prec}
	buf: [386]u8
	t := strconv.write_float(buf[:], f, form, prec, bits)
	if !s.plus && t[0] == '+' && t[1] != 'I' {t = t[1:]}
	pad(b, t, s)
	return true
}

@(private)
fill :: proc(b: ^strings.Builder, n: int, s: Spec) {
	for _ in 0 ..< n {strings.write_byte(b, ' ' if s.space else '0')}
}

@(private, optimization_mode = "favor_size")
pad :: proc(b: ^strings.Builder, t: string, s: Spec) {
	t := t
	n := s.width - len(t)
	if !s.width_set || n <= 0 {
		strings.write_string(b, t)
	} else if s.minus {
		strings.write_string(b, t)
		fill(b, n, s)
	} else {
		if !s.space && (t[0] == '-' || t[0] == '+') {
			strings.write_byte(b, t[0])
			t = t[1:]
		}
		fill(b, n, s)
		strings.write_string(b, t)
	}
}
