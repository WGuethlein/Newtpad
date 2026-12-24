// Layer: program -- what a person typed in a large file that went away under the edits.
//
// A file of 16 MB or more is read in blocks, and its first edit starts a copy of it into
// the spool (doc_pin_poll). A program that replaces, rewrites or deletes the file before the
// copy is done leaves a tab with gaps (Document.src_damaged). No save and no backup can take
// such a text, because zeros would stand where the file was. But what the person typed is
// all here, in the piece table's own memory: only the file's part of the text is missing.
//
// So the typed texts go to a file in the Recovered folder, each with its place and as much
// of the text around it as can still be read. At once, and again when the typing goes on. A
// start opens that file as it opens every file there. The questions about the tab say so
// (Document.pieces_file is set), and so does its message (tab_note.odin).
//
// THE FILE STAYS when the tab is closed, read again or killed. It goes in two cases: a save
// had the whole text (pieces_done), or an undo took away the last typed letter.
package main

import fmt "src:say"
import "core:strings"
import "core:time"
import "core:unicode/utf8"
import base "src:base"
import plat "src:platform"

PIECES_NAME :: "What you typed in "
// In the questions before the tab closes or reads its file again.
PIECES_STAY :: "What you typed stays in the Recovered folder, and Newtpad opens it at the next start."
@(private = "file")
PIECES_AROUND :: 160 // bytes of the text before a typed text, and after it
@(private = "file")
PIECES_AROUND_MAX :: 20_000 // more typed texts than this are written without the text around them
@(private = "file")
PIECES_LINES_MAX :: 200 // ...and more than this without a line number, which costs a scan
@(private = "file")
PIECES_WAIT_S :: 2 // while the typing goes on

@(private = "file")
Typed_Run :: struct {
	at, len: int,
}

@(private = "file")
@(optimization_mode = "favor_size")
typed_runs :: proc(n: ^base.Node, at: int, out: ^[dynamic]Typed_Run) {
	if n == nil {return}
	typed_runs(n.left, at, out)
	here := at + (n.left.sub if n.left != nil else 0)
	if n.piece.from_add && n.piece.len > 0 {
		if k := len(out) - 1; k >= 0 && out[k].at + out[k].len == here {
			out[k].len += n.piece.len
		} else {
			append(out, Typed_Run{here, n.piece.len})
		}
	}
	typed_runs(n.right, here + n.piece.len, out)
}

// The text of [lo, hi) as far as it can be read from the side of `near_hi`, cut between
// characters. A part of the file that is gone reads as zeros and raises the table's fault;
// that is the frame's to react to, and it has.
@(private = "file")
@(optimization_mode = "favor_size")
pieces_around :: proc(d: ^Document, lo, hi: int, near_hi: bool) -> string {
	had := d.pt.fault
	defer d.pt.fault = had
	for n := hi - lo; n > 0; n /= 2 {
		at := hi - n if near_hi else lo
		b := make([]u8, n, context.temp_allocator)
		if len(b) != n {return ""}
		d.pt.fault = false
		base.pt_read(&d.pt, at, b)
		if d.pt.fault {continue}
		if near_hi && at > 0 {
			for len(b) > 0 && !utf8.rune_start(b[0]) {b = b[1:]}
		} else if !near_hi && at + n < d.pt.length {
			for k in 1 ..= min(3, len(b)) {
				c := b[len(b) - k]
				if !utf8.rune_start(c) {continue}
				if c >= 0xC0 && !utf8.full_rune(b[len(b) - k:]) {b = b[:len(b) - k]}
				break
			}
		}
		return string(b)
	}
	return ""
}

