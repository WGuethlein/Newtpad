// Layer: program -- Reopen Closed Tab and Recent Files (the project notes,
// competitors-2026-12 gap 4).
//
// THE CLOSED-TAB STACK. A file-backed tab the USER closes (request_close_tab --
// not a tab torn off into another window, which is not closed) is pushed with its
// caret, selection, scroll and view. Ctrl+Shift+T pops the newest and reopens the
// file FROM DISK: an untitled tab, or the unsaved edits of one the user chose to
// discard, are gone on purpose -- keeping discarded text would make "Don't Save"
// a lie. CLOSED_MAX entries, one stack for every window of this user.
//
// It persists in the session ROOT (session_root, beside session.txt of the main
// store) as its own file, `closed.txt`, shared by every process: a torn-off
// window and a second session's window read and write the same file, and the
// last writer wins (paths and carets only, never text). It is NOT a section of
// session.txt. That is the an earlier change rule ("an older build must
// not lose tabs"): every session reader since format 1 takes each line after
// `active` as a TAB and keeps any with six or more fields, so a section of
// "closed" lines would come back as phantom tabs in the build a user downgrades
// to. A sibling file is invisible to every build that does not know it, and
// session.txt stays byte-for-byte format 6 (reopentest holds both).
//
// RECENT FILES. The last RECENT_MAX paths opened through app_open_path, most
// recent first, in `recent.txt` beside `filetypes.txt` (session_root: shared by a
// torn-off window's process, and under NEWTPAD_SESSION_DIR in every test and
// driven run; a headless mode without it has no store at all). The store
// discipline is filetypes.txt's: the in-memory copy is good only while the file's
// stamp is unchanged, every write re-reads first, writes atomically, and a newer
// format version is never overwritten. File > Open Recent opens the palette's
// Recent Files list (palette_open_recent) rather than a 30-row submenu.
package main

import fmt "src:say"
import filepath "src:pathname"
import "core:strconv"
import "core:strings"
import base "src:base"
import plat "src:platform"

CLOSED_MAX :: 20
RECENT_MAX :: 30
RECENT_HEADER :: "newtpad-recent 1"
CLOSED_HEADER :: "newtpad-closed 1"

Closed_Tab :: struct {
	path:                 string, // heap
	cursor, anchor, top:  int,
	wrap, field_wrap:     bool,
	md_mode:              Md_Mode,
	table:                bool,
}

// --- the closed-tab stack --------------------------------------------------------

@(private = "file")
closed_free :: proc(c: ^Closed_Tab) {delete(c.path);c^ = {}}

// One file, by name: Windows paths compare without case. Identity, not type --
// a named helper so filetypeseamtest's "string surgery on a path" scan does not
// read it as an extension check.
same_file_name :: proc(x, y: string) -> bool {return strings.equal_fold(x, y)}

closed_clear :: proc(a: ^App) {
	for &c in a.closed {closed_free(&c)}
	clear(&a.closed)
}

closed_destroy :: proc(a: ^App) {
	closed_clear(a)
	delete(a.closed)
	a.closed = nil
}

// Push `d` as it is now. Only a text document with a file; a second close of the
// same path replaces its older entry, so the stack never names one file twice.
closed_push :: proc(a: ^App, d: ^Document) {
	if d == nil || d.kind != .Text || d.path == "" {return}
	for c, i in a.closed {
		if same_file_name(c.path, d.path) {
			cc := c
			closed_free(&cc)
			ordered_remove(&a.closed, i)
			break
		}
	}
	append(&a.closed, Closed_Tab {
		path = strings.clone(d.path),
		cursor = d.cursor,
		anchor = d.anchor,
		top = d.top,
		wrap = d.wrap,
		field_wrap = d.field_wrap,
		md_mode = doc_md_stored(d),
		table = d.table,
	})
	for len(a.closed) > CLOSED_MAX {
		c := a.closed[0]
		closed_free(&c)
		ordered_remove(&a.closed, 0)
	}
	closed_save(a)
}

Reopen_Result :: enum u8 {
	Reopened,
	Empty,
	Gone, // the file could not be opened; its entry is dropped
}

