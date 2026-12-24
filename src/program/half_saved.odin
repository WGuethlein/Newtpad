// Layer: program -- a file that a save left as a mix of two texts, and its whole text.
//
// doc_save_into writes into the file itself. From its first byte to its last the file is
// a mix, and it stays one when the write stops there. What puts it right is the copy in
// the Recovered folder. That copy belongs to the FILE and not to a tab: the tab can be
// closed, read again or saved under another name, and the file is still damaged. So a
// record on disk names both, from before the first byte until a save of that file has
// gone through.
//
// THE COPY STAYS until one of three things: the file holds exactly the text of that save;
// a save of that file by Newtpad has gone through; the person deletes the copy
// (half_saved_delete, or by hand). Never because of a time, a length or a name: a file
// that is touched, that gets a line more or that is renamed is as damaged as before.
// recovered_release asks here before it deletes.
//
// WHAT THE FILE IS, ITS CONTENT SAYS (half_look). "Damaged, save the text over it" is said
// only when the file is still the mix, byte for byte: a good newer file can have the same
// length. For that the record has, for each piece of the write, the hash of the new bytes
// and of the ones that stood there. Anything else has "changed since", and nobody is told
// to write over it.
//
// One copy for each file, the newest whole text. The new copy and its record are on disk
// before the older ones go; of two records for one file the newer counts.
//
// The records are in `half-saved` beside the Recovered folder, each with the name of its
// copy. Every window's process writes there, so nothing is kept in memory.
package main

import fmt "src:say"
import filepath "src:pathname"
import "core:slice"
import "core:strconv"
import "core:strings"
import base "src:base"
import plat "src:platform"

HALF_SAVED_DIR :: "half-saved"

// Who has the whole text besides the copy.
Half_Tab :: enum u8 {
	None, // nobody: the next start opens the copy
	Backup, // the backup of a tab, which the session names
	Let_Go, // nobody: the person closed the tab, or read the file again
}

Half_Saved :: struct {
	name:      string, // the copy's file name, and the record's
	file:      string, // the damaged file (plat.Save_Target.real)
	was:       plat.File_Stamp, // that file: which one it is, and its length before the write
	was_hash:  u64,
	before:    Half_Before, // what it was before the write
	writing:   bool, // the write was about to begin; else it stopped, and Newtpad went on
	size:      i64, // the file when that write has gone through; -1: not known
	hash:      u64,
	text_hash: u64, // of the copy
	left_size: i64, // the file as the write left it; -1: not known
	left_hash: u64,
	copied:    plat.File_Stamp, // the copy as Newtpad wrote it
	at:        u64, // when the record was written; no two have the same
	form:      Save_Form, // the file's: the copy is the text alone
	tab:       Half_Tab,
	pieces:    []Half_Piece, // while `writing`
}

Half_Before :: enum u8 {
	Whole, // a file as any other
	Damaged,
	Changed, // damaged once, and changed since
}

// One piece of the write: the bytes from the end of the piece before it up to `end`.
Half_Piece :: struct {
	end:      i64,
	new, old: u64, // the hashes of what it writes, and of what is there (zeros after the old end)
}

Half_State :: enum u8 {
	Fine, // the write never began
	Written, // it has the whole new text
	Damaged, // the mix, as the write left it
	Changed, // something else: another program was there
	Gone, // no such file, under no name
	Unsure, // not on a drive of this computer, or it cannot be read
}

Half_Look :: struct {
	state: Half_State,
	path:  string, // where the file is now
}

@(private = "file")
@(optimization_mode = "favor_size")
half_dir :: #force_no_inline proc(create := false) -> (string, bool) {
	root, ok := session_root()
	if !ok {return "", false}
	dir := pjoin({root, HALF_SAVED_DIR})
	if create {plat.dir_create(dir)}
	return dir, dir != ""
}

@(private = "file")
@(optimization_mode = "favor_size")
half_copy_path :: proc(h: Half_Saved) -> string {
	dir, _ := recovered_dir(false)
	return pjoin({dir, h.name})
}