// Every typed text of `d`. False: there is none (`none`), or no memory for it.
@(private = "file")
pieces_text :: proc(d: ^Document) -> (text: []u8, none, ok: bool) {
	_, mem := edit_mem_begin()
	runs := make([dynamic]Typed_Run, 0, 64, mem)
	typed_runs(d.pt.root, 0, &runs)
	if edit_mem_refused() {return}
	if len(runs) == 0 {return nil, true, false}
	size := 512
	for r in runs {size += r.len + 128 + (2 * PIECES_AROUND if len(runs) <= PIECES_AROUND_MAX else 0)}
	// No start would open a larger one.
	if size > backup_max {return}
	sb := strings.builder_make(0, size, mem)
	fmt.sbprintf(&sb, "The file %s changed on disk before Newtpad could copy it.\nThis is the text that you typed in it, in %s, with the text around each.\n", doc_display_name(d), count_noun(len(runs), "place", "places"))
	had := d.pt.fault
	for r, i in runs {
		fmt.sbprintf(&sb, "\n===== %d of %d, ", i + 1, len(runs))
		line, exact := 0, false
		if i < PIECES_LINES_MAX {
			d.pt.fault = false
			line, exact = doc_line_no_at(d, r.at)
			exact = exact && !d.pt.fault
			d.pt.fault = had
		}
		if exact {fmt.sbprintf(&sb, "line %d", line)} else {fmt.sbprintf(&sb, "about %d%% into the file", 100 * r.at / max(d.pt.length, 1))}
		strings.write_string(&sb, " =====\n")
		if len(runs) <= PIECES_AROUND_MAX {
			if s := pieces_around(d, max(r.at - PIECES_AROUND, 0), r.at, true); s != "" {fmt.sbprintf(&sb, "The text before it:\n%s\n", s)}
		}
		strings.write_string(&sb, "You typed:\n")
		at := len(sb.buf)
		if resize(&sb.buf, at + r.len) != nil {return}
		base.pt_read(&d.pt, r.at, sb.buf[at:])
		if len(runs) <= PIECES_AROUND_MAX {
			end := r.at + r.len
			if s := pieces_around(d, end, min(end + PIECES_AROUND, d.pt.length), false); s != "" {fmt.sbprintf(&sb, "\nThe text after it:\n%s", s)}
		}
		strings.write_string(&sb, "\n")
	}
	if edit_mem_refused() {return}
	return sb.buf[:], false, true
}

// The typed texts of `d` are in the Recovered folder, as they are now. Not after a write that
// failed (`pieces_seen`): then an older version is there at most.
pieces_held :: proc(d: ^Document) -> bool {return d.src_damaged && d.pieces_file != "" && d.pieces_seen && d.pieces_rev == d.revision}

// Write them, unless the file has them already.
@(optimization_mode = "favor_size")
pieces_keep :: proc(d: ^Document) {
	if d == nil || !d.src_damaged || !d.modified || d.pieces_rev == d.revision && d.pieces_seen {return}
	d.pieces_seen, d.pieces_rev, d.pieces_at = true, d.revision, base.tick()
	// The whole text is here after all: the backup has it.
	if d.backup_good && d.backup_rev == d.revision {
		pieces_done(d)
		return
	}
	text, none, ok := pieces_text(d)
	if none {
		pieces_done(d)
		return
	}
	// Its own file again, while nobody else wrote there. A new one when it cannot be written.
	dst := d.pieces_file
	if ok && (dst == "" || !plat.file_stamp_same(plat.file_stamp(dst), d.pieces_stamp) || !kept_write(dst, text)) {
		dst, ok = recovered_free_path(max(d.backup_slot - 1, 0), strings.concatenate({PIECES_NAME, doc_display_name(d)}, context.temp_allocator), plat.process_id())
		ok = ok && kept_write(dst, text)
	}
	if !ok {
		d.pieces_seen = false // tried again after PIECES_WAIT_S, and before each question
		return
	}
	d.pieces_stamp = plat.file_stamp(dst)
	if dst != d.pieces_file {
		delete(d.pieces_file)
		d.pieces_file = strings.clone(dst)
	}
}

// Nothing in that file is missing anywhere: it goes, if it is still what Newtpad wrote.
@(optimization_mode = "favor_size")
pieces_done :: proc(d: ^Document) {
	if d.pieces_file == "" {return}
	if plat.file_stamp_same(plat.file_stamp(d.pieces_file), d.pieces_stamp) {plat.file_delete(d.pieces_file)}
	delete(d.pieces_file)
	d.pieces_file = ""
}

// Once per frame (main.odin): the first time at once, then every PIECES_WAIT_S while the
// person types on.
pieces_frame :: proc(a: ^App) {
	for d in a.docs {
		if d == nil || !d.src_damaged {continue}
		if d.pieces_at != {} && time.duration_seconds(time.tick_since(d.pieces_at)) < PIECES_WAIT_S {continue}
		pieces_keep(d)
	}
}