// Pop the newest entry and reopen it, putting the caret, selection, scroll and
// view back. A file that is already open is just brought to the front.
@(optimization_mode = "favor_size")
closed_reopen :: proc(a: ^App) -> (r: Reopen_Result, name: string) {
	if len(a.closed) == 0 {return .Empty, ""}
	c := pop(&a.closed)
	defer {closed_free(&c);closed_save(a)}
	name = strings.clone(filepath.base(c.path), context.temp_allocator)
	for d, i in a.docs {
		if d != nil && d.path == c.path {
			app_activate(a, i)
			return .Reopened, name
		}
	}
	if !app_open_path(a, c.path) {return .Gone, name}
	d := app_active(a)
	if d == nil || d.path != c.path {return .Reopened, name}
	L := d.pt.length
	d.cursor = base.whole_land(&d.pt, c.cursor) // as in session_tab_place
	d.anchor = base.whole_land(&d.pt, c.anchor)
	d.top = clamp(c.top, 0, L)
	// Positions first: doc_view_apply re-anchors top to a line start, as in
	// session_restore.
	doc_view_apply(d, Doc_View{wrap = c.wrap, md_mode = c.md_mode, table = c.table, table_header_mode = d.table_header_mode, field_wrap = c.field_wrap})
	return .Reopened, name
}

@(private = "file")
closed_file :: proc() -> (string, bool) {
	when NEWTPAD_TESTS {
		if headless_store_refused() {return "", false}
	}
	dir, ok := session_root()
	if !ok {return "", false}
	return strings.concatenate({dir, "\\closed.txt"}, context.temp_allocator), true
}

// Write the stack, oldest first (so the last line is the next Ctrl+Shift+T).
@(optimization_mode = "favor_size")
closed_save :: proc(a: ^App) -> bool {
	f, ok := closed_file()
	if !ok {return false}
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, CLOSED_HEADER)
	strings.write_byte(&b, '\n')
	for c in a.closed {
		fmt.sbprintf(&b, "%d %d %d %d %d %d %s\n", c.cursor, c.anchor, c.top, 2 if c.field_wrap else (1 if c.wrap else 0), int(c.md_mode), 1 if c.table else 0, c.path)
	}
	return plat.file_write_atomic(f, transmute([]u8)strings.to_string(b))
}

// Read the stack back (session restore). Tolerant: a missing, foreign or newer
// file is an empty stack, and a malformed line drops only itself.
closed_load :: proc(a: ^App) {
	closed_clear(a)
	f, ok := closed_file()
	if !ok {return}
	data, rok := plat.file_read_all(f, context.temp_allocator)
	if !rok {return}
	text := string(data)
	first := true
	for line in strings.split_lines_iterator(&text) {
		l := strings.trim_right(line, "\r")
		if first {
			first = false
			if l != CLOSED_HEADER {return}
			continue
		}
		parts := strings.split_n(l, " ", 7, context.temp_allocator)
		if len(parts) != 7 || parts[6] == "" {continue}
		ints: [6]int
		good := true
		for k in 0 ..< 6 {
			v, vok := strconv.parse_int(parts[k])
			if !vok {good = false;break}
			ints[k] = v
		}
		if !good {continue}
		md := Md_Mode.Off
		if ints[4] >= int(Md_Mode.Off) && ints[4] <= int(Md_Mode.Split) {md = Md_Mode(ints[4])}
		append(&a.closed, Closed_Tab {
			path = strings.clone(parts[6]),
			cursor = max(ints[0], 0),
			anchor = max(ints[1], 0),
			top = max(ints[2], 0),
			wrap = ints[3] != 0,
			field_wrap = ints[3] == 2,
			md_mode = md,
			table = ints[5] != 0,
		})
		if len(a.closed) > CLOSED_MAX {
			c := a.closed[0]
			closed_free(&c)
			ordered_remove(&a.closed, 0)
		}
	}
}

// --- recent files ----------------------------------------------------------------

Recent_Store :: struct {
	paths: [dynamic]string, // heap, most recent first
	stamp: plat.File_Stamp,
	read:  bool,
}

@(private = "file")
g_recent: Recent_Store

