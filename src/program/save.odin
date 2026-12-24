// Layer: program -- the bytes of a save, and the save that writes into the file
// itself. doc_save_to (doc.odin) is the caller of both and does what follows a save.
package main

import fmt "src:say"
import filepath "src:pathname"
import "core:strings"
import "core:time"
import base "src:base"
import plat "src:platform"

// What a save came to, for the text that a person reads (save_error_text).
Save_Outcome :: struct {
	err:  plat.Write_Error,
	code: u32, // the Windows error behind it, 0 when there is none
	kept: string, // .Kept: the file that has the new text (temp-allocated)
}

// Every byte handed over for the file: how many, and their hash (Document.disk_hash).
Save_Sum :: struct {
	written: i64,
	hash:    u64,
}

when NEWTPAD_TESTS {
	// The text ends at this byte, whatever its length says: a read that gives
	// nothing. -1 outside saveopentest.
	save_read_stop := -1
	// Every write of a save beside the file fails with this Windows error.
	save_write_fault: u32
	// Every write of a save beside the file says that it worked and writes nothing.
	save_write_lost: bool
	// Runs when the copy that a save into the file makes first is on disk, before the
	// file is touched.
	save_copy_hook: proc(copy_path: string)
}

// The memory of a save, asked for once: a piece of the text, and the same piece as the
// file holds it (at most two bytes for each of its bytes).
//
// WITHOUT MEMORY A SAVE STILL WORKS, in small pieces from fixed buffers: it is what a
// person does when the program says that there is none left.
Save_Bufs :: struct {
	raw, enc: []u8,
	fixed:    bool, // the fixed buffers: nothing to free
}

@(private = "file")
g_save_small: [32 * 1024]u8
@(private = "file")
g_save_encoded: [2 * len(g_save_small)]u8

@(optimization_mode = "favor_size")
save_bufs_make :: proc(enc: base.Encoding) -> (b: Save_Bufs) {
	b.raw = make([]u8, SAVE_CHUNK)
	if enc != .UTF8 {b.enc = make([]u8, 2 * SAVE_CHUNK)}
	if len(b.raw) > 0 && (enc == .UTF8 || len(b.enc) > 0) {return}
	save_bufs_free(&b)
	return {raw = g_save_small[:], enc = g_save_encoded[:], fixed = true}
}

@(optimization_mode = "favor_size")
save_bufs_free :: #force_no_inline proc(b: ^Save_Bufs) {
	if b.fixed {return}
	delete(b.raw)
	delete(b.enc)
}

// What a file holds besides the text of its tab.
Save_Form :: struct {
	enc:      base.Encoding,
	bom:      bool,
	odd:      bool, // a UTF-16 file with half a character at its end (Document.odd)
	odd_byte: u8,
}

@(optimization_mode = "favor_size")
save_form :: #force_no_inline proc(d: ^Document) -> Save_Form {
	return {d.enc, d.had_bom, d.odd && (d.enc == .UTF16LE || d.enc == .UTF16BE), d.odd_byte}
}

// The bytes a file gets for a text of `length` bytes: the BOM, then the text in
// pieces of whole characters, each re-encoded. THE ONE PLACE that makes them, for
// the save beside the file and for both passes of the save into it. Half pairs and stray
// bytes in the text are the encoder's (base.encode_into), so all of them write the same.
//
// `put` is given each piece twice: as text, and as the file holds it. The BOM and the
// odd last byte are no text. A false from it stops the save, with Windows' reason.
//
// .None means that every byte of the text was read, encoded and taken. A text that
// ends early is .Incomplete: what was written until then must never take the place of a
// file.
save_pieces :: proc(
	bufs: ^Save_Bufs,
	form: Save_Form,
	length: int,
	src: rawptr,
	read: proc(src: rawptr, at: int, dst: []u8) -> int,
	sink: rawptr,
	put: proc(sink: rawptr, text, bytes: []u8) -> bool,
) -> (
	sum: Save_Sum,
	out: Save_Outcome,
) {
	h: base.Disk_Hash
	base.disk_hash_begin(&h)
	mark: [3]u8
	if n := base.encoding_bom(mark[:], form.enc, form.bom); n > 0 {
		if !put(sink, nil, mark[:n]) {return sum, {err = .Write, code = plat.last_error()}}
		base.disk_hash_update(&h, mark[:n])
		sum.written += i64(n)
	}
	raw := bufs.raw
	for pos := 0; pos < length; {
		n := read(src, pos, raw[:min(len(raw), length - pos)])
		when NEWTPAD_TESTS {if save_read_stop >= 0 && pos >= save_read_stop {n = 0}}
		if n <= 0 {return sum, {err = .Incomplete}}
		if pos + n < length { // keep a multibyte rune whole across pieces
			if a := base.utf8_complete_len(raw[:n]); a > 0 {n = a}
		}
		bytes := raw[:n]
		if form.enc != .UTF8 {bytes = base.encode_into(bufs.enc, raw[:n], form.enc)} // it has room for all of it
		took := put(sink, raw[:n], bytes)
		code := plat.last_error()
		if took {
			base.disk_hash_update(&h, bytes)
			sum.written += i64(len(bytes))
		}
		if !took {return sum, {err = .Write, code = code}}
		pos += n
	}
	if form.odd {
		last := [1]u8{form.odd_byte}
		if !put(sink, nil, last[:]) {return sum, {err = .Write, code = plat.last_error()}}
		base.disk_hash_update(&h, last[:])
		sum.written += 1
	}
	sum.hash = base.disk_hash_end(&h)
	return
}