@(private = "file")
half_put :: proc(h: Half_Saved) -> bool {
	dir, ok := half_dir(true)
	if !ok {return false}
	stamp :: proc(s: plat.File_Stamp) -> string {
		return fmt.tprintf("%d %d %d %d %d", 1 if s.ok else 0, s.mtime, s.size, s.vol, transmute(u128)s.id)
	}
	sb := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&sb, "newtpad-half-saved 1\nat %d\nwas %s\nwas_hash %d\nbefore %d\nwriting %d\nnew %d %d %d\nleft %d %d\ncopied %s\n",
		h.at, stamp(h.was), h.was_hash, int(h.before), 1 if h.writing else 0, h.size, h.hash, h.text_hash, h.left_size, h.left_hash, stamp(h.copied))
	for p in h.pieces {fmt.sbprintf(&sb, "p %d %d %d\n", p.end, p.new, p.old)}
	fmt.sbprintf(&sb, "enc %d %d %d\ntab %d\nfile %s\n", int(h.form.enc), 1 if h.form.bom else 0, int(h.form.odd_byte) if h.form.odd else -1, int(h.tab), h.file)
	body := strings.to_string(sb)
	// Short for want of memory: a record that is not whole protects nothing. The file is
	// its last line.
	p := pjoin({dir, h.name})
	if p == "" || h.file == "" || !strings.has_suffix(body, "\n") || !strings.has_suffix(body[:len(body) - 1], h.file) {return false}
	return plat.file_write_atomic(p, transmute([]u8)body)
}

@(private = "file")
@(optimization_mode = "favor_size")
half_read :: proc(dir, name: string) -> (h: Half_Saved, ok: bool) {
	b := plat.file_read_all(pjoin({dir, name}), context.temp_allocator) or_return
	num :: proc(s: ^string) -> (v: u128) {
		f, _ := strings.split_by_byte_iterator(s, ' ')
		v, _ = strconv.parse_u128(f)
		return
	}
	len_ :: proc(s: ^string) -> i64 { // -1: not known
		if strings.has_prefix(s^, "-") {
			num(s)
			return -1
		}
		return i64(num(s))
	}
	h.size, h.left_size = -1, -1
	pieces := make([dynamic]Half_Piece, 0, 16, context.temp_allocator)
	stamp :: proc(s: ^string) -> (st: plat.File_Stamp) {
		st.ok = num(s) != 0
		st.mtime, st.size, st.vol = u64(num(s)), i64(num(s)), u64(num(s))
		st.id = transmute([16]u8)num(s)
		return
	}
	text := string(b)
	first := true
	for line in strings.split_lines_iterator(&text) {
		if first && line != "newtpad-half-saved 1" {return}
		first = false
		key, _, rest := strings.partition(line, " ")
		switch key {
		case "at":
			h.at = u64(num(&rest))
		case "was":
			h.was = stamp(&rest)
		case "was_hash":
			h.was_hash = u64(num(&rest))
		case "before":
			h.before = .Changed
			if v := int(num(&rest)); v <= int(max(Half_Before)) {h.before = Half_Before(v)}
		case "writing":
			h.writing = rest == "1"
		case "new":
			h.size = len_(&rest)
			h.hash, h.text_hash = u64(num(&rest)), u64(num(&rest))
		case "left":
			h.left_size = len_(&rest)
			h.left_hash = u64(num(&rest))
		case "p":
			append(&pieces, Half_Piece{end = i64(num(&rest)), new = u64(num(&rest)), old = u64(num(&rest))})
		case "copied":
			h.copied = stamp(&rest)
		case "enc":
			if e := int(num(&rest)); e <= int(max(base.Encoding)) {h.form.enc = base.Encoding(e)}
			h.form.bom = num(&rest) == 1
			if rest != "-1" {h.form.odd, h.form.odd_byte = true, u8(num(&rest))}
		case "tab":
			if t := int(num(&rest)); t <= int(max(Half_Tab)) {h.tab = Half_Tab(t)}
		case "file":
			h.file = rest
		}
	}
	h.name = name
	h.pieces = pieces[:]
	return h, h.file != ""
}

// Every record whose copy is there. A copy that the person removed takes its record with
// it. Nearly always the folder does not exist, and this is one refused call.
@(private = "file")
@(optimization_mode = "favor_size")
half_all :: proc() -> [dynamic]Half_Saved {
	out := make([dynamic]Half_Saved, 0, 4, context.temp_allocator)
	dir, ok := half_dir()
	if !ok {return out}
	names, _ := plat.dir_entries(dir, context.temp_allocator)
	for n in names {
		if strings.has_suffix(n, ".newtpad~") {continue}
		h := half_read(dir, n) or_continue
		if there, _ := plat.path_exists(half_copy_path(h)); !there {
			plat.file_delete(pjoin({dir, n}))
			continue
		}
		append(&out, h)
	}
	return out
}

