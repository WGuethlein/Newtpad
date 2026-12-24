// Layer: pathname -- the parts of a Windows path as text: no disk, no Win32. It answers
// what core:path/filepath answers, letter for letter (pathname_test.odin compares the
// two), so a file asks for it with
//
//	import filepath "src:pathname"
//
// core:path/filepath stands on core:os, and importing that one costs the exe 0.15 MB
// (program/harness.odin says why).
package pathname

import "base:runtime"
import "core:strings"

SEPARATOR :: '\\'

@(private)
is_sep :: proc(c: u8) -> bool {return c == '\\' || c == '/'}

// The last part: "C:\a\b.txt" -> "b.txt". "" -> ".".
base :: proc(path: string) -> string {
	if path == "" {return "."}
	_, name := split(path)
	return name
}

// The folder, without the separator at its end unless it is the root. "" -> ".".
dir :: proc(path: string) -> string {
	if path == "" {return "."}
	d, _ := split(path)
	return d
}

// ".txt", from the last dot of the last part; "" when it has none.
ext :: proc(path: string) -> string {
	for i := len(path) - 1; i >= 0 && !is_sep(path[i]); i -= 1 {
		if path[i] == '.' {return path[i:]}
	}
	return ""
}

split :: proc(path: string) -> (dir, name: string) {
	vol := volume_len(path)
	i := len(path) - 1
	for i >= vol && !is_sep(path[i]) {i -= 1}
	switch {
	case i == vol: return path[:i + 1], path[i + 1:]
	case i > vol: return path[:i], path[i + 1:]
	}
	return "", path
}

// The parts with one separator between them, and "." and ".." worked out.
@(optimization_mode = "favor_size")
join :: proc(elems: []string, allocator := context.allocator) -> (joined: string, err: runtime.Allocator_Error) {
	for e, i in elems {
		if e == "" {continue}
		return clean(strings.join(elems[i:], "\\", context.temp_allocator) or_return, allocator)
	}
	return "", nil
}

@(private)
@(optimization_mode = "favor_size")
clean :: proc(path: string, allocator: runtime.Allocator) -> (cleaned: string, err: runtime.Allocator_Error) {
	if path == "" || path == "." {return strings.clone(".", allocator)}
	// One byte more than the path: each part ends in a separator, and the last goes again.
	// Two more, for ".." after a drive that has no separator.
	buf := make([]u8, len(path) + 3, context.temp_allocator) or_return
	start := volume_len(path)
	rooted := start > 0
	if rooted {
		if len(path) > start && is_sep(path[start]) {start += 1}
		copy(buf, path[:start])
		for &c in buf[:start] {if is_sep(c) {c = SEPARATOR}}
	}
	head, n := start, start
	for i, j := start, start; i <= len(path); i += 1 {
		if i < len(path) && !is_sep(path[i]) {continue}
		part := path[j:i]
		j = i + 1
		switch part {
		case "", ".":
		case "..":
			if !rooted && n == head { // a relative path may go further up
				copy(buf[n:], "..\\")
				n += 3
				head = n
			} else { // back to the separator before the last part
				back := head
				for k := n - 2; k >= head; k -= 1 {
					if is_sep(buf[k]) {
						back = k + 1
						break
					}
				}
				n = back
			}
		case:
			copy(buf[n:], part)
			n += len(part)
			buf[n] = SEPARATOR
			n += 1
		}
	}
	if n > start {n -= 1}
	if n == 0 {return strings.clone(".", allocator)}
	return strings.clone(string(buf[:n]), allocator)
}

// How long the front is that names a drive or a share: "C:", "\\host\share", "\\?\C:".
// A device path ("\\.\X") is all front.
@(private)
@(optimization_mode = "favor_size")
volume_len :: proc(path: string) -> int {
	letter :: proc(c: u8) -> bool {return (c | 0x20) >= 'a' && (c | 0x20) <= 'z'}
	if len(path) < 2 {return 0}
	if path[1] == ':' && letter(path[0]) {return 2}
	if !is_sep(path[0]) || !is_sep(path[1]) {return 0}
	if len(path) >= 5 && path[2] == '.' && is_sep(path[3]) {return len(path)}
	from := 2
	if len(path) >= 5 && path[2] == '?' && is_sep(path[3]) {
		if is_sep(path[4]) {from = 5}
		if len(path) >= 6 && path[5] == ':' {return 6 if letter(path[4]) else 0}
	}
	slashes, host := 0, false
	for i in from ..< len(path) {
		if is_sep(path[i]) {
			slashes += 1
			if slashes == 2 && host {return i}
		} else {
			host = true
			if slashes == 1 && i == len(path) - 1 {return len(path)}
		}
	}
	return 0
}