// A save, or a backup, that reads the original of a large file itself: the file as it was
// when the reading began.
//
// A read checks the hashes of the strides that lie in it. They come late, and after an edit a
// read begins and ends in the middle of one: a file that is rewritten in its place meanwhile
// could give half of each text. Its size and its time say it at the end. What is no harm: a
// log that only got longer, a file that was deleted (what is read of it is still the old
// text), and a change from before the reading, which the tab knows how to live with.
Save_Source :: struct {
	fs:     ^plat.File_Source, // nil: the text is in Newtpad's hands
	was:    plat.File_Stamp,
	// Every stride had its hash at the start. Then each read of a file that is not the version
	// of the open is checked whole (file_source.odin edges_match), so a rewrite cannot hide
	// behind a growth. A stride without a hash is not checked there: so without this, no
	// growth passes.
	hashed: bool,
}

@(optimization_mode = "favor_size")
save_source_begin :: proc(d: ^Document) -> (s: Save_Source) {
	if doc_text_here(d) {return}
	return {d.fsrc, plat.file_source_now(d.fsrc), save_source_hashed(d)}
}

// Asked of the source itself: a tab that was saved under another name has let go of its witness
// (Document.shash), and can read the old file for a while yet.
save_source_hashed :: proc(d: ^Document) -> bool {
	return d.fsrc == nil || base.stride_hash_published(plat.file_source_hashes(d.fsrc)) >= base.stride_count(d.pt.src.len)
}

@(optimization_mode = "favor_size")
save_source_whole :: proc(s: Save_Source) -> bool {
	if s.fs == nil || !s.was.ok {return true}
	now := plat.file_source_now(s.fs)
	if !now.ok {return true}
	if now.size > s.was.size {return s.hashed}
	return now.size == s.was.size && now.mtime == s.was.mtime
}

// Did it only get longer, as far as can be told, before its hashes were there? Then it is read
// once more, now that a rewrite would be seen.
@(optimization_mode = "favor_size")
save_source_early :: proc(s: Save_Source) -> bool {
	return s.fs != nil && s.was.ok && !s.hashed && plat.file_source_now(s.fs).size > s.was.size
}

// ...and the hashes are on their way: nothing is decided before they are there.
@(optimization_mode = "favor_size")
save_source_waits :: proc(d: ^Document, s: Save_Source) -> bool {return doc_hashes_pending(d) && save_source_early(s)}

@(private = "file")
@(optimization_mode = "favor_size")
read_doc :: proc(src: rawptr, at: int, dst: []u8) -> int {return base.pt_read(&(^Document)(src).pt, at, dst)}

// Why the original could not be read, when it is not that it changed.
@(private = "file")
save_read_failure :: proc(doc: ^Document) -> u32 {return plat.file_source_failure(doc.fsrc) if doc.fsrc != nil else 0}

// One piece into the new file, on whatever thread writes it.
save_beside_put :: proc(aw: ^plat.Atomic_Write, bytes: []u8) -> bool {
	when NEWTPAD_TESTS {
		if save_write_fault != 0 {
			plat.last_error_set_for_test(save_write_fault)
			return false
		}
		if save_write_lost {return true}
	}
	return plat.atomic_write(aw, bytes)
}

// A save into a new file beside the old one, which then takes its place: a crash
// leaves the old file or the new one, never a mix. (save_run.odin does the same with the
// write on a worker.)
@(optimization_mode = "favor_size")
doc_save_beside :: proc(doc: ^Document, path: string, t: plat.Save_Target, expect: plat.Commit_Expect) -> (sum: Save_Sum, out: Save_Outcome) {
	early: bool
	sum, out, early = save_beside_once(doc, path, t, expect)
	if !early {return}
	// A log that got longer before its hashes were there. They come in the time of one more
	// reading, and then it is known that it only got longer.
	for t0 := base.tick(); doc_hashes_pending(doc) && time.duration_seconds(time.tick_since(t0)) < 5; {time.sleep(time.Millisecond)}
	if save_source_hashed(doc) {sum, out, _ = save_beside_once(doc, path, t, expect)}
	return
}

