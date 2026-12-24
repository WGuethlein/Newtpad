// Layer: program -- the crash journal.
//
// When Newtpad crashes, the filter (platform/crash.odin) calls emergency_write,
// which writes every tab session_save would write -- the same fields, and the
// text of every tab that needs a backup -- into ONE file, <store>\emergency.bin,
// through a handle opened while the process was healthy. The next start of
// that store converts the journal into the normal store (emergency_adopt):
// backups plus a session.txt written by the same line encoder session_save
// uses, and restore then runs as usual.
//
// WHY A JOURNAL AND NOT session_save. The crash filter runs in a broken process:
// the faulting thread may hold the log lock, another thread may hold the heap
// lock, the temp arena may be the thing that broke. session_save allocates
// everywhere, opens paths (kernel32 allocates to convert them) and was measured
// waiting for the heap. emergency_write takes no lock, allocates
// nothing, formats nothing and opens nothing: everything it uses is prepared by
// emergency_prepare (the handle, a 256 KB write buffer and a walk stack in BSS),
// and it reads the documents as plain memory.
//
// FILE FORMAT (little-endian, fixed-width):
//   header  Emerg_Header
//   records Emerg_Rec, then nbook i64 bookmarks, the path bytes, the text bytes,
//           then the record's u64 FNV-1a hash (over the record from its magic)
//   trailer Emerg_Trailer: magic, record count, the byte count before it, the
//           hash of all those bytes, and the journal's id
// The trailer is written LAST, so a journal cut short (the filter faulted
// again, the disk filled, the process was killed) has none and is never
// adopted: the last autosave stands.
package main

import "base:intrinsics"
import fmt "src:say"
import filepath "src:pathname"
import "core:strings"
import "core:time"
import base "src:base"
import plat "src:platform"

EMERG_FILE :: "emergency.bin"

@(private = "file")
EMERG_MAGIC :: u64(0x31_4E_52_4A_54_57_45_4E) // "NEWTJRN1"
@(private = "file")
EMERG_TRAIL_MAGIC :: u64(0x31_44_4E_45_4E_52_4A_45) // "EJRNEND1"
@(private = "file")
EMERG_REC_MAGIC :: u32(0x31_43_45_52) // "REC1"
@(private = "file")
EMERG_VERSION :: u32(1)

// Record flags.
EMERG_TEXT :: u32(1) // the text follows
EMERG_UNAVAILABLE :: u32(2) // the text was needed and could not be read: the last autosave stands
EMERG_BACKUP_GOOD :: u32(4) // the tab's backup file holds an older text of this tab
EMERG_CLEAN :: u32(8) // the tab needs no backup: its own backup file, if any, is stale
// An unedited Recovered tab: the record's path is its file in the Recovered
// folder, not the tab's. The adoption drops it while that file still holds the
// text (the next start reopens it), and keeps it as an untitled text if not.
EMERG_RECOVERED :: u32(16)

Emerg_Header :: struct #packed {
	magic:       u64,
	version:     u32,
	pid:         u32,
	id:          u64, // this journal's own sequence: newer than `base_seq`
	base_seq:    u64, // the session.txt this process last committed or found
	base_size:   i64,
	base_mtime:  u64,
	base_exists: u32,
	active:      i32, // the active tab's index among the records
	when_:       u64, // the system time of the crash (FILETIME), for Recovered names
}

Emerg_Rec :: struct #packed {
	magic:       u32,
	flags:       u32,
	cursor:      i64,
	anchor:      i64,
	top:         i64,
	wrap:        i32,
	enc:         i32,
	eol:         i32,
	md_mode:     i32,
	header_mode: i32,
	bom:         u8,
	table:       u8,
	_pad:        [2]u8,
	backup:      i64, // the tab's own backup number, -1 for none yet
	mtime:       u64,
	size:        i64,
	nbook:       u32,
	path_len:    u32,
	text_len:    i64,
}

Emerg_Trailer :: struct #packed {
	magic: u64,
	count: u32,
	_pad:  u32,
	total: u64, // bytes before the trailer
	hash:  u64, // FNV-1a over those bytes
	id:    u64,
}

// The walk's explicit stack. A treap's depth is about 2.5 ln(pieces): 128 is
// past any real document; a deeper (or torn) tree marks the tab unavailable.
@(private = "file")
EMERG_STACK :: 128
@(private = "file")
EMERG_BUF :: 256 * 1024