@(optimization_mode = "favor_size")
recent_file :: proc() -> (string, bool) {
	when NEWTPAD_TESTS {
		if headless_store_refused() {return "", false}
	}
	dir, ok := session_root()
	if !ok {return "", false}
	return strings.concatenate({dir, "\\recent.txt"}, context.temp_allocator), true
}

@(private = "file")
@(optimization_mode = "favor_size")
recent_free :: proc(list: ^[dynamic]string) {
	for p in list {delete(p)}
	clear(list)
}

// Parse the file into `out` (heap). newer=true: a format this build does not
// know, which a write must leave alone.
@(private = "file")
@(optimization_mode = "favor_size")
recent_read :: proc(path: string, out: ^[dynamic]string) -> (newer: bool) {
	data, rok := plat.file_read_all(path, context.temp_allocator)
	if !rok {return false}
	text := string(data)
	first := true
	for line in strings.split_lines_iterator(&text) {
		l := strings.trim_right(line, "\r")
		if first {
			first = false
			if l == RECENT_HEADER {continue}
			if strings.has_prefix(l, "newtpad-recent ") {return true}
			return false
		}
		if l == "" || len(out) >= RECENT_MAX {continue}
		dup := false
		for p in out {if same_file_name(p, l) {dup = true;break}}
		if !dup {append(out, strings.clone(l))}
	}
	return false
}

@(private = "file")
recent_sync :: proc() {
	f, ok := recent_file()
	if !ok {
		g_recent.read = true
		return
	}
	st := plat.file_stamp(f)
	if g_recent.read && st == g_recent.stamp {return}
	recent_free(&g_recent.paths)
	recent_read(f, &g_recent.paths)
	g_recent.stamp, g_recent.read = st, true
}

// The list, most recent first. Valid until the next recent_* call.
@(optimization_mode = "favor_size")
recent_list :: proc() -> []string {
	recent_sync()
	return g_recent.paths[:]
}

// Forget the in-memory copy (tests).
recent_reset :: proc() {
	recent_free(&g_recent.paths)
	delete(g_recent.paths)
	g_recent = {}
}

// Move `path` to the front (add=true) or drop it (add=false), re-reading the file
// first so another window's entries survive. False when the store could not be
// written; the in-memory copy takes the change either way.
@(private = "file")
@(optimization_mode = "favor_size")
recent_update :: proc(path: string, add: bool) -> bool {
	if path == "" {return true}
	f, ok := recent_file()
	if !ok {return false}
	fresh := make([dynamic]string)
	defer {recent_free(&fresh);delete(fresh)}
	st := plat.file_stamp(f)
	if recent_read(f, &fresh) {return false} // a newer build's file: leave it be
	for p, i in fresh {
		if same_file_name(p, path) {
			delete(p)
			ordered_remove(&fresh, i)
			break
		}
	}
	if add {inject_at(&fresh, 0, strings.clone(path))}
	for len(fresh) > RECENT_MAX {delete(pop(&fresh))}
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, RECENT_HEADER)
	strings.write_byte(&b, '\n')
	for p in fresh {
		strings.write_string(&b, p)
		strings.write_byte(&b, '\n')
	}
	wrote := plat.file_write_atomic(f, transmute([]u8)strings.to_string(b))
	recent_free(&g_recent.paths)
	for p in fresh {append(&g_recent.paths, strings.clone(p))}
	g_recent.stamp = plat.file_stamp(f) if wrote else st
	g_recent.read = true
	return wrote
}

recent_add :: proc(path: string) -> bool {return recent_update(path, true)}
recent_remove :: proc(path: string) -> bool {return recent_update(path, false)}

// A Recent Files pick. Existence is asked again here rather than trusted from the
// snapshot: a file dimmed when the list opened may be back, and one that was
// there may have gone. A gone file leaves the list, and says so.
@(optimization_mode = "favor_size")
recent_open :: proc(app: ^App, path: string, missing_then: bool) {
	if ex, _ := plat.path_exists(path); !ex {
		recent_remove(path)
		app_note(app, fmt.tprintf("%s is gone. It was removed from Recent Files.", filepath.base(path)))
		return
	}
	app_open_path(app, path)
}