// The \\?\ in front of a name that Windows gave is no part of what a person knows.
@(private = "file")
@(optimization_mode = "favor_size")
half_plain :: proc(p: string) -> string {
	if strings.has_prefix(p, `\\?\UNC\`) {return strings.concatenate({`\\`, p[8:]}, context.temp_allocator)}
	return p[4:] if strings.has_prefix(p, `\\?\`) else p
}

// By identity, or by name: a file with two names is one file. When another file has the
// name now, or none, the name stands for the damaged one only if that is nowhere else.
@(private = "file")
@(optimization_mode = "favor_size")
half_is_of :: proc(h: Half_Saved, path: string, st: plat.File_Stamp) -> bool {
	ids := plat.file_stamp_has_id(h.was) && plat.file_stamp_has_id(st)
	if ids && plat.file_stamp_same_file(h.was, st) {return true}
	if !save_same_path(half_plain(h.file), half_plain(path)) {return false}
	if !ids && st.ok {return true}
	_, elsewhere, _ := plat.file_by_id(h.file, h.was)
	return !elsewhere
}

// The record of the file that a save writes, before it writes. `h.name` is "" without one.
@(optimization_mode = "favor_size")
half_saved_of :: proc(t: plat.Save_Target) -> (h: Half_Saved) {
	all := half_all()
	if len(all) == 0 {return}
	st := plat.file_stamp_id(t.real)
	for o in all {if half_is_of(o, t.real, st) && o.at >= h.at {h = o}}
	return
}

// The file of the record, wherever it is now, and what it holds. Reads all of it.
half_look :: proc(h: Half_Saved) -> Half_Look {
	path := half_plain(h.file)
	if !plat.drive_is_fixed_live(path) {return {.Unsure, path}} // no waiting for a network
	st := plat.file_stamp_id(h.file)
	if !st.ok || !plat.file_stamp_same_file(st, h.was) {
		// None there, or another one: the damaged file can have a new name.
		if p, found, _ := plat.file_by_id(h.file, h.was); found {
			path = half_plain(p)
		} else if !st.ok {
			_, why := plat.file_stamp_why(h.file)
			return {.Gone if why == .Not_Found else .Unsure, path}
		}
	}
	return {half_content(h, path), path}
}

@(private = "file")
half_content :: proc(h: Half_Saved, path: string) -> Half_State {
	r, st, rok := plat.file_reader_open(path)
	if !rok {return .Unsure}
	defer plat.file_reader_close(&r)
	// One reading, for the hash of the file and, when it has the length of the new text,
	// of each piece of the write.
	pieces := h.pieces if h.writing && st.size == h.size else nil
	bufs := save_bufs_make(.UTF8)
	defer save_bufs_free(&bufs)
	all, one: base.Disk_Hash
	base.disk_hash_begin(&all)
	at := i64(0)
	mixed, old := len(pieces) > 0, false // `old`: past the break
	for i := 0; at < st.size; i += 1 {
		end := pieces[i].end if i < len(pieces) else st.size
		base.disk_hash_begin(&one)
		for at < end {
			n := plat.file_reader_read(&r, at, bufs.raw[:min(i64(len(bufs.raw)), end - at)])
			if n <= 0 {return .Unsure}
			base.disk_hash_update(&all, bufs.raw[:n])
			if mixed {base.disk_hash_update(&one, bufs.raw[:n])}
			at += i64(n)
		}
		if mixed && i < len(pieces) {
			v := base.disk_hash_end(&one)
			if !old && v != pieces[i].new {old = true}
			if old && v != pieces[i].old {mixed = false}
		}
	}
	hash := base.disk_hash_end(&all)
	if st.size == h.size && hash == h.hash || st.size == h.copied.size && hash == h.text_hash {
		// Whole, unless the disk refused to confirm it a moment ago: then this is the
		// memory of the PC, and the next start asks again.
		refused := !h.writing && st.size == h.left_size && hash == h.left_hash && half_writer(h.name) == plat.process_id()
		return .Damaged if refused else .Written
	}
	if !h.writing {return .Damaged if st.size == h.left_size && hash == h.left_hash else .Changed}
	if st.size == h.was.size && hash == h.was_hash {
		switch h.before {
		case .Whole:
			return .Fine
		case .Damaged:
			return .Damaged
		case .Changed:
		}
		return .Changed
	}
	return .Damaged if mixed else .Changed
}

// Needs the copy: what `half_look` says is not that all is well.
@(private = "file")
half_open :: proc(s: Half_State) -> bool {return s != .Fine && s != .Written}

// What stands in the file at each piece of the write, for `pieces`, and the hash of all of
// it. False: it could not be read to its end, and after a crash nobody can say "still the
// mix".
@(private = "file")
half_old :: proc(h: ^Half_Saved, pieces: []Half_Piece, buf: []u8) -> bool {
	r, st, rok := plat.file_reader_open(h.file)
	if !rok || st.size != h.was.size {return false}
	defer plat.file_reader_close(&r)
	all, one: base.Disk_Hash
	base.disk_hash_begin(&all)
	at := i64(0)
	for i := 0; i < len(pieces) || at < st.size; i += 1 {
		end := pieces[i].end if i < len(pieces) else st.size
		base.disk_hash_begin(&one)
		for at < end {
			b := buf[:min(i64(len(buf)), end - at)]
			if at < st.size {
				n := plat.file_reader_read(&r, at, b[:min(i64(len(b)), st.size - at)])
				if n <= 0 {return false}
				b = b[:n]
				base.disk_hash_update(&all, b)
			} else {
				slice.zero(b)
			}
			base.disk_hash_update(&one, b)
			at += i64(len(b))
		}
		if i < len(pieces) {pieces[i].old = base.disk_hash_end(&one)}
	}
	h.was_hash = base.disk_hash_end(&all)
	return true
}

// The copy at `copy_path` is on disk, and the write into the file comes next. `old` is
// the record that this file had: its text is older, and goes. False: no record could be
// written, and nothing may be written into the file.
@(optimization_mode = "favor_size")
half_saved_begin :: proc(old: Half_Saved, t: plat.Save_Target, copy_path: string, sum: Save_Sum, form: Save_Form, text_hash: u64, pieces: []Half_Piece, buf: []u8) -> (h: Half_Saved, ok: bool) {
	h = {
		name      = filepath.base(copy_path),
		file      = t.real,
		was       = plat.file_stamp_id(t.real),
		writing   = true,
		size      = sum.written,
		hash      = sum.hash,
		text_hash = text_hash,
		left_size = -1,
		copied    = plat.file_stamp_id(copy_path),
		at        = max(plat.file_time_now(), old.at + 1),
		form      = form,
	}
	if old.name != "" {
		s := half_look(old).state
		if half_open(s) {h.before = .Damaged if s == .Damaged else .Changed}
	}
	if half_old(&h, pieces, buf) {h.pieces = pieces}
	half_put(h) or_return
	half_saved_drop(nil, old)
	return h, true
}

// The write did not go through. `mixed`: it stopped in the middle; otherwise the file is
// as it was, and that can be a mix from before. True when the copy stays.
half_saved_stopped :: proc(h: ^Half_Saved, mixed: bool) -> bool {
	if mixed {h.before = .Damaged}
	if h.before == .Whole {
		half_saved_drop(nil, h^)
		h^ = {}
		return false
	}
	h.writing, h.pieces = false, nil
	if h.before == .Damaged {h.left_size, h.left_hash = half_file_hash(h.file)}
	half_put(h^)
	return true
}

// The length of a file and its hash; -1 when it cannot be read.
@(private = "file")
half_file_hash :: proc(path: string) -> (size: i64, hash: u64) {
	r, st, rok := plat.file_reader_open(path)
	if !rok {return -1, 0}
	defer plat.file_reader_close(&r)
	bufs := save_bufs_make(.UTF8)
	defer save_bufs_free(&bufs)
	dh: base.Disk_Hash
	base.disk_hash_begin(&dh)
	for at := i64(0); at < st.size; {
		n := plat.file_reader_read(&r, at, bufs.raw[:min(i64(len(bufs.raw)), st.size - at)])
		if n <= 0 {return -1, 0}
		base.disk_hash_update(&dh, bufs.raw[:n])
		at += i64(n)
	}
	return st.size, base.disk_hash_end(&dh)
}

// The copy and its record go. The copy only while it is what Newtpad wrote, and no tab
// has it open as its file.
@(optimization_mode = "favor_size")
half_saved_drop :: proc(a: ^App, h: Half_Saved) {
	if h.name == "" {return}
	p := half_copy_path(h)
	now := plat.file_stamp_id(p)
	if now.ok && plat.file_stamp_same(now, h.copied) && (a == nil || !recovered_in_use(a, p, now)) {plat.file_delete(p)}
	if dir, ok := half_dir(); ok {plat.file_delete(pjoin({dir, h.name}))}
}

// The record behind a tab: of the tab's own file, or, for a tab that shows the copy, of
// that copy.
@(private = "file")
half_behind :: proc(d: ^Document) -> (h: Half_Saved, ok: bool) {
	if d == nil {return}
	name := filepath.base(d.recovered_file) if d.recovered_file != "" else ""
	for o in half_all() {
		mine := half_is_of(o, d.path, d.disk_stamp) if d.path != "" else o.name == name
		if mine && o.at >= h.at {h, ok = o, true}
	}
	return
}

// ...while the copy is needed, and what the file is.
@(optimization_mode = "favor_size")
half_saved_for :: proc(d: ^Document) -> (h: Half_Saved, look: Half_Look, ok: bool) {
	h = half_behind(d) or_return
	look = half_look(h)
	return h, look, half_open(look.state)
}

// A tab lets go of the file `d.recovered_file`: is it a copy that stays? recovered_release
// asks before it deletes.
half_saved_holds :: proc(recovered_file: string, tab: Half_Tab) -> bool {
	name := filepath.base(recovered_file)
	dir, ok := half_dir()
	if !ok {return false}
	p := pjoin({dir, name})
	if there, _ := plat.path_exists(p); !there {return false}
	h, rok := half_read(dir, name)
	if !rok {return true} // there, and it cannot be read now: nothing is deleted on a guess
	if !half_open(half_look(h).state) {
		plat.file_delete(p)
		return false
	}
	if h.tab != tab {
		h.tab = tab
		half_put(h)
	}
	return true
}

// The person closes the tab, or reads its file again: whatever backup had the whole text
// goes with it.
@(optimization_mode = "favor_size")
half_saved_let_go :: proc(d: ^Document) {
	if h, ok := half_behind(d); ok && h.tab == .Backup {
		h := h
		h.tab = .Let_Go
		half_put(h)
	}
}

// A newer whole text of the tab `d` is in the Recovered folder now, in `p`: the record of
// its damaged file names that one, and the older copy goes.
half_saved_move :: proc(d: ^Document, p: string) -> bool {
	old, _, ok := half_saved_for(d)
	if !ok {return false}
	h := old
	h.name, h.copied, h.tab = filepath.base(p), plat.file_stamp_id(p), .None
	h.at, h.form = max(plat.file_time_now(), old.at + 1), save_form(d)
	// The text that the file has to hold is this one. Its bytes in the file were not made.
	h.size, h.hash = -1, 0
	_, h.text_hash = half_file_hash(p)
	if !half_put(h) {return false}
	half_saved_drop(nil, old)
	return true
}

// --- the next start ----------------------------------------------------------------------

// A damaged file, as a start finds it.
Half_Start :: struct {
	h:      Half_Saved,
	look:   Half_Look,
	opened: bool, // recovered_open made a tab of the copy
	large:  bool, // ...and never does, because of its size
	in_tab: bool, // the session gave the text back in the file's own tab
}

// Look at every record, once, after the session is restored and before the Recovered
// folder is opened. A file with the whole new text needs no copy. A write that never began
// left an ordinary Recovered text. `busy`: copies of windows that are still running.
half_saved_starts :: proc(a: ^App) -> (list: [dynamic]Half_Start, busy: [dynamic]string) {
	list = make([dynamic]Half_Start, 0, 4, context.temp_allocator)
	busy = make([dynamic]string, 0, 4, context.temp_allocator)
	all := half_all()
	next: for h in all {
		if pid := half_writer(h.name); pid != plat.process_id() && plat.process_alive(pid) {
			append(&busy, h.name)
			continue
		}
		for o in all {
			if o.name != h.name && o.at > h.at && half_is_of(o, h.file, h.was) {
				half_saved_drop(a, h)
				continue next
			}
		}
		look := half_look(h)
		switch look.state {
		case .Written:
			half_saved_drop(a, h)
		case .Fine:
			if dir, ok := half_dir(); ok {plat.file_delete(pjoin({dir, h.name}))}
		case .Damaged, .Changed, .Gone, .Unsure:
			e := Half_Start{h = h, look = look, large = h.copied.size > i64(backup_max)}
			if h.tab == .Backup {
				for d in a.docs {
					if d != nil && d.path != "" && d.modified && half_is_of(h, d.path, plat.file_stamp_id(d.path)) {e.in_tab = true}
				}
			}
			append(&list, e)
		}
	}
	return
}

// The process that wrote a copy, from its name: "<date> <time> <n>-<pid><kkk> <name>.txt".
@(private = "file")
@(optimization_mode = "favor_size")
half_writer :: proc(name: string) -> u32 {
	parts := strings.split_n(name, " ", 4, context.temp_allocator)
	if len(parts) < 4 {return 0}
	_, _, num := strings.partition(parts[2], "-")
	v, _ := strconv.parse_u64(num)
	return u32(v / 1000)
}

HALF_OPEN_LABEL :: "Open the copy"
HALF_DELETE_LABEL :: "Delete the copy…"

// One card for each: where the text is can be another place for every one of them. The
// card is about the record, not about a tab: its number is `at` (half_saved_press).
@(optimization_mode = "favor_size")
half_saved_say :: proc(a: ^App, list: []Half_Start) {
	for e in list {
		acts := []Notice_Action{{HALF_OPEN_LABEL, .None, ""}, {HALF_DELETE_LABEL, .None, ""}}
		if e.opened || e.in_tab {acts = acts[1:]}
		notice_error(a, half_saved_text(e), .File_Damaged, acts, e.h.at)
	}
}

// Short enough for the three lines of a card, with a name of ordinary length.
half_saved_text :: proc(e: Half_Start) -> string {
	name := save_error_name(e.look.path)
	if e.look.state == .Damaged {
		where_ := "The whole text is in the Recovered folder."
		if e.large {where_ = "The whole text is in the Recovered folder. It is too large to open by itself."}
		if e.opened {where_ = "The “Recovered” tab has the whole text: save it over the file."}
		if e.in_tab {where_ = "Its tab has the whole text: save it to repair the file."}
		return fmt.tprintf("%s is damaged: its last save stopped in the middle. %s", name, where_)
	}
	now := "the file has changed since"
	if e.look.state == .Gone {now = "the file is not there any more"}
	if e.look.state == .Unsure {now = "the file may be damaged"}
	where_ := "in the Recovered folder"
	if e.opened {where_ = "in the “Recovered” tab"}
	if e.in_tab {where_ = "in its tab"}
	return fmt.tprintf("A save of %s stopped in the middle, and %s. The text of that save is %s.", name, now, where_)
}

// A file that is opened while it is damaged says so: the person can have closed its tab a
// minute ago. The same after that close, and after its text was read again: the card has
// the way back, and the way to be rid of the copy.
@(optimization_mode = "favor_size")
half_saved_open_say :: proc(a: ^App, d: ^Document) {
	if h, look, ok := half_saved_for(d); ok {half_saved_say(a, {{h = h, look = look, large = h.copied.size > i64(backup_max)}})}
}

// A button of such a card. `at`: which record.
half_saved_press :: proc(a: ^App, at: u64, label: string) {
	for h in half_all() {
		if h.at != at {continue}
		if label == HALF_DELETE_LABEL {
			question_ask(a, Question{kind = .Delete_Copy, target = h.name})
		} else {
			half_open_copy(a, h)
		}
		return
	}
	app_note(a, "This copy is not there any more.")
}

// The copy in a tab, beside the file: as a start opens it, or as a file when it is too
// large for that.
@(private = "file")
half_open_copy :: proc(a: ^App, h: Half_Saved) {
	p := half_copy_path(h)
	for d, i in a.docs {
		if d != nil && d.recovered_file != "" && save_same_path(d.recovered_file, p) {
			app_activate(a, i)
			return
		}
	}
	if h.copied.size > i64(backup_max) {
		app_open_path(a, p)
		return
	}
	name, _ := recovered_shape(h.name)
	slot, ok := recovered_tab_add(a, p, name, plat.file_stamp_id(p), h.form)
	if !ok {
		app_error(a, fmt.tprintf("Could not open the copy of %s.", save_error_name(half_plain(h.file))))
		return
	}
	h := h
	h.tab = .None // the next start opens it again, as long as nobody lets go of it
	half_put(h)
	app_activate(a, slot)
}

// The person does not want the copy `name` (Question_Kind.Delete_Copy). A tab that shows it
// keeps its text, and is an unsaved tab as any other.
half_saved_delete :: proc(a: ^App, name: string) {
	for d in a.docs {
		if d == nil || d.recovered_file == "" || filepath.base(d.recovered_file) != name {continue}
		delete(d.recovered_file)
		d.recovered_file, d.recovered_stamp = "", {}
	}
	if dir, ok := recovered_dir(false); ok {plat.file_delete(pjoin({dir, name}))}
	if dir, ok := half_dir(); ok {plat.file_delete(pjoin({dir, name}))}
}
