// Layer: program -- the order in which a text changes its place.
//
// THE RULE: a store, a backup, a Recovered file or a handover file is deleted only after what
// replaces it is on the disk: written, flushed, and read back whole (kept_write). A process can
// end after any one step, so between the two there is a moment with the text in both places,
// and never one with it in none.
//
// WHO TAKES A TEXT OVER (App.owed): the store of a window that is gone, whose tabs this window
// has now; and the file that a torn-off tab came in. Both stay until a session.txt of this
// window names a good backup of every unsaved text that came from them. That session.txt also
// says that they are done, in a line `adopted <name> <a> <b> <left>`, so a process that ends
// before it deletes them does not make the next start show their tabs twice. `left`: the
// numbers of backups that no tab has and that could not be moved, or `-`. Every older build
// skips a line of fewer than six fields.
//
// What no mark covers, the text itself says: a tab that comes from such a place and has the
// file and the text of a tab that is here already is that tab (doc_twin). So does a file in the
// Recovered folder.
package main

import fmt "src:say"
import filepath "src:pathname"
import "core:strconv"
import "core:strings"
import base "src:base"
import plat "src:platform"

// Which thing it is, whatever happens to its name: a store by its session.txt, a file by
// itself.
Store_Mark :: struct {
	name: string,
	a, b: u64, // the sequence and the time of a session.txt; the length and the time of a file
	left: string, // see above
}

Owed_Store :: struct {
	path: string, // heap: the store's folder, or the handover file
	mark: Store_Mark, // heap name
	file: bool,
	lock: rawptr, // the store's claim (orphan_claim), held until it is gone
	gens: [dynamic]u64, // the tabs that have its unsaved texts
	safe: bool, // when the last session.txt was written, every text was in a place of its own
	done: bool, // a session.txt on the disk says so
}

// Write `b` to `path`, and see that it is there. For whatever another copy is deleted after.
kept_write :: proc(path: string, b: []u8) -> bool {
	if !plat.file_write_atomic(path, b) {return false}
	return kept_is(path, b)
}

@(optimization_mode = "favor_size")
kept_is :: #force_no_inline proc(path: string, b: []u8) -> bool {
	st := plat.file_stamp(path)
	if !st.ok || st.size != i64(len(b)) {return false}
	got, ok := plat.file_read_all(path, context.temp_allocator)
	return ok && string(got) == string(b)
}

// The text of `d`, whole, is the content of `path`.
@(private = "file")
@(optimization_mode = "favor_size")
kept_is_text :: proc(path: string, d: ^Document) -> bool {
	st := plat.file_stamp(path)
	if !st.ok || st.size != i64(d.pt.length) {return false}
	t, ok := base.pt_collect(&d.pt, context.temp_allocator)
	return ok && !base.pt_faulted(&d.pt) && kept_is(path, t)
}

// --- the same text in two places --------------------------------------------------------

// An unsaved tab among `docs` with this file and exactly this text; with `any_file`, whatever
// its file is.
@(optimization_mode = "favor_size")
doc_twin :: proc(docs: []^Document, path: string, text: []u8, any_file := false) -> ^Document {
	for o in docs {
		if o == nil || about_tab(o) || o.pt.length != len(text) || !doc_unsaved(o) {continue}
		if !any_file && ((o.path == "") != (path == "") || (path != "" && !save_same_path(o.path, path))) {continue}
		if doc_text_equal(o, 0, text) {return o}
	}
	return nil
}

// Is this text in the Recovered folder already?
@(optimization_mode = "favor_size")
recovered_has :: proc(text: []u8) -> bool {
	dir, ok := recovered_dir(false)
	if !ok {return false}
	names, _ := plat.dir_entries(dir, context.temp_allocator)
	for n in names {
		if _, shaped := recovered_shape(n); shaped && kept_is(pjoin({dir, n}), text) {return true}
	}
	return false
}

// --- the marks ----------------------------------------------------------------------------