@(private = "file")
@(optimization_mode = "favor_size")
save_beside_once :: proc(doc: ^Document, path: string, t: plat.Save_Target, expect: plat.Commit_Expect) -> (sum: Save_Sum, out: Save_Outcome, early: bool) {
	bufs := save_bufs_make(doc.enc)
	defer save_bufs_free(&bufs)
	form := save_form(doc)
	source := save_source_begin(doc)
	aw, ok := plat.atomic_write_begin(t.real)
	if !ok {return {}, {err = .Create_Temp, code = plat.last_error()}, false}
	aw.old_gone = doc.save_kept != "" && save_same_path(path, doc.path)
	aw.expect = expect
	sum, out = save_pieces(&bufs, form, doc.pt.length, doc, read_doc, &aw, proc(sink: rawptr, text, bytes: []u8) -> bool {
		return save_beside_put((^plat.Atomic_Write)(sink), bytes)
	})
	// A read of the original failed somewhere in the stream: pt_read
	// zero-filled those bytes and still reported the full count, so the new file
	// holds zeros where the text was. Abandon it BEFORE the commit -- the target is
	// untouched -- and say so. Peeked, not taken: doc_fault_pending is what recovers
	// the document later this frame, and it needs the flag.
	if base.pt_faulted(&doc.pt) {out = {err = .Source_Changed, code = save_read_failure(doc)}}
	if out.err == .None && plat.atomic_write_size(&aw) != sum.written {out = {err = .Incomplete}}
	if out.err == .None && !save_source_whole(source) {out, early = {err = .Source_Changed}, save_source_early(source)}
	if out.err != .None {
		plat.atomic_write_abort(&aw)
		return
	}
	out.err = plat.atomic_write_commit(&aw, &out.kept)
	if out.err != .None {out.code = plat.last_error()}
	return
}