// Prepared state. The buffer and the stack are BSS: zero-filled, not in the exe.
@(private = "file")
g_emerg: struct {
	h:      rawptr, // the journal's handle, or nil
	app:    ^App,
	n:      int, // bytes in buf
	total:  u64, // bytes written so far (flushed + buffered)
	hash:   u64, // FNV-1a over every byte so far
	rhash:  u64, // ...over the current record
	failed: bool, // a write failed: the trailer is not written
	last:   u64, // the last id this process used
	cell:   ^Cell_Out, // while a text is written: the open cell in it
}
@(private = "file")
g_emerg_buf: [EMERG_BUF]u8
@(private = "file")
g_emerg_stack: [EMERG_STACK]^base.Node

FNV_OFFSET :: u64(0xcbf29ce484222325)
FNV_PRIME :: u64(0x100000001b3)

fnv1a :: proc "contextless" (h: u64, b: []u8) -> u64 {
	x := h
	for c in b {x = (x ~ u64(c)) * FNV_PRIME}
	return x
}

// Open (or reopen) the journal of the store this process uses now, for `a`.
// Called by diag_bind_app, so after the start's adoption (which reads and cuts
// the old journal) and again whenever the store changes. A journal that is not
// empty here was not adopted (its adoption failed): it is kept beside, as
// emergency-kept-<k>.bin, never cut, and the next start adopts it.
emergency_prepare :: proc(a: ^App) {
	emergency_close()
	dir, ok := session_dir()
	if !ok {return}
	_ = session_store() // the store state the journal's base comes from is this store's
	p := pjoin_e(dir, EMERG_FILE)
	st := plat.file_stamp(p)
	if st.ok && st.size > 0 && !emerg_was_adopted(dir, p, st) {
		for k in 1 ..< 1000 {
			kp := pjoin_e(dir, fmt.tprintf("emergency-kept-%d.bin", k))
			if ex, _ := plat.path_exists(kp); ex {continue}
			if !plat.file_move(p, kp) {
				// Neither cut nor kept: no crash save this run. The old journal
				// stays whole for the next start; this run says so in the log.
				base.log_warn("emergency: an old crash journal could not be kept aside; this run has no crash save")
				return
			}
			break
		}
	}
	// journal_open cuts what is there: a journal kept above has moved, and one
	// that was adopted already (its cut failed then) is cut now.
	h, hok := plat.journal_open(p)
	if !hok {
		base.log_warn("emergency: the crash journal could not be opened; this run has no crash save")
		return
	}
	g_emerg.h = h
	g_emerg.app = a
}

// Journals this process adopted whose cut then failed (another program held
// the file): their stamps, so emergency_prepare cuts them instead of keeping
// them aside, which made the next start recover every text again and show a
// crash note after a normal exit. Heap, process lifetime; a few.
@(private = "file")
Emerg_Adopted :: struct {
	path:  string,
	stamp: plat.File_Stamp,
}
@(private = "file")
g_emerg_adopted: [dynamic]Emerg_Adopted

// Whether the journal at `p` is one this store already converted: adopted by
// this process (and not changed since), or named by session.txt's seq (a start
// converted it and stopped before the cut).
@(private = "file")
emerg_was_adopted :: proc(dir, p: string, st: plat.File_Stamp) -> bool {
	for x in g_emerg_adopted {
		if x.path == p && x.stamp.size == st.size && x.stamp.mtime == st.mtime {return true}
	}
	raw, ok := plat.file_read_all(p, context.temp_allocator)
	if !ok {return false}
	j, jok := emergency_parse(raw)
	if !jok {return false}
	seq, _, exists := session_txt_base(dir)
	return exists && seq == j.hdr.id
}

// Cut (or, for a kept one, delete) a journal that has been adopted. On failure
// the stamp is remembered for emergency_prepare, and the log says so.
@(private = "file")
@(optimization_mode = "favor_size")
emerg_done :: proc(path: string, kept: bool) {
	ok := plat.file_delete(path) if kept else plat.file_truncate(path)
	if ok {return}
	base.log_warn("emergency: an adopted crash journal could not be cut (another program holds it); it is cut when this window opens its own")
	append(&g_emerg_adopted, Emerg_Adopted{strings.clone(path), plat.file_stamp(path)})
}

when NEWTPAD_TESTS {
	// A later process knows only session.txt's seq: forget what this one adopted.
	emergency_forget_adopted_for_test :: proc() {clear(&g_emerg_adopted)}
}

// Close the journal's handle (a torn-off window's store, released at its exit).
emergency_close :: proc() {
	if g_emerg.h != nil {plat.journal_close(g_emerg.h)}
	g_emerg.h = nil
	g_emerg.app = nil
}

@(private = "file")
@(optimization_mode = "favor_size")
pjoin_e :: #force_no_inline proc(a, b: string) -> string {
	s, _ := filepath.join({a, b}, context.temp_allocator)
	return s
}

// --- the writer: no allocation, no lock, no fmt ----------------------------------