@(optimization_mode = "favor_size")
store_mark_of :: proc(dir: string) -> Store_Mark {
	seq, st, _ := session_txt_base(dir)
	return {filepath.base(dir), seq, st.mtime, "-"}
}

@(private = "file")
file_mark_of :: proc(path: string) -> Store_Mark {
	st := plat.file_stamp(path)
	return {filepath.base(path), u64(st.size), st.mtime, "-"}
}

// What the stores of this account say they have taken over: the main one, and the one of
// every window, a running one too. Temp-allocated.
@(optimization_mode = "favor_size")
store_marks :: proc() -> [dynamic]Store_Mark {
	out := make([dynamic]Store_Mark, 0, 4, context.temp_allocator)
	root, ok := session_root()
	if !ok {return out}
	read :: proc(out: ^[dynamic]Store_Mark, dir: string) {
		b, ok := plat.file_read_all(pjoin({dir, "session.txt"}), context.temp_allocator)
		if !ok || !strings.contains(string(b), "\nadopted ") {return}
		if session_txt_parse(string(b)).damage != .None {return} // its word is not enough to delete a store
		s := string(b)
		for line in strings.split_lines_iterator(&s) {
			if !strings.has_prefix(line, "adopted ") {continue}
			f := strings.fields(line, context.temp_allocator)
			if len(f) != 5 {continue}
			x, xok := strconv.parse_u64(f[2])
			y, yok := strconv.parse_u64(f[3])
			if xok && yok {append(out, Store_Mark{f[1], x, y, f[4]})}
		}
	}
	read(&out, root)
	wdir := pjoin({root, "windows"})
	names, _ := plat.dir_entries(wdir, context.temp_allocator)
	for n in names {read(&out, pjoin({wdir, n}))}
	return out
}

@(optimization_mode = "favor_size")
store_marked :: proc(marks: []Store_Mark, m: Store_Mark) -> (left: string, ok: bool) {
	if m.b == 0 {return} // it has no session.txt, or is gone
	for x in marks {if x.name == m.name && x.a == m.a && x.b == m.b {return x.left, true}}
	return
}

@(private = "file")
mark_line :: proc(m: Store_Mark) -> string {return fmt.tprintf("adopted %s %d %d %s\n", m.name, m.a, m.b, m.left)}

// --- what is still owed -------------------------------------------------------------------

@(optimization_mode = "favor_size")
store_owe :: proc(a: ^App, path: string, file: bool, lock: rawptr = nil, done := false, left := "-") -> ^Owed_Store {
	m := file_mark_of(path) if file else store_mark_of(path)
	m.name, m.left = strings.clone(m.name), strings.clone(left)
	append(&a.owed, Owed_Store{path = strings.clone(path), mark = m, file = file, lock = lock, done = done})
	return &a.owed[len(a.owed) - 1]
}

@(private = "file")
@(optimization_mode = "favor_size")
owed_free :: proc(s: ^Owed_Store) {
	plat.lock_drop(s.lock)
	delete(s.path)
	delete(s.mark.name)
	delete(s.mark.left)
	delete(s.gens)
}

store_owed_free :: proc(a: ^App) {
	for &s in a.owed {owed_free(&s)}
	delete(a.owed)
	a.owed = nil
}

// Before a session save: with Restore session off the next start does not open what this
// session.txt names, but it opens the Recovered folder. So the texts go there.
store_owed_begin :: proc(a: ^App) {
	if session_restores(a) || session_owns_window_store() {return}
	for s in a.owed {
		if s.done {continue}
		for g in s.gens {
			for d in a.docs {
				if d != nil && d.gen == g && doc_unsaved(d) && !recovered_holds(d) {recovered_keep(a, d)}
			}
		}
	}
}

