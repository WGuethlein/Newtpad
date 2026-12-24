// Layer: program -- commands that build a text and then write it over the old one.
//
// An `append` that finds no memory adds nothing and says nothing: what is built after it
// is short, and it would go over the whole text. So such a command runs with allocators
// that remember a refusal, and asks once, before it writes:
//
//	context.allocator, context.temp_allocator = edit_mem_begin()
//	... build `out` ...
//	if edit_mem_failed(doc) {return} // nothing is changed, and notice_tick says why
//
// The edit itself does not need this: it takes everything it needs before it changes
// anything (edit_begin, doc.odin).
package main

import "core:mem"

NO_MEMORY_NOTE :: "There is not enough memory for this change. Nothing was changed."

@(private = "file")
Edit_Mem :: struct {
	backing: mem.Allocator,
	failed:  bool,
}

// Not on a stack: an array that a command makes keeps its allocator for as long as it
// lives. Main thread only, as every edit is.
@(private = "file")
g_edit_heap, g_edit_temp: Edit_Mem

@(private = "file")
edit_mem_proc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	m := (^Edit_Mem)(data)
	b, err := m.backing.procedure(m.backing.data, mode, size, alignment, old, old_size, loc)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if err != nil && size > 0 {m.failed = true}
	}
	return b, err
}

// The caller's allocators, watched. A command inside another one goes on with its watch.
@(optimization_mode = "favor_size")
edit_mem_begin :: #force_no_inline proc() -> (heap, temp: mem.Allocator) {
	watch :: #force_no_inline proc(m: ^Edit_Mem, a: mem.Allocator) -> mem.Allocator {
		if a.data != m {m^ = {backing = a}}
		return {edit_mem_proc, m}
	}
	return watch(&g_edit_heap, context.allocator), watch(&g_edit_temp, context.temp_allocator)
}

// Did the command ask for memory that was not there? Then it must not write what it built.
edit_mem_failed :: proc(doc: ^Document) -> bool {
	if !edit_mem_refused() {return false}
	doc.no_memory = true
	return true
}

// The same, for work that is no edit.
edit_mem_refused :: proc() -> bool {return g_edit_heap.failed || g_edit_temp.failed}