@(private = "file")
@(optimization_mode = "favor_size")
emerg_flush :: proc "contextless" () {
	if g_emerg.n == 0 || g_emerg.failed {g_emerg.n = 0;return}
	if !plat.journal_write(g_emerg.h, g_emerg_buf[:g_emerg.n]) {g_emerg.failed = true}
	g_emerg.n = 0
}

@(private = "file")
@(optimization_mode = "favor_size")
emerg_put :: proc "contextless" (b: []u8) {
	g_emerg.hash = fnv1a(g_emerg.hash, b)
	g_emerg.rhash = fnv1a(g_emerg.rhash, b)
	g_emerg.total += u64(len(b))
	off := 0
	for off < len(b) {
		if g_emerg.n == len(g_emerg_buf) {emerg_flush()}
		k := min(len(b) - off, len(g_emerg_buf) - g_emerg.n)
		intrinsics_copy(g_emerg_buf[g_emerg.n:], b[off:off + k])
		g_emerg.n += k
		off += k
	}
}

@(private = "file")
intrinsics_copy :: proc "contextless" (dst, src: []u8) {
	for i in 0 ..< len(src) {dst[i] = src[i]}
}

@(private = "file")
emerg_put_val :: proc "contextless" (p: rawptr, size: int) {
	emerg_put(([^]u8)(p)[:size])
}

// The bytes of the text from `pos` on, without the ones that the open cell replaces, and
// with what it writes (g_emerg.cell; cell_out.odin).
@(private = "file")
emerg_put_text :: proc "contextless" (b: []u8, pos: int) #no_bounds_check {
	o := g_emerg.cell
	if o == nil {
		emerg_put(b)
		return
	}
	k := clamp(o.at - pos, 0, len(b))
	emerg_put(b[:k])
	if o.at >= pos && o.at < pos + len(b) {emerg_put(o.text[:])}
	emerg_put(b[max(k, clamp(o.at + o.n - pos, 0, len(b))):])
}

// Walk `pt`'s pieces in order. With `emit`, write their bytes; without, only
// check them. False if the tree cannot be read as a whole: a piece out of its
// chunk or its source, a source that is a file (its reads take a cache and a
// lock), a tree deeper than the stack, or bytes that do not add up to length.
@(private = "file")
@(optimization_mode = "favor_size")
emerg_walk :: proc "contextless" (pt: ^base.Piece_Table, root: ^base.Node, length: int, emit: bool) -> bool #no_bounds_check {
	if length < 0 {return false}
	if root == nil {return length == 0}
	nchunks := len(pt.add_chunks)
	chunks := raw_data(pt.add_chunks)
	src_mem := pt.src.read == nil
	total := 0
	visits := 0
	sp := 0
	n := root
	for {
		for n != nil {
			if sp >= EMERG_STACK {return false}
			g_emerg_stack[sp] = n
			sp += 1
			n = n.left
		}
		if sp == 0 {break}
		sp -= 1
		n = g_emerg_stack[sp]
		visits += 1
		if visits > length + 4096 {return false} // a cycle in a torn tree
		pc := n.piece
		if pc.len < 0 || pc.start < 0 {return false}
		bytes: []u8
		if pc.from_add {
			if pc.chunk < 0 || int(pc.chunk) >= nchunks {return false}
			ch := chunks[pc.chunk]
			if pc.start + pc.len > len(ch) {return false}
			bytes = ch[pc.start:pc.start + pc.len]
		} else {
			if !src_mem {return false}
			if pc.start + pc.len > pt.src.len || pc.start + pc.len > len(pt.src.bytes) {return false}
			bytes = pt.src.bytes[pc.start:pc.start + pc.len]
		}
		total += pc.len
		if total > length {return false}
		if emit {emerg_put_text(bytes, total - pc.len)}
		n = n.right
	}
	return total == length
}