// Every unsaved text that came from `s` is in a place that the next start opens: a backup in
// `backups` that the session.txt about to be written names, or a Recovered file. Read back
// here, because the mark in that session.txt is the end of `s`.
@(private = "file")
@(optimization_mode = "favor_size")
owed_safe :: proc(a: ^App, s: ^Owed_Store, backups: string, named: []int) -> bool {
	restores := session_restores(a) || session_owns_window_store()
	for g in s.gens {
		for d in a.docs {
			if d == nil || d.gen != g || !doc_unsaved(d) {continue}
			if recovered_holds(d) && kept_is_text(d.recovered_file, d) {continue}
			n := d.backup_slot - 1
			if !restores || !d.backup_good || d.backup_rev != d.revision {return false}
			found := false
			for x in named {if x == n {found = true}}
			if !found || !kept_is_text(fmt.tprintf("%s\\backup-%d", backups, n), d) {return false}
		}
	}
	return true
}

// The marks for the session.txt that is about to be written.
store_owed_lines :: proc(a: ^App, backups: string, named: []int, allocator := context.temp_allocator) -> string {
	if len(a.owed) == 0 {return ""}
	sb := strings.builder_make(allocator)
	for &s in a.owed {
		s.safe = s.done || owed_safe(a, &s, backups, named)
		if s.mark.b != 0 && s.safe {strings.write_string(&sb, mark_line(s.mark))}
	}
	return strings.to_string(sb)
}

// `body` is the session.txt on the disk now: whatever it says is done goes.
store_owed_settle :: proc(a: ^App, session_txt: string, body: []u8) {
	if len(a.owed) == 0 || !kept_is(session_txt, body) {return}
	// The files first: one can lie in the store of the window that wrote it.
	for files in ([]bool{true, false}) do for i := len(a.owed) - 1; i >= 0; i -= 1 {
		s := &a.owed[i]
		if s.file != files || (!s.file && store_owed_inside(a, s.path)) {continue}
		if s.mark.b == 0 && !s.safe {continue} // it has no mark that could say so
		if s.mark.b != 0 && !strings.contains(string(body), mark_line(s.mark)) {continue}
		s.done = true
		if owed_remove(s) {
			owed_free(s)
			ordered_remove(&a.owed, i)
		}
	}
}

// Is a handover file in the store `dir` still owed?
@(optimization_mode = "favor_size")
store_owed_inside :: proc(a: ^App, dir: string) -> bool {
	for s in a.owed {if s.file && filepath.dir(s.path) == dir {return true}}
	return false
}

// The window closes and has no store of its own to save in: the file that its tab came in goes
// when nobody needs it any more. Else a later start brings it back.
store_owed_no_store :: proc(a: ^App) {
	for &s in a.owed {
		if s.file && owed_safe(a, &s, "", nil) {plat.file_delete(s.path)}
	}
}

@(private = "file")
owed_remove :: proc(s: ^Owed_Store) -> bool {
	if s.file {return plat.file_delete(s.path) || !plat.file_stamp(s.path).ok}
	return store_remove(s.path, &s.lock, s.mark.left)
}

// A store whose texts are elsewhere: the backups in `left` and a handover file go to the
// Recovered folder, and then the store goes, its session.txt last: that is what its mark is
// known by. False: something could not be moved or deleted, and it stays for another time.
@(optimization_mode = "favor_size")
store_remove :: proc(dir: string, lock: ^rawptr, left := "-") -> bool {
	stay := fmt.tprintf(",%s,", left)
	bdir := pjoin({dir, "backups"})
	names, _ := plat.dir_entries(bdir, context.temp_allocator)
	rest := false
	for n in names {if strings.contains(stay, fmt.tprintf(",%s,", strings.trim_prefix(n, "backup-"))) {rest = true}}
	if rest {
		others := make([dynamic]int, context.temp_allocator)
		for n in names {
			k, ok := strconv.parse_int(strings.trim_prefix(n, "backup-"), 10)
			if ok && !strings.contains(stay, fmt.tprintf(",%d,", k)) {append(&others, k)}
		}
		if len(session_rescue_backups(dir, others[:], {})) > 0 {return false}
	}
	if _, kept := handover_rescue(dir, g_handover_rescue_age_s); kept > 0 {return false}
	names, _ = plat.dir_entries(bdir, context.temp_allocator)
	for n in names {if !plat.file_delete(pjoin({bdir, n})) {return false}}
	plat.dir_remove(bdir)
	names, _ = plat.dir_entries(dir, context.temp_allocator)
	for n in names {
		if n != "session.txt" && n != "lock" && !plat.file_delete(pjoin({dir, n})) {return false}
	}
	sp := pjoin({dir, "session.txt"})
	if !plat.file_delete(sp) && plat.file_stamp(sp).ok {return false}
	plat.lock_drop(lock^)
	lock^ = nil
	// storeclaimtest S5: a second adopter, exactly here.
	when NEWTPAD_TESTS {if g_adopt_dropped_hook != nil {g_adopt_dropped_hook(dir)}}
	plat.dir_remove_all(dir)
	return true
}

