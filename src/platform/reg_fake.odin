// Layer: platform -- the installer's registry, in memory (test builds only).
//
// Every registry procedure in install.odin asks g_reg_fake first. With one set,
// nothing reaches Windows: the install, the uninstall and the start's refresh of
// the Apps entry run whole against this table. It keeps the rules those paths
// depend on: names ignore case, a write makes the parent keys, a delete takes the
// tree under it, and a value of another type is there but cannot be read as text.
package platform

import "base:runtime"
import "core:slice"
import "core:strings"

when NEWTPAD_TESTS {
	Reg_Fake_Value :: struct {
		kind:   enum u8 {
			Sz,
			Expand_Sz,
			Dword,
			Other, // a type that is not text
		},
		sz:     string,
		dword:  u32,
		writes: int, // how often it was written, for "written once" and "not written"
	}

	Reg_Fake :: struct {
		keys:   map[string]bool, // lowercase key paths
		values: map[string]Reg_Fake_Value, // lowercase "key\x00name"
		writes: int, // every write and delete that was asked for
		order:  [dynamic]string, // the "key\x00name" of each value write, in order
		refuse: string, // a key path (lowercase): writes there are refused
	}

	g_reg_fake: ^Reg_Fake

	@(private = "file")
	low :: proc(s: string) -> string {return strings.to_lower(s, runtime.heap_allocator())}

	@(private = "file")
	slot :: proc(sub, name: string) -> string {
		return low(strings.concatenate({sub, "\x00", name}, context.temp_allocator))
	}

	@(private = "file")
	key_make :: proc(f: ^Reg_Fake, sub: string) {
		k := low(sub)
		for {
			f.keys[k] = true
			cut := strings.last_index_byte(k, '\\')
			if cut < 0 {return}
			k = k[:cut]
		}
	}

	@(private = "file")
	refused :: proc(f: ^Reg_Fake, sub: string) -> bool {return f.refuse != "" && strings.has_prefix(low(sub), f.refuse)}

	@(private = "file")
	put :: proc(sub, name: string, v: Reg_Fake_Value) -> bool {
		f := g_reg_fake
		f.writes += 1
		if refused(f, sub) {return false}
		key_make(f, sub)
		k := slot(sub, name)
		w := v
		w.writes = f.values[k].writes + 1
		f.values[k] = w
		append(&f.order, k)
		return true
	}

	@(private)
	reg_fake_set_sz :: proc(sub, name, value: string, expand: bool) -> bool {
		return put(sub, name, {kind = .Expand_Sz if expand else .Sz, sz = strings.clone(value, runtime.heap_allocator())})
	}
	@(private)
	reg_fake_set_dword :: proc(sub, name: string, v: u32) -> bool {return put(sub, name, {kind = .Dword, dword = v})}
	@(private)
	reg_fake_create_key :: proc(sub: string) -> bool {
		g_reg_fake.writes += 1
		if refused(g_reg_fake, sub) {return false}
		key_make(g_reg_fake, sub)
		return true
	}
	@(private)
	reg_fake_read_sz :: proc(sub, name: string) -> (value: string, expand: bool, res: Reg_Read) {
		v, has := g_reg_fake.values[slot(sub, name)]
		if !has {return "", false, .Missing}
		if v.kind != .Sz && v.kind != .Expand_Sz {return "", false, .Failed}
		return v.sz, v.kind == .Expand_Sz, .Ok
	}
	@(private)
	reg_fake_delete_value :: proc(sub, name: string) -> bool {
		g_reg_fake.writes += 1
		delete_key(&g_reg_fake.values, slot(sub, name))
		return true
	}
	@(private)
	reg_fake_delete_tree :: proc(sub: string) -> bool {
		f := g_reg_fake
		f.writes += 1
		if refused(f, sub) {return false}
		k := low(sub)
		under := low(strings.concatenate({sub, `\`}, context.temp_allocator))
		of := low(strings.concatenate({sub, "\x00"}, context.temp_allocator))
		// Collected first: a map is not changed while it is walked.
		gone := make([dynamic]string, 0, 16, context.temp_allocator)
		for q in f.keys {if q == k || strings.has_prefix(q, under) {append(&gone, q)}}
		for q in gone {delete_key(&f.keys, q)}
		clear(&gone)
		for q in f.values {if strings.has_prefix(q, under) || strings.has_prefix(q, of) {append(&gone, q)}}
		for q in gone {delete_key(&f.values, q)}
		return true
	}
	@(private)
	reg_fake_key_exists :: proc(sub: string) -> bool {return low(sub) in g_reg_fake.keys}
	@(private)
	reg_fake_delete_if_empty :: proc(sub: string) -> bool {
		f := g_reg_fake
		k := low(sub)
		if !(k in f.keys) {return true}
		under := low(strings.concatenate({sub, `\`}, context.temp_allocator))
		of := low(strings.concatenate({sub, "\x00"}, context.temp_allocator))
		for q in f.keys {if strings.has_prefix(q, under) {return false}}
		for q in f.values {if strings.has_prefix(q, of) {return false}}
		f.writes += 1
		delete_key(&f.keys, k)
		return true
	}

	// The table as text, sorted, one value per line: "key [name] = value".
	reg_fake_dump :: proc(allocator := context.temp_allocator) -> string {
		lines := make([dynamic]string, 0, 64, context.temp_allocator)
		for q, v in g_reg_fake.values {
			cut := strings.index_byte(q, 0)
			val := v.sz
			#partial switch v.kind {
			case .Dword:
				val = "(dword)"
			case .Other:
				val = "(not text)"
			}
			append(&lines, strings.concatenate({q[:cut], " [", q[cut + 1:], "] = ", val}, context.temp_allocator))
		}
		slice.sort(lines[:])
		return strings.join(lines[:], "\n", allocator)
	}

	// A value of a type that is not text, for the paths that must not guess.
	reg_fake_put_other :: proc(sub, name: string) {put(sub, name, {kind = .Other})}
}