// Write the journal for `a`. Called by the crash filter (diag_on_fatal) on the
// faulting thread, with the main thread stopped when it is not this one; also
// by emergencyencodetest in-process. True when the trailer is on disk.
emergency_write :: proc(a: ^App) -> bool #no_bounds_check {
	if g_emerg.h == nil || a == nil {return false}
	if !plat.journal_rewind(g_emerg.h) {return false}
	g_emerg.n, g_emerg.total, g_emerg.hash, g_emerg.failed = 0, 0, FNV_OFFSET, false

	seq, stamp, exists := session_store_base()
	now := plat.file_time_now()
	id := max(now, seq + 1, g_emerg.last + 1)
	g_emerg.last = id
	hdr := Emerg_Header {
		magic       = EMERG_MAGIC,
		version     = EMERG_VERSION,
		pid         = plat.process_id(),
		id          = id,
		base_seq    = seq,
		base_size   = stamp.size,
		base_mtime  = stamp.mtime,
		base_exists = 1 if exists else 0,
		active      = 0,
		when_       = now,
	}
	// The records, in session_save's order and by its rules. The header names
	// the active tab's index among them, so a first pass over the tabs (no text
	// read) finds it.
	ti := 0
	docs := raw_data(a.docs)
	ndocs := len(a.docs)
	for slot in 0 ..< ndocs {
		d := docs[slot]
		if !emerg_keeps(d, ti) {continue}
		if slot == a.active {hdr.active = i32(ti)}
		ti += 1
	}
	emerg_put_val(&hdr, size_of(hdr))

	count: u32 = 0
	ti = 0
	for slot in 0 ..< ndocs {
		d := docs[slot]
		if !emerg_keeps(d, ti) {continue}
		emerg_record(d)
		count += 1
		ti += 1
	}

	// The trailer, last.
	tr := Emerg_Trailer {
		magic = EMERG_TRAIL_MAGIC,
		count = count,
		total = g_emerg.total,
		hash  = g_emerg.hash,
		id    = id,
	}
	emerg_put_val(&tr, size_of(tr))
	emerg_flush()
	if g_emerg.failed {return false}
	return plat.journal_finish(g_emerg.h)
}

// Whether session_save would write a line for `d` at line index `ti` (its
// skip rules). An unedited Recovered tab is written too: session_save skips it
// only while its file exists, and the filter opens no path to ask, so the
// adoption asks instead (EMERG_RECOVERED). Its file may be gone: another
// program, or the user from the note's "Open folder", deleted it.
@(private = "file")
@(optimization_mode = "favor_size")
emerg_keeps :: proc "contextless" (d: ^Document, ti: int) -> bool {
	if d == nil || about_tab(d) {return false}
	if d.path == "" && !d.modified && d.pt.length == 0 {return false}
	needs := doc_unsaved(d) || cell_out(d) != nil || (d.path == "" && d.pt.length > 0)
	if ti >= MAX_SESSION_TABS && !needs {return false}
	return true
}

@(private = "file")
emerg_record :: proc(d: ^Document) #no_bounds_check {
	cell := cell_out(d)
	needs := doc_unsaved(d) || cell != nil || (d.path == "" && d.pt.length > 0)
	// THE RULE: the journal's text for a tab is never worse than its named
	// autosave, and never nothing when a text exists. In the middle of a command
	// (between the halves of a replace, between the edits of Replace All or a
	// column edit, inside an undo) the live tree is a state no person made: the
	// journal writes the state BEFORE the command, the undo snapshot it took. With none, the last autosave stands when there
	// is one; with no autosave either, the live tree, which is consistent and
	// better than nothing.
	root, length := d.pt.root, d.pt.length
	usable := true
	if intrinsics.atomic_load(&d.editing) != 0 || d.batch {
		if intrinsics.atomic_load(&d.pre_ok) {
			root, length = d.pre_root, d.pre_len
		} else if d.backup_good && d.backup_slot > 0 {
			usable = false
		}
	}
	want_text := needs && length <= BACKUP_MAX
	text_ok := want_text && usable && emerg_walk(&d.pt, root, length, false)
	if needs && usable && !text_ok && root == d.pt.root && intrinsics.atomic_load(&d.pre_ok) {
		// The live tree is not whole: a crash inside a pure insert or delete (one
		// step, so `editing` is 0). The state before this edit is. pre_ok is cleared at the end of every edit and press, so this is
		// never an older command's state.
		root, length = d.pre_root, d.pre_len
		want_text = length <= BACKUP_MAX
		text_ok = want_text && emerg_walk(&d.pt, root, length, false)
	}
	if !text_ok || root != d.pt.root {cell = nil} // it fits the text as it is now
	text_len := length + (len(cell.text) - cell.n if cell != nil else 0)
	mtime, size := session_stamp_of(d)
	r := Emerg_Rec {
		magic       = EMERG_REC_MAGIC,
		cursor      = i64(d.cursor),
		anchor      = i64(d.anchor),
		top         = i64(d.top),
		wrap        = 2 if d.field_wrap else (1 if d.wrap else 0),
		enc         = i32(d.enc),
		eol         = i32(d.eol),
		md_mode     = i32(doc_md_stored(d)),
		header_mode = i32(d.table_header_mode),
		bom         = 1 if d.had_bom else 0,
		table       = 1 if d.table else 0,
		backup      = i64(d.backup_slot - 1) if d.backup_slot > 0 else -1,
		mtime       = mtime,
		size        = size,
		nbook       = u32(min(len(d.bookmarks), SESSION_BOOKMARKS_MAX)),
		path_len    = u32(len(d.path)),
		text_len    = i64(text_len) if text_ok else 0,
	}
	rec_path := d.path
	if emerg_recovered_unedited(d) {
		r.flags |= EMERG_RECOVERED
		rec_path = d.recovered_file
		r.path_len = u32(len(rec_path))
	}
	if text_ok {r.flags |= EMERG_TEXT} else if want_text {r.flags |= EMERG_UNAVAILABLE}
	// Only a tab that needs a backup may name one, as in session_save: a tab saved
	// after its last autosave would otherwise come back dirty with that older
	// text, under the file's current stamp.
	if want_text && d.backup_good && d.backup_slot > 0 {r.flags |= EMERG_BACKUP_GOOD}
	if !needs {r.flags |= EMERG_CLEAN}
	g_emerg.rhash = FNV_OFFSET
	emerg_put_val(&r, size_of(r))
	bms := raw_data(d.bookmarks)
	for i in 0 ..< int(r.nbook) {
		v := i64(bms[i])
		emerg_put_val(&v, 8)
	}
	emerg_put(transmute([]u8)rec_path)
	if text_ok {
		// The second walk writes; the first proved the tree whole. The main
		// thread is stopped (or is this thread), so nothing changed between.
		g_emerg.cell = cell
		if !emerg_walk(&d.pt, root, length, true) {g_emerg.failed = true}
		g_emerg.cell = nil
		if cell != nil && cell.at == length {emerg_put(cell.text[:])} // a new row at the end
	}
	h := g_emerg.rhash
	emerg_put_val(&h, 8)
}