// --- a text beside its place ----------------------------------------------------------------

// A commit can fail with the old file gone and the new one still under its temporary name
// (Write_Error.Kept). For a backup that session.txt names, and for session.txt, that name is
// then the only place of the text: it gets its own name back before anything sweeps temporary
// files. A temporary name that does not say which backup it is goes to the Recovered folder.
//
// A session.txt that is damaged names nothing for sure: then each such file counts, and a new
// session.txt that is whole and still has its temporary name takes the place of the damaged one.
@(optimization_mode = "favor_size")
store_tmp_rescue :: proc(dir: string) {
	sp := pjoin({dir, "session.txt"})
	names, _ := plat.dir_entries(dir, context.temp_allocator)
	damaged := false
	for n in names {if plat.atomic_tmp_is_of(n, "session.txt") {damaged = session_txt_read(dir).damage != .None;break}}
	if ex, _ := plat.path_exists(sp); ex && damaged {
		for n in names {
			if !plat.atomic_tmp_is_of(n, "session.txt") {continue}
			b, ok := plat.file_read_all(pjoin({dir, n}), context.temp_allocator)
			if t := session_txt_parse(string(b)); !ok || t.damage != .None || !t.proven {continue}
			if session_put_aside(dir, true) {plat.file_rename_over(pjoin({dir, n}), sp)}
			break
		}
	} else if !ex {
		for n in names {
			if !plat.atomic_tmp_is_of(n, "session.txt") {continue}
			b, ok := plat.file_read_all(pjoin({dir, n}), context.temp_allocator)
			if ok && strings.has_prefix(string(b), "newtpad-session ") && strings.has_suffix(string(b), "\n") && plat.file_move(pjoin({dir, n}), sp) {break}
		}
	}
	bdir := pjoin({dir, "backups"})
	names, _ = plat.dir_entries(bdir, context.temp_allocator)
	any := false
	for n in names {if strings.has_suffix(n, ".newtpad~") {any = true}}
	if !any {return}
	named, _ := session_named_numbers(dir)
	if session_txt_read(dir).damage != .None {
		for n in names {
			if !strings.has_prefix(n, "backup-") || !strings.has_suffix(n, ".newtpad~") {continue}
			own := strings.trim_suffix(n, ".newtpad~")
			if k, isb := backup_index_of(own); !isb {
				recovered_move(pjoin({bdir, n}), 0, UNTITLED)
			} else if ex, _ := plat.path_exists(pjoin({bdir, own})); !ex {
				plat.file_move(pjoin({bdir, n}), backup_path(bdir, k))
			}
		}
		return
	}
	for n in names {
		if !strings.has_suffix(n, ".newtpad~") {continue}
		for k in named {
			own := fmt.tprintf("backup-%d", k)
			p := pjoin({bdir, own})
			if ex, _ := plat.path_exists(p); ex || !plat.atomic_tmp_is_of(n, own) {continue}
			if strings.trim_suffix(n, ".newtpad~") == own {plat.file_move(pjoin({bdir, n}), p)} else {recovered_move(pjoin({bdir, n}), k, UNTITLED)}
			break
		}
	}
}