// A save into the file itself (plat.save_target's in_place, or a folder that takes
// no new files). From the first byte to the last the file is a mix, so the whole
// text is in a file of its own before that: in the Recovered folder, where the next
// start opens it. What a crash leaves, step by step:
//
//   1  writing the copy       the old file; half a copy under a name no start opens
//   2  opening, making room   the old file (with zeros after it); the whole copy
//   3  writing                a mix; the whole copy
//   4  deleting the copy      the new file; the copy as well
//
// The copy is written from the document, and the file from the copy: a text that
// cannot be read whole stops at step 1. A document that reads its original from this
// very file has it secured first (doc_pin_settle), or step 3 would write over what
// the tab still reads. Where that is not possible, the save is refused.
//
// A failure in step 3 with Newtpad alive leaves the copy too. Whose it is, and until
// when it stays, is in half_saved.odin: a record of the file and the copy is on disk
// before step 2. `half`: the one that the file had, and then the new one. The caller
// takes that away when the save has gone through.
doc_save_into :: proc(doc: ^Document, path: string, t: plat.Save_Target, half: ^Half_Saved, expect: plat.Commit_Expect) -> (sum: Save_Sum, out: Save_Outcome) {
	if err, code := plat.in_place_check(t.real); err != .None {return {}, {err = err, code = code}}
	own := save_same_file(doc, path) != .Different
	if doc.fsrc != nil && own && !doc_pin_settle(doc) && plat.file_source_state(doc.fsrc) < .Changed {
		return {}, {err = .No_Copy} // (a changed source never reads the file again)
	}

	// Before the first byte, for both passes: a request for memory that is refused in the
	// middle of the second would leave a mix.
	bufs := save_bufs_make(doc.enc)
	defer save_bufs_free(&bufs)
	form := save_form(doc)
	copy_path, cok := recovered_free_path(0, filepath.base(path), plat.process_id())
	if !cok {return {}, {err = .No_Copy}}
	// The copy gets the text; the record of the write, the hash of each piece as the file
	// will have it.
	Copy :: struct {
		aw:     plat.Atomic_Write,
		text:   base.Disk_Hash,
		pieces: [dynamic]Half_Piece,
		at:     i64,
		short:  bool, // no memory for the list
	}
	c: Copy
	c.pieces = make([dynamic]Half_Piece, 0, doc.pt.length / SAVE_CHUNK + 4)
	defer delete(c.pieces)
	base.disk_hash_begin(&c.text)
	{
		ok: bool
		c.aw, ok = plat.atomic_write_begin(copy_path)
		if !ok {return {}, {err = .No_Copy, code = plat.last_error()}}
		aw := &c.aw
		sum, out = save_pieces(&bufs, form, doc.pt.length, doc, read_doc, &c, proc(sink: rawptr, text, bytes: []u8) -> bool {
			c := (^Copy)(sink)
			base.disk_hash_update(&c.text, text)
			c.at += i64(len(bytes))
			if n, _ := append(&c.pieces, Half_Piece{end = c.at, new = base.disk_hash_bytes(bytes)}); n == 0 {c.short = true}
			return plat.atomic_write(&c.aw, text)
		})
		if out.err == .Write {out.err = .No_Copy}
		if base.pt_faulted(&doc.pt) {out = {err = .Source_Changed, code = save_read_failure(doc)}}
		if out.err == .None && plat.atomic_write_size(aw) != i64(doc.pt.length) {out = {err = .Incomplete}}
		if out.err != .None {
			plat.atomic_write_abort(aw)
			return
		}
		if plat.atomic_write_commit(aw) != .None {return sum, {err = .No_Copy, code = plat.last_error()}}
	}

	when NEWTPAD_TESTS {if save_copy_hook != nil {save_copy_hook(copy_path)}}

	older := half.name
	rec, recorded := half_saved_begin(half^, t, copy_path, sum, form, base.disk_hash_end(&c.text), nil if c.short else c.pieces[:], bufs.raw)
	if !recorded {
		plat.file_delete(copy_path)
		return sum, {err = .No_Copy}
	}
	half^ = rec

	before := plat.file_stamp(t.real)
	// After a write that did not go through: the copy goes, or it stays with the file, and
	// then the tab is held by it as well.
	stopped :: proc(doc: ^Document, half: ^Half_Saved, older, copy_path: string, mixed: bool) {
		if !half_saved_stopped(half, mixed) {return}
		if doc.recovered_file != "" && (older == "" || filepath.base(doc.recovered_file) != older) {return}
		delete(doc.recovered_file)
		doc.recovered_file = strings.clone(copy_path)
		doc.recovered_stamp = plat.file_stamp_id(copy_path)
		doc.recovered_rev = doc.revision
	}
	// The file is as it was, under a new time when room was tried for in it: that is
	// Newtpad's own doing, and no change to ask about.
	unchanged :: proc(doc: ^Document, before: plat.File_Stamp, real: string) {
		if plat.file_stamp_same(before, doc.disk_stamp) {doc.disk_stamp = plat.file_stamp_id(real)}
	}

	r, _, rok := plat.file_reader_open(copy_path)
	if !rok {
		out = {err = .No_Copy, code = plat.last_error()}
		stopped(doc, half, older, copy_path, false)
		return
	}
	ip, err, code := plat.in_place_begin(t.real, sum.written, expect)
	if err != .None {
		plat.file_reader_close(&r)
		unchanged(doc, before, t.real)
		stopped(doc, half, older, copy_path, false)
		return sum, {err = err, code = code}
	}
	again, wrote := save_pieces(&bufs, form, doc.pt.length, &r, proc(src: rawptr, at: int, dst: []u8) -> int {
			return plat.file_reader_read((^plat.File_Reader)(src), i64(at), dst)
		}, &ip, proc(sink: rawptr, text, bytes: []u8) -> bool {
			return plat.in_place_write((^plat.In_Place)(sink), bytes)
		})
	out.err, out.code = plat.in_place_end(&ip, wrote.err == .None && again == sum)
	plat.file_reader_close(&r) // before the copy can go
	half.pieces = nil // the list goes with this procedure
	#partial switch out.err {
	case .None:
	case .Half_Written:
		stopped(doc, half, older, copy_path, true)
		if own {
			// The tab's file holds none of its texts now, and that is Newtpad's doing:
			// no undo makes the tab clean, and the next save asks nothing.
			doc.saved_id = STATE_NONE
			doc.modified = true
			doc.disk_hash_ok = false
			doc.disk_changed = false
			doc.disk_stamp = plat.file_stamp_id(t.real)
		}
	case:
		unchanged(doc, before, t.real)
		stopped(doc, half, older, copy_path, false)
	}
	return
}

// --- what a failed save says, and what it offers -------------------------------------