// session_save's test for a Recovered tab its file still holds.
@(private = "file")
emerg_recovered_unedited :: proc "contextless" (d: ^Document) -> bool {
	return d.recovered_file != "" && d.path == "" && d.revision == d.recovered_rev
}

// --- reading a journal --------------------------------------------------------

Emerg_Record :: struct {
	rec:       Emerg_Rec,
	bookmarks: []int,
	path:      string,
	text:      []u8,
}

Emerg_Journal :: struct {
	hdr:     Emerg_Header,
	records: [dynamic]Emerg_Record,
}

@(private = "file")
@(optimization_mode = "favor_size")
emerg_read_val :: proc(b: []u8, off: ^int, p: rawptr, size: int) -> bool {
	if off^ < 0 || off^ + size > len(b) {return false}
	dst := ([^]u8)(p)[:size]
	copy(dst, b[off^:off^ + size])
	off^ += size
	return true
}

// Parse a journal's bytes. False for anything that is not a whole journal: no
// trailer, a byte count or a hash that does not match, a record whose own hash
// does not, or a field out of range. Slices point into `b`.
@(optimization_mode = "favor_size")
emergency_parse :: proc(b: []u8, allocator := context.temp_allocator) -> (j: Emerg_Journal, ok: bool) {
	if len(b) < size_of(Emerg_Header) + size_of(Emerg_Trailer) {return}
	tr: Emerg_Trailer
	toff := len(b) - size_of(Emerg_Trailer)
	o := toff
	emerg_read_val(b, &o, &tr, size_of(tr))
	if tr.magic != EMERG_TRAIL_MAGIC || tr.total != u64(toff) {return}
	if fnv1a(FNV_OFFSET, b[:toff]) != tr.hash {return}
	off := 0
	emerg_read_val(b, &off, &j.hdr, size_of(j.hdr))
	if j.hdr.magic != EMERG_MAGIC || j.hdr.version != EMERG_VERSION || j.hdr.id != tr.id {return}
	j.records = make([dynamic]Emerg_Record, 0, int(tr.count), allocator)
	for _ in 0 ..< tr.count {
		start := off
		er: Emerg_Record
		if !emerg_read_val(b, &off, &er.rec, size_of(er.rec)) || er.rec.magic != EMERG_REC_MAGIC {return}
		if er.rec.nbook > SESSION_BOOKMARKS_MAX || er.rec.text_len < 0 || er.rec.text_len > BACKUP_MAX {return}
		bm := make([]int, int(er.rec.nbook), allocator)
		for i in 0 ..< len(bm) {
			v: i64
			if !emerg_read_val(b, &off, &v, 8) {return}
			bm[i] = int(v)
		}
		er.bookmarks = bm
		pl := int(er.rec.path_len)
		if off + pl > toff {return}
		er.path = string(b[off:off + pl])
		off += pl
		tl := int(er.rec.text_len)
		if off + tl > toff {return}
		er.text = b[off:off + tl]
		off += tl
		rh: u64
		end := off
		if !emerg_read_val(b, &off, &rh, 8) {return}
		if fnv1a(FNV_OFFSET, b[start:end]) != rh {return}
		append(&j.records, er)
	}
	if off != toff {return}
	return j, true
}

// --- adoption at the next start ------------------------------------------------

EMERG_READ_TRIES :: 10

Emerg_Outcome :: enum {
	None, // no journal, or an empty one
	Adopted, // converted into this store's backups and session.txt
	Already, // a start had converted it and stopped before cutting it
	Stale, // the store's session.txt moved on: the texts went to the Recovered folder
	Bad, // not a whole journal: moved aside as emergency-bad-<n>.bin; the last autosave stands
	Failed, // could not be converted now: kept for the next start
}

Emerg_Adopt :: struct {
	outcome:     Emerg_Outcome,
	texts:       int, // texts recovered (into backups, or the Recovered folder)
	unavailable: int, // tabs whose last changes could not be saved at the crash
	first_unavailable: string, // the name of one, for the note (temp)
	lost:        int, // ...of those, tabs with no autosave either: the changes are not recovered
	first_lost:  string, // the name of one (temp)
}

// Adopt the journals of the store `dir`: emergency.bin and any
// emergency-kept-<k>.bin. Runs before that store's restore (session_start_restore
// for the store this process takes; session_adopt_orphans for a dead window's).
// The result is the most telling outcome of them; `keep` says something could
// not be done and the store must not be removed.
//
// `to_recovered`: send every text to the Recovered folder instead of the
// store. A start with Restore session off reserves the store's backups for the
// whole run, so a text converted into one was kept but never shown, under a
// note that said it was recovered. The Recovered folder is
// reopened whatever the setting.
@(optimization_mode = "favor_size")
emergency_adopt :: proc(dir: string, to_recovered := false) -> (r: Emerg_Adopt, keep: bool) {
	names, _ := plat.dir_entries(dir, context.temp_allocator)
	files := make([dynamic]string, 0, 2, context.temp_allocator)
	append(&files, EMERG_FILE)
	for n in names {
		if strings.has_prefix(n, "emergency-kept-") && strings.has_suffix(n, ".bin") {append(&files, n)}
	}
	for f in files {
		one := emergency_adopt_file(dir, pjoin_e(dir, f), f != EMERG_FILE, to_recovered)
		if one.outcome == .Failed {keep = true}
		emergency_merge(&r, one)
	}
	return
}

// Fold one store's outcome into a start's (the main store and each orphan).
emergency_merge :: proc(into: ^Emerg_Adopt, one: Emerg_Adopt) {
	if one.outcome != .None && (into.outcome == .None || into.outcome == .Already || one.outcome == .Failed || one.outcome == .Bad) {into.outcome = one.outcome}
	into.texts += one.texts
	into.unavailable += one.unavailable
	if into.first_unavailable == "" {into.first_unavailable = one.first_unavailable}
	into.lost += one.lost
	if into.first_lost == "" {into.first_lost = one.first_lost}
}