// A failed save, as its card says it: the file's name and the reason.
// plat.write_error_text is the long form, kept for the log.
save_error_text :: proc(out: Save_Outcome, path: string, own := true) -> string {
	name := save_error_name(path)
	why: string
	switch out.err {
	case .None:
		return ""
	case .Half_Written:
		return fmt.tprintf("Could not finish saving %s, and the file on disk is damaged. The whole text is in this tab, and in a copy in the Recovered folder.", name)
	case .Kept:
		return fmt.tprintf("Could not finish saving %s. The old file is gone. The whole text is in this tab, and in %s in the same folder.", name, filepath.base(out.kept) if out.kept != "" else "a temporary file")
	case .Read_Only:
		why = "The file is read-only."
	case .Denied:
		why = "You do not have permission to change this file."
	case .Folder_Denied:
		why = "You do not have permission to save in this folder."
	case .In_Use:
		why = "Another program has the file open."
	case .Disk_Full:
		why = "The disk is full."
	case .Write_Protected:
		why = "The disk is write-protected."
	case .Is_Folder:
		why = "It is a folder. Choose another name."
	case .Name_Too_Long:
		why = "The name is too long."
	case .Bad_Name:
		why = "Windows does not allow this name."
	case .No_Folder:
		why = "Its folder is not there, or cannot be reached."
	case .Link:
		why = "It is a link, and Windows could not follow it."
		if out.code == 3 {why = "It is a link, and the folder it points to is not there."}
		if out.code == plat.ERROR_CANT_RESOLVE_FILENAME {why = "It is a link that leads back to itself, so there is no file."}
	case .No_Copy:
		full := plat.write_error_of(out.code, .None) == .Disk_Full
		why = fmt.tprintf("Newtpad must first put a copy of the text in its own folder, and %s. The file was not changed.", "that disk is full" if full else "could not")
	case .Incomplete:
		why = "Newtpad could not read all of the text, so nothing was written."
	case .Create_Temp:
		why = fmt.tprintf("Newtpad could not create a temporary file in its folder%s.", save_error_code(out.code))
	case .Write:
		why = fmt.tprintf("Not all of it could be written%s. The file on disk was not changed.", save_error_code(out.code))
	case .Replace:
		why = "Another program may have the file open; your changes are not saved."
	case .Flush:
		why = "The disk or network share did not confirm the write; the file on disk was not changed."
	case .Target_Changed:
		why = "Another program changed that file while Newtpad was saving. Nothing was written."
	case .Source_Changed:
		why = "The original changed on disk while saving; nothing was written. Use Save as." if own else "The original changed on disk while saving; nothing was written. Try again."
		if out.code != 0 {why = "Newtpad cannot read all of the original file, so nothing was written."}
	}
	return fmt.tprintf("Could not save %s. %s", name, why)
}

@(private = "file")
save_error_code :: proc(code: u32) -> string {return fmt.tprintf(" (Windows error %d)", code) if code != 0 else ""}

// The file's name, short enough that the reason after it is on the card: a name can
// have 255 characters, and the card has a few lines.
@(optimization_mode = "favor_size")
save_error_name :: proc(path: string) -> string {
	MAX, HEAD, TAIL :: 60, 36, 20
	name := filepath.base(path)
	n := strings.rune_count(name)
	if n <= MAX {return name}
	return strings.concatenate({strings.cut(name, 0, HEAD), "…", strings.cut(name, n - TAIL, TAIL)}, context.temp_allocator)
}

// The card's buttons. "Try again" is there only where nothing but time or another
// program stands in the way, and only for the tab's own file (`own`): it runs Save,
// which writes the tab's file, and after a Save as that is a file the person did not
// choose.
save_error_actions :: proc(err: plat.Write_Error, own: bool) -> (acts: [2]Notice_Action, n: int) {
	as := Notice_Action{"Save as…", .Save_As, ""}
	if !own {return {0 = as}, 1}
	#partial switch err {
	case .Read_Only:
		return {{SAVE_READ_ONLY_LABEL, .Save, ""}, as}, 2
	case .Denied, .Folder_Denied, .Is_Folder, .Write_Protected, .Name_Too_Long, .Bad_Name, .Link, .Source_Changed:
		return {0 = as}, 1
	}
	return {as, {"Try again", .Save, ""}}, 2
}

SAVE_READ_ONLY_LABEL :: "Remove read-only and save"

// The read-only card's button (notice_press), before the ordinary Save that follows:
// take the mark off the tab's file. False when that is refused, and then the card
// says so and nothing is saved.
@(optimization_mode = "favor_size")
save_read_only_remove :: proc(a: ^App, d: ^Document) -> bool {
	ok, code := plat.file_read_only_remove(d.path)
	if !ok {report_save(a, {err = .Denied, code = code}, d.path, d)}
	return ok
}