@(private = "file")
emergency_adopt_file :: proc(dir, path: string, kept, to_recovered: bool) -> (r: Emerg_Adopt) {
	raw, ok := plat.file_read_all(path, context.temp_allocator)
	for n := 0; !ok && n < EMERG_READ_TRIES; n += 1 {
		if ex, _ := plat.path_exists(path); !ex {return} // no crash
		time.sleep(30 * time.Millisecond) // a scanner has it, mostly for a moment
		raw, ok = plat.file_read_all(path, context.temp_allocator)
	}
	if !ok {
		// It is there and cannot be read: the newest text of that window may be in it alone. So
		// its store waits, whole, for the next start.
		r.outcome = .Failed
		return
	}
	if len(raw) == 0 { // one that was cut
		if kept {plat.file_delete(path)}
		return
	}
	j, jok := emergency_parse(raw)
	if !jok {
		r.outcome = .Bad
		emerg_set_aside(dir, path)
		return
	}
	// An unedited Recovered tab whose file still holds its text: no record, as
	// session_save writes no line for it (the next start reopens the file).
	// Gone or changed: an untitled text like any other.
	drop := make([]bool, len(j.records), context.temp_allocator)
	active := int(j.hdr.active)
	for &er, i in j.records {
		if er.rec.flags & EMERG_RECOVERED == 0 {continue}
		if er.rec.flags & EMERG_TEXT != 0 {
			cur, cok := plat.file_read_all(er.path, context.temp_allocator)
			if cok && string(cur) == string(er.text) {
				drop[i] = true
				if i == int(j.hdr.active) {active = 0} else if i < int(j.hdr.active) {active -= 1}
			}
		}
		er.path = ""
	}
	for &er, i in j.records {
		if drop[i] {continue}
		if er.rec.flags & EMERG_UNAVAILABLE != 0 {
			name := filepath.base(er.path) if er.path != "" else UNTITLED
			if er.rec.flags & EMERG_BACKUP_GOOD != 0 {
				r.unavailable += 1
				if r.first_unavailable == "" {r.first_unavailable = name}
			} else {
				// No autosave to fall back on: the note must not claim one.
				r.lost += 1
				if r.first_lost == "" {r.first_lost = name}
			}
		}
		if er.rec.flags & EMERG_TEXT != 0 {r.texts += 1}
	}
	sp := pjoin_e(dir, "session.txt")
	cur_seq, cur_stamp, cur_exists := session_txt_base(dir)
	if cur_exists && cur_seq == j.hdr.id {
		// Converted by a start that stopped before it cut the journal.
		r.outcome = .Already
		r.texts, r.unavailable, r.lost = 0, 0, 0
		emerg_done(path, kept)
		return
	}
	same := (j.hdr.base_exists != 0) == cur_exists
	if same && cur_exists {
		same = cur_seq == j.hdr.base_seq && cur_stamp.size == j.hdr.base_size && cur_stamp.mtime == j.hdr.base_mtime
	}
	if !same || kept || to_recovered {
		// The store moved on after this journal's base (an older build saved
		// over it, or a later start did): its lines would replace a session it
		// never saw. Each text goes to the Recovered folder instead, which the
		// start reopens as a tab; the session stays as it is.
		for &er, i in j.records {
			if er.rec.flags & EMERG_TEXT == 0 || drop[i] {continue}
			if recovered_has(er.text) {continue} // from a start that ended before it cut the journal
			name := filepath.base(er.path) if er.path != "" else text_file_name(transmute([]u8)er.text)
			dst, fok := emerg_recovered_path(int(er.rec.backup) if er.rec.backup >= 0 else i, name)
			if !fok || !kept_write(dst, er.text) {
				r.outcome = .Failed
				return
			}
		}
		// With Restore session off the start opens what session.txt names too
		// (session_start_restore). The autosave of a text that is in the Recovered folder now
		// is an older one of it, and a clean tab's is older than its file.
		if same && !kept {
			for &er in j.records {
				if er.rec.flags & (EMERG_TEXT | EMERG_CLEAN) != 0 && er.rec.backup >= 0 {plat.file_delete(fmt.tprintf("%s\\backups\\backup-%d", dir, er.rec.backup))}
			}
		}
		r.outcome = .Stale
		emerg_done(path, kept)
		return
	}

	// Convert. A text goes into its tab's own backup file (numbers follow
	// documents: no other text uses it), or, for a tab that had none yet, a
	// number no file in the store has and the current session.txt does not
	// name. Backups first, session.txt after, the journal cut last: a stop at
	// any point leaves the journal, and the next start converts it again
	// (or, after the session.txt, finds it Already done).
	bdir := pjoin_e(dir, "backups")
	plat.dir_create(bdir)
	used := make([dynamic]int, 0, 16, context.temp_allocator)
	if bn, bok := plat.dir_entries(bdir, context.temp_allocator); bok {
		for n in bn {
			if strings.has_prefix(n, "backup-") {
				if v, isn := strconv_int(n[len("backup-"):]); isn {append(&used, v)}
			}
		}
	}
	if nums, nok := session_named_numbers(dir); nok {append(&used, ..nums[:])}
	for &er in j.records {if er.rec.backup >= 0 {append(&used, int(er.rec.backup))}}
	out := make([dynamic]Session_Out, 0, len(j.records), context.temp_allocator)
	for &er, i in j.records {
		if drop[i] {continue}
		num := -1
		if er.rec.flags & EMERG_TEXT != 0 {
			num = int(er.rec.backup)
			if num < 0 {
				for k := 0;; k += 1 {
					if !int_in_e(used[:], k) {num = k;break}
				}
				append(&used, num)
			}
			if !kept_write(fmt.tprintf("%s\\backup-%d", bdir, num), er.text) {
				r.outcome = .Failed
				return
			}
		} else if er.rec.flags & EMERG_BACKUP_GOOD != 0 {
			num = int(er.rec.backup) // its last autosave stands
		}
		ln := Session_Line {
			cursor      = int(er.rec.cursor),
			anchor      = int(er.rec.anchor),
			top         = int(er.rec.top),
			wrap        = int(er.rec.wrap),
			enc         = int(er.rec.enc),
			backup      = num,
			mtime       = er.rec.mtime,
			size        = er.rec.size,
			bom         = er.rec.bom != 0,
			eol         = int(er.rec.eol),
			md_mode     = int(er.rec.md_mode),
			table       = er.rec.table != 0,
			bookmarks   = er.bookmarks,
			header_mode = int(er.rec.header_mode),
			path        = er.path,
		}
		lb := make([]u8, session_line_cap(&ln), context.temp_allocator)
		append(&out, Session_Out{string(lb[:session_line_encode(&ln, lb)]), num >= 0})
	}
	body := session_txt_make(out[:], max(active, 0), j.hdr.id)
	if !kept_write(sp, transmute([]u8)body) {
		r.outcome = .Failed
		return
	}
	// A clean tab's own backup is an older text than its file: session_save's
	// sweep takes it, so the adoption does too, once session.txt no longer names
	// it. Left, the next start would rescue it into a Recovered tab.
	for &er in j.records {
		if er.rec.flags & EMERG_CLEAN != 0 && er.rec.backup >= 0 {plat.file_delete(fmt.tprintf("%s\\backup-%d", bdir, er.rec.backup))}
	}
	r.outcome = .Adopted
	emerg_done(path, kept)
	return
}

@(private = "file")
int_in_e :: proc(xs: []int, v: int) -> bool {
	for x in xs {if x == v {return true}}
	return false
}

@(private = "file")
strconv_int :: proc(s: string) -> (int, bool) {
	if s == "" || len(s) > 9 {return 0, false}
	v := 0
	for c in s {
		if c < '0' || c > '9' {return 0, false}
		v = v * 10 + int(c - '0')
	}
	return v, true
}

// A journal that is not whole: moved to <root>\emergency-bad-<n>.bin and kept
// (it is evidence, and may hold text a person could still read). Never deleted.
@(private = "file")
emerg_set_aside :: proc(dir, path: string) {
	root, ok := session_root()
	if !ok {root = dir}
	for k in 1 ..< 10000 {
		dst := pjoin_e(root, fmt.tprintf("emergency-bad-%d.bin", k))
		if ex, _ := plat.path_exists(dst); ex {continue}
		if plat.file_move(path, dst) {
			base.log_warn("emergency: a crash journal that is not whole was set aside as emergency-bad-%d.bin", k)
		}
		return
	}
}

// A free Recovered-folder path of recovered_move's shape.
@(private = "file")
emerg_recovered_path :: proc(index: int, name: string) -> (string, bool) {
	dir, ok := recovered_dir()
	if !ok {return "", false}
	c := plat.local_clock()
	when_ := fmt.tprintf("%04d-%02d-%02d %02d%02d%02d", c[0], c[1], c[2], c[3], c[4], c[5])
	safe := recovered_safe_name(name)
	for k in 1 ..= 100 {
		num := fmt.tprintf("%d", index) if k == 1 else fmt.tprintf("%d-%d", index, k)
		dst := pjoin_e(dir, fmt.tprintf("%s %s %s.txt", when_, num, safe))
		if ex, _ := plat.path_exists(dst); ex {continue}
		return dst, true
	}
	return "", false
}

// The note the next start shows after a crash. "" when
// there was no crash to tell of. `reopened`: this start reopens the Recovered
// folder. A second session's window (D8) does not: the folder is shared, and
// the main store's owner, live in the other session, may already have its
// files open as tabs; two windows editing one Recovered text would each
// release the file under the other. Its note says where the texts are.
@(optimization_mode = "favor_size")
emergency_note :: proc(r: Emerg_Adopt, reopened := true) -> string {
	switch r.outcome {
	case .None, .Already:
		return ""
	case .Adopted, .Stale:
		head := "Newtpad closed unexpectedly last time. Your unsaved changes were recovered."
		if r.outcome == .Stale {
			head = "Newtpad closed unexpectedly last time. Your unsaved changes were recovered and reopened from the Recovered folder." if reopened else "Newtpad closed unexpectedly last time. Your unsaved changes were recovered and saved in the Recovered folder."
		}
		// A tab with no autosave to fall back on: say its changes are not
		// recovered, and claim no autosave.
		if r.lost == 1 {
			return fmt.tprintf("Newtpad closed unexpectedly last time. Your unsaved changes were recovered, except the changes in %s, which could not be recovered.", r.first_lost)
		} else if r.lost > 1 {
			return fmt.tprintf("Newtpad closed unexpectedly last time. Your unsaved changes were recovered, except the changes in %d tabs, which could not be recovered.", r.lost)
		}
		if r.unavailable == 1 {
			return fmt.tprintf("Newtpad closed unexpectedly last time. Your unsaved changes were recovered, except the newest changes in %s: it has its last autosave.", r.first_unavailable)
		} else if r.unavailable > 1 {
			return fmt.tprintf("Newtpad closed unexpectedly last time. Your unsaved changes were recovered, except the newest changes in %d tabs: they have their last autosave.", r.unavailable)
		}
		return head
	case .Bad:
		return "Newtpad closed unexpectedly last time. The changes since its last autosave could not be recovered; the last autosave was restored."
	case .Failed:
		return "Newtpad closed unexpectedly last time, and could not restore the unsaved changes from it now. They are kept, and Newtpad tries again at the next start."
	}
	return ""
}
