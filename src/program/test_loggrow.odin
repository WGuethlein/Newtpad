#+build-project-name !product
// Layer: program -- `loggrowtest`: a log that is followed does not stay in memory. The source
// of its document gets longer with the file (doc_grow, plat.file_source_grow), and a log that
// was small is read in blocks once it is large. Rotation, a cut file, a rewrite in place, an
// edit and a search on the way.
//
// Every growth goes the product's way: the watcher's poll, then the merge of its report. After
// each one the document is compared with the file, and with a document that has just been
// opened. The dispatch arm is in test_modes.odin.
package main

import "base:intrinsics"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:thread"
import "core:time"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	lg_t: plat.Text // no view is laid out here

	@(private = "file")
	lg_rng: u64 = 0x9E3779B97F4A7C15
	@(private = "file")
	lg_n :: proc(n: int) -> int {
		lg_rng ~= lg_rng << 13
		lg_rng ~= lg_rng >> 7
		lg_rng ~= lg_rng << 17
		return int(lg_rng % u64(max(n, 1)))
	}

	// `n` bytes of log lines, numbered so that no two places are alike. Cut anywhere.
	@(private = "file")
	lg_seq: int
	@(private = "file")
	lg_lines :: proc(n: int, allocator := context.temp_allocator) -> string {
		sb := strings.builder_make(0, n + 100, allocator)
		for strings.builder_len(sb) < n {
			lg_seq += 1
			fmt.sbprintf(&sb, "%d %s request %d served\n", lg_seq, "ERROR" if lg_seq % 7 == 0 else "INFO", lg_seq * 31)
		}
		return strings.to_string(sb)[:n]
	}

	@(private = "file")
	lg_append :: proc(p, s: string) {
		f, err := os.open(p, os.O_WRONLY | os.O_APPEND)
		if err != nil {return}
		os.write(f, transmute([]u8)s)
		os.close(f)
	}

	@(private = "file")
	lg_settle :: proc(d: ^Document) {
		if d.idx.th == nil {doc_index_start(d)}
		for !doc_index_done(d) && !doc_index_faulted(d) {thread.yield()}
		for doc_hashes_pending(d) {thread.yield()}
	}

	@(private = "file")
	lg_open :: proc(p: string) -> ^Document {
		d := new(Document)
		doc_open_into(d, p)
		lg_settle(d)
		return d
	}

	@(private = "file")
	lg_close :: proc(d: ^Document) {
		doc_close(d)
		free(d)
	}

	@(private = "file")
	lg_poll :: proc(d: ^Document) -> bool {
		if doc_fault_pending(d) {doc_recover_from_fault(d)}
		doc_pin_poll(d)
		now, changed := watch_poll(d.path, watch_stamp_of(d))
		if changed {doc_take_disk_report(d, now, &lg_t)}
		return changed
	}

	// Everything the document says about its text, against the file and against a new document
	// over it. "" when it is right.
	@(private = "file")
	lg_wrong :: proc(d: ^Document, p: string) -> string {
		if doc_fault_pending(d) {return "a read was refused"}
		disk := mt_read(p)
		if d.modified || i64(len(disk)) != d.disk_stamp.size {return fmt.tprintf("modified %v, %d bytes known of %d", d.modified, d.disk_stamp.size, len(disk))}
		if mt_text(d) != disk {return fmt.tprintf("another text: %d bytes of %d", d.pt.length, len(disk))}
		lg_settle(d)
		n := strings.count(disk, "\n") + 1
		if doc_line_count(d) != n {return fmt.tprintf("%d lines of %d", doc_line_count(d), n)}
		for _ in 0 ..< 12 {
			at := lg_n(len(disk) + 1)
			want := strings.count(disk[:at], "\n") // from 0
			got, exact := doc_line_no_at(d, at)
			if !exact || got != want {return fmt.tprintf("line %d (exact %v) at %d, not %d", got, exact, at, want)}
		}
		if d.fsrc == nil {return ""}
		if base.stride_hash_published(d.shash) != base.stride_count(d.pt.src.len) {return "not every stride has a hash"}
		for k in 0 ..< base.stride_count(d.pt.src.len) {
			b := disk[k * base.SRC_BLOCK:min((k + 1) * base.SRC_BLOCK, d.pt.src.len)]
			if h, _ := base.stride_hash_get(d.shash, k); h != base.stride_hash(transmute([]u8)b) {return fmt.tprintf("the hash of stride %d of %d", k, base.stride_count(d.pt.src.len))}
		}
		// A stream read, as a worker makes it.
		buf := make([]u8, d.pt.src.len, context.temp_allocator)
		if base.src_read(&d.pt.src, 0, buf, stream = true) != len(buf) || string(buf) != disk[:len(buf)] {return "the source, as a worker reads it"}
		return ""
	}

	@(private = "file")
	lg_find :: proc(d: ^Document, q: string) {
		find_open_seeded(d, false, q, true)
		for !find_settled(d) {find_merge(d);time.sleep(time.Millisecond)}
	}

	// The matches of `d`'s search, against a new search.
	@(private = "file")
	lg_find_wrong :: proc(d: ^Document, q: string) -> string {
		for !find_settled(d) {find_merge(d);time.sleep(time.Millisecond)}
		e := lg_open(d.path)
		defer lg_close(e)
		lg_find(e, q)
		if find_total(d) != find_total(e) {return fmt.tprintf("%d matches of %d", find_total(d), find_total(e))}
		for _ in 0 ..< 20 {
			i := lg_n(find_total(e))
			a, _, _ := find_match(d, i)
			b, _, _ := find_match(e, i)
			if a != b {return fmt.tprintf("match %d at %d, not %d", i, a, b)}
		}
		return ""
	}

	@(private = "file")
	LG_SMALL :: 200_000 // from here on a file is read in blocks, in this mode

	log_grow_test :: proc() -> int {
		bad := 0
		defer mt_cleanup()
		was := doc_source_threshold
		doc_source_threshold = LG_SMALL
		defer doc_source_threshold = was
		store := mt_store("grow")
		p := fmt.aprintf("%s\\f\\app.log", store)
		lg_steps_part(&bad, p)
		lg_small_part(&bad, p)
		lg_other_file_part(&bad, p)
		lg_edit_part(&bad, p)
		lg_pieces_part(&bad, p)
		lg_search_part(&bad, p)
		lg_random_part(&bad, p)
		lg_time_part(&bad, p)
		return bad
	}

	// Growths of every size, at and over the edges of a stride.
	@(private = "file")
	lg_steps_part :: proc(bad: ^int, p: string) {
		fmt.println("-- a log that is read in blocks grows --")
		B :: base.SRC_BLOCK
		mt_write(p, lg_lines(5 * B - 7))
		d := lg_open(p)
		mt_chk(bad, d.fsrc != nil && lg_wrong(d, p) == "", "the log is read in blocks")
		edge := 5 * B - 7
		reloads := doc_reload_count
		for n in ([]int{1, 5, 1, 1, B - 1, 1, B, 100, 3 * B - 100, 2 * GROW_WINDOW + 12345, 77}) {
			doc_start(d, false) // reads the first block, and the last one below: both are cached
			one: [1]u8
			base.pt_read(&d.pt, d.pt.length - 1, one[:])
			lg_append(p, lg_lines(n))
			edge += n
			got := lg_poll(d)
			for i := 0; d.grows && i < 1000; i += 1 {lg_poll(d)}
			why := lg_wrong(d, p)
			mt_chk(bad, got && why == "" && base.pt_arena_bytes(&d.pt) == 0 && base.pt_is_original(&d.pt), fmt.tprintf("+%d bytes (%d in the last stride): %d bytes in memory, one piece %v %s", n, edge % B, base.pt_arena_bytes(&d.pt), base.pt_is_original(&d.pt), why))
		}
		mt_chk(bad, doc_reload_count == reloads, "and it was never read again")
		// The source itself takes only what goes on from its last bytes.
		from := d.pt.src.len / B * B
		more := make([]u8, d.pt.src.len - from + 500, context.temp_allocator)
		base.src_read(&d.pt.src, from, more[:len(more) - 500], stream = true)
		more[3] ~= 1
		was := d.pt.src.len
		mt_chk(bad, d.pt.src.len > from && !plat.file_source_grow(d.fsrc, from, more) && plat.file_source_as_source(d.fsrc).len == was && lg_wrong(d, p) == "", "other bytes in its last stride: refused, and nothing changed")
		// Another tab's look at the file, and an edit right after: it is the same file.
		mt_chk(bad, doc_source_fresh(d) == .Ready, "an edit may begin at once")
		lg_close(d)
	}

	@(private = "file")
	lg_small_part :: proc(bad: ^int, p: string) {
		fmt.println("-- a log that was small when it was opened --")
		mt_write(p, lg_lines(50_000))
		d := lg_open(p)
		in_memory := d.fsrc == nil
		append(&d.bookmarks, strings.index_byte(mt_text(d), '\n') + 1)
		mark := d.bookmarks[0]
		why := ""
		switched := 0
		for i in 0 ..< 60 {
			was := d.fsrc != nil
			lg_append(p, lg_lines(10_000))
			lg_poll(d)
			if (d.fsrc != nil) != was {switched += 1}
			if w := lg_wrong(d, p); w != "" && why == "" {why = fmt.tprintf("growth %d: %s", i, w)}
		}
		mt_chk(bad, in_memory && d.fsrc != nil && switched == 1 && why == "", fmt.tprintf("read in blocks from %d bytes on: changed %d time %s", LG_SMALL, switched, why))
		mt_chk(bad, base.pt_arena_bytes(&d.pt) == 0 && d.owned_orig == false && len(d.fv.bytes) == 0, fmt.tprintf("nothing of its %d bytes is in memory", d.pt.length))
		mt_chk(bad, len(d.bookmarks) == 1 && d.bookmarks[0] == mark, "its bookmark is where it was")
		// A growth that is too much for a frame.
		reloads := doc_reload_count
		grow_max = 1_000_000
		defer grow_max = GROW_MAX
		lg_append(p, lg_lines(1_500_000))
		lg_poll(d)
		mt_chk(bad, doc_reload_count == reloads + 1 && lg_wrong(d, p) == "", "a very large growth is left to the worker")
		lg_close(d)

		// With a history it stays in memory: undo needs its text.
		mt_write(p, lg_lines(150_000))
		d = lg_open(p)
		start := mt_text(d)
		start = strings.clone(start)
		doc_start(d, false)
		doc_insert_text(d, transmute([]u8)string("typed "))
		doc_undo(d)
		more := strings.clone(lg_lines(100_000))
		lg_append(p, more)
		lg_poll(d)
		mt_chk(bad, d.fsrc == nil && lg_wrong(d, p) == "" && len(d.redo) == 1, "typed text that was undone: still in memory, and the redo is there")
		doc_redo(d)
		mt_chk(bad, mt_text(d) == strings.concatenate({"typed ", start, more}, context.temp_allocator), "the redo brings it back, with the new lines at the end")
		lg_close(d)
	}

	@(private = "file")
	lg_other_file_part :: proc(bad: ^int, p: string) {
		B :: base.SRC_BLOCK
		fmt.println("-- the file is another one after it grew --")
		// The document has grown three times before each case.
		begin :: proc(p: string) -> ^Document {
			mt_write(p, lg_lines(4 * base.SRC_BLOCK + 100))
			d := lg_open(p)
			for _ in 0 ..< 3 {
				lg_append(p, lg_lines(90_000))
				lg_poll(d)
			}
			return d
		}
		Row :: struct {
			name: string,
			act:  proc(p: string),
		}
		rows := []Row {
			{"rotated by a rename, a new file", proc(p: string) {
					old := fmt.tprintf("%s.1", p)
					os.remove(old)
					plat.file_move(p, old)
					mt_write(p, lg_lines(300))
				}},
			{"rotated, and the new one is longer already", proc(p: string) {
					old := fmt.tprintf("%s.1", p)
					os.remove(old)
					plat.file_move(p, old)
					mt_write(p, lg_lines(900_000))
				}},
			{"cut to nothing, then new lines (copytruncate)", proc(p: string) {
					f, _ := os.open(p, os.O_WRONLY | os.O_TRUNC)
					os.write(f, transmute([]u8)lg_lines(5_000))
					os.close(f)
				}},
			{"cut, and longer again before anybody looked", proc(p: string) {
					f, _ := os.open(p, os.O_WRONLY | os.O_TRUNC)
					os.write(f, transmute([]u8)lg_lines(2_000_000))
					os.close(f)
				}},
			{"one byte changed in what it opened with, and more at the end", proc(p: string) {lg_poke(p, base.SRC_BLOCK + 5, "#");lg_append(p, lg_lines(400))}},
			{"one byte changed in what it grew by, and more at the end", proc(p: string) {lg_poke(p, 6 * base.SRC_BLOCK + 5, "#");lg_append(p, lg_lines(400))}},
			{"the last byte changed, and more at the end", proc(p: string) {lg_poke(p, 4 * base.SRC_BLOCK + 100 + 3 * 90_000 - 1, "#");lg_append(p, lg_lines(400))}},
		}
		for r in rows {
			d := begin(p)
			grew := base.pt_arena_bytes(&d.pt) == 0 && d.fsrc != nil
			r.act(p)
			for _ in 0 ..< 3 {
				lg_settle(d)
				lg_poll(d)
			}
			why := lg_wrong(d, p)
			mt_chk(bad, grew && why == "", fmt.tprintf("%s: the tab shows the file %s", r.name, why))
			// ...and the new one is followed as the old one was.
			lg_append(p, lg_lines(1_000))
			lg_poll(d)
			mt_chk(bad, lg_wrong(d, p) == "", "   and follows it")
			lg_close(d)
		}
		// Changed between a growth and a look at an old place: never a mix of two files.
		d := begin(p)
		lg_poke(p, 6 * B + 5, "#")
		plat.file_source_trim(d.fsrc)
		buf: [16]u8
		base.pt_read(&d.pt, 6 * B, buf[:])
		mt_chk(bad, doc_fault_pending(d), "a changed place in what it grew by is noticed when it is read")
		doc_recover_from_fault(d)
		mt_chk(bad, lg_wrong(d, p) == "", "and the file is read again")
		lg_close(d)
	}

	@(private = "file")
	lg_poke :: proc(p: string, at: int, s: string) {
		f, err := os.open(p, os.O_RDWR)
		if err != nil {return}
		os.seek(f, i64(at), .Start)
		os.write(f, transmute([]u8)s)
		os.close(f)
	}

	@(private = "file")
	lg_edit_part :: proc(bad: ^int, p: string) {
		fmt.println("-- an edit while it is followed --")
		mt_write(p, lg_lines(300_000))
		d := lg_open(p)
		lg_append(p, lg_lines(200_000))
		lg_poll(d)
		disk := strings.clone(mt_read(p))
		// In the middle of what it grew by.
		doc_goto_line(d, doc_line_count(d) - 1000)
		at := d.cursor
		edit_from := doc_source_fresh(d)
		doc_insert_text(d, transmute([]u8)string("MINE\n"))
		typed := strings.concatenate({disk[:at], "MINE\n", disk[at:]})
		mt_chk(bad, edit_from == .Ready && mt_text(d) == typed, "the edit is where the caret was")
		more := strings.clone(lg_lines(5_000))
		lg_append(p, more)
		lg_poll(d)
		mt_chk(bad, d.disk_changed && mt_text(d) == typed, "the file grows: the tab is marked, and its text stays")
		doc_undo(d)
		mt_chk(bad, mt_text(d) == disk, "undo: the text without the edit")
		doc_redo(d)
		mt_chk(bad, mt_text(d) == typed, "redo")
		// Every byte is in the spool: the log may go.
		for i := 0; i < 3000 && !plat.file_source_pinned(d.fsrc); i += 1 {
			doc_pin_poll(d)
			time.sleep(time.Millisecond)
		}
		mt_chk(bad, !plat.file_source_can_grow(d.fsrc), "...and a source that reads that copy cannot grow")
		os.remove(p)
		plat.file_source_trim(d.fsrc)
		mt_chk(bad, plat.file_source_pinned(d.fsrc) && mt_text(d) == typed, "the copy that an edit makes of the original has what it grew by")
		lg_close(d)

		// Typed, saved, and followed on.
		mt_write(p, lg_lines(300_000))
		d = lg_open(p)
		lg_append(p, lg_lines(100_000))
		lg_poll(d)
		doc_start(d, false)
		doc_insert_text(d, transmute([]u8)string("HEAD\n"))
		saved := doc_save(d, p)
		lg_append(p, lg_lines(70_000))
		lg_poll(d)
		why := lg_wrong_saved(d, p)
		mt_chk(bad, saved && why == "", fmt.tprintf("saved, then the file grows: the lines are there %s", why))
		doc_undo(d)
		mt_chk(bad, strings.concatenate({"HEAD\n", mt_text(d)}, context.temp_allocator) == mt_read(p), "undo takes the edit back, and keeps the new lines")
		lg_close(d)
	}

	// lg_wrong for a document that was saved: its hashes are about the original.
	@(private = "file")
	lg_wrong_saved :: proc(d: ^Document, p: string) -> string {
		disk := mt_read(p)
		if mt_text(d) != disk {return fmt.tprintf("another text: %d bytes of %d", d.pt.length, len(disk))}
		if d.modified {return "modified"}
		if doc_line_count(d) != strings.count(disk, "\n") + 1 {return "the number of lines"}
		return ""
	}

	// A growth that is more than one look takes in: a piece in every frame. After EACH of them
	// the tab is a shorter version of the file, right in everything it says.
	@(private = "file")
	lg_pieces_part :: proc(bad: ^int, p: string) {
		fmt.println("-- a growth in pieces --")
		absorb_step = 100_000
		defer absorb_step = ABSORB_STEP
		a := new(App)
		defer free(a)
		a.settings = settings_default()
		reports: [dynamic]Watch_Entry
		defer delete(reports)
		frame :: proc(a: ^App, reports: ^[dynamic]Watch_Entry) {
			clear(reports)
			beside_frame(a, reports)
			for c in reports {
				if a.docs[c.slot] != nil {watch_report_take(a, a.docs[c.slot], c, &lg_t)}
				delete(c.path)
			}
			faults_frame(a)
		}
		open :: proc(a: ^App, p: string, n: int) -> ^Document {
			mt_write(p, lg_lines(n))
			for lg_seq % 7 != 0 {lg_seq += 1}
			d := lg_open(p)
			clear(&a.docs)
			append(&a.docs, d)
			a.active = 0
			return d
		}
		// "" when the text is a part of the file from its start, whole lines of it, and the
		// number of lines, the stamp and the matches are those of this part.
		part_wrong :: proc(d: ^Document, p: string, find: bool) -> string {
			disk, text := mt_read(p), mt_text(d)
			if !strings.has_prefix(disk, text) {return "the text is not the beginning of the file"}
			if len(text) < len(disk) && !strings.has_suffix(text, "\n") {return "a line is cut"}
			if d.modified || d.disk_stamp.size != i64(len(text)) {return "the stamp is not that of the text"}
			for !doc_index_done(d) {time.sleep(time.Millisecond)}
			if doc_line_count(d) != strings.count(text, "\n") + 1 {return "the number of lines"}
			if find {
				for !find_settled(d) {find_merge(d);time.sleep(time.Millisecond)}
				if n := strings.count(text, "ERROR"); find_total(d) != n {return fmt.tprintf("%d matches of %d", find_total(d), n)}
			}
			return ""
		}
		for kind in ([]string{"read in blocks", "with an undone edit", "with a filter", "in memory"}) {
			d := open(a, p, 300_000 if kind != "in memory" else 20_000)
			if kind == "with an undone edit" {
				doc_insert_text(d, transmute([]u8)string("x"))
				doc_undo(d)
			}
			filter := kind == "with a filter"
			if filter {
				lg_find(d, "ERROR")
				d.filter = true
			}
			lg_append(p, lg_lines(1_000_000 if kind != "in memory" else 150_000))
			reloads := doc_reload_count
			lg_poll(d)
			why := ""
			looks := 1
			for d.grows && looks < 100 {
				if w := part_wrong(d, p, filter); w != "" && why == "" {why = fmt.tprintf("look %d: %s", looks, w)}
				frame(a, &reports)
				looks += 1
			}
			if w := part_wrong(d, p, filter); w != "" && why == "" {why = w}
			more := 1_000_000 / 100_000 if kind != "in memory" else 2
			mt_chk(bad, why == "" && mt_text(d) == mt_read(p) && looks >= more && looks <= more + 2 && doc_reload_count == reloads, fmt.tprintf("%s: all of it after %d looks %s", kind, looks, why))
			lg_close(d)
		}

		// The first piece is in, and then:
		Row :: struct {
			name: string,
			act:  proc(p: string),
		}
		rows := []Row {
			{"the file is cut", proc(p: string) {mt_write(p, lg_lines(5_000))}},
			{"another file is there", proc(p: string) {
					os.remove(fmt.tprintf("%s.1", p))
					plat.file_move(p, fmt.tprintf("%s.1", p))
					mt_write(p, lg_lines(2_000_000))
				}},
			{"a byte of the first piece changes", proc(p: string) {lg_poke(p, 350_000, "#");lg_append(p, lg_lines(10))}},
			{"a byte of the text before it changes", proc(p: string) {lg_poke(p, 70_000, "#");lg_append(p, lg_lines(10))}},
			{"it grows on", proc(p: string) {lg_append(p, lg_lines(200_000))}},
		}
		for r in rows {
			for undone in ([]bool{false, true}) {
				d := open(a, p, 300_000)
				if undone {
					doc_insert_text(d, transmute([]u8)string("x"))
					doc_undo(d)
				}
				lg_append(p, lg_lines(1_000_000))
				lg_poll(d)
				first := d.grows
				r.act(p)
				for _ in 0 ..< 40 {
					lg_settle(d)
					frame(a, &reports)
					if !d.grows {lg_poll(d)}
				}
				// With something to redo the tab is not read again: it is marked.
				right := mt_text(d) == mt_read(p) || undone && d.disk_changed
				mt_chk(bad, first && right && !d.modified && !d.grows, fmt.tprintf("%s%s: %s", r.name, ", with a redo" if undone else "", "marked" if d.disk_changed else "the tab shows the file"))
				lg_close(d)
			}
		}

		// An edit between two pieces: right where the caret is, and what comes from the file waits
		// for the person.
		d := open(a, p, 300_000)
		lg_append(p, lg_lines(1_000_000))
		lg_poll(d)
		text := strings.clone(mt_text(d))
		d.cursor, d.anchor = 100, 100
		doc_insert_text(d, transmute([]u8)string("MINE"))
		mine := strings.concatenate({text[:100], "MINE", text[100:]})
		for _ in 0 ..< 5 {frame(a, &reports)}
		mt_chk(bad, len(text) < 500_000 && mt_text(d) == mine && d.disk_changed && !d.grows, "an edit between two pieces: the text and the edit stay, and the tab is marked")
		doc_undo(d)
		mt_chk(bad, mt_text(d) == text, "undo gives the text that was there")
		lg_close(d)
		// A first key asks for all of it before (edit_may_begin), when that is quick.
		d = open(a, p, 300_000)
		lg_append(p, lg_lines(1_000_000))
		lg_poll(d)
		mt_chk(bad, d.grows && doc_source_fresh(d) == .Ready && mt_text(d) == mt_read(p), "a key asks for the rest first")
		lg_close(d)
		// One line that is longer than a piece, of characters of three bytes.
		d = open(a, p, 300_000)
		long := strings.repeat("\u4e2d", 100_000, context.temp_allocator)
		lg_append(p, long)
		lg_poll(d)
		mt_chk(bad, d.grows && (d.pt.length - 300_000) % 3 == 0 && d.pt.length > 390_000, "no character is cut")
		lg_close(d)
		// The one in front first, and one tab for each frame.
		d = open(a, p, 300_000)
		q := fmt.tprintf("%s.2", p)
		mt_write(q, lg_lines(300_000))
		e := lg_open(q)
		append(&a.docs, e)
		a.active = 1
		lg_append(p, lg_lines(400_000))
		lg_append(q, lg_lines(400_000))
		lg_poll(d)
		lg_poll(e)
		dn, en := d.pt.length, e.pt.length
		frame(a, &reports)
		mt_chk(bad, d.pt.length == dn && e.pt.length > en, "of two tabs the one in front goes on")
		for i := 0; i < 20 && (d.grows || e.grows); i += 1 {frame(a, &reports)}
		mt_chk(bad, mt_text(d) == mt_read(p) && mt_text(e) == mt_read(q), "...and then the other one")
		lg_close(d)
		lg_close(e)
		delete(a.docs)
	}

	@(private = "file")
	lg_search_part :: proc(bad: ^int, p: string) {
		fmt.println("-- a search is on --")
		mt_write(p, lg_lines(1_500_000))
		d := lg_open(p)
		lg_find(d, "ERROR")
		why := ""
		for _ in 0 ..< 10 {
			lg_append(p, lg_lines(30_000 + lg_n(100_000)))
			lg_poll(d)
			if w := lg_find_wrong(d, "ERROR"); w != "" && why == "" {why = w}
			if w := lg_wrong(d, p); w != "" && why == "" {why = w}
		}
		mt_chk(bad, why == "" && base.pt_arena_bytes(&d.pt) == 0, fmt.tprintf("ten growths: the matches are those of a new search, nothing in memory %s", why))

		// A growth in the middle of a search on the worker: a copy, and the next one is not.
		plat.file_source_hold(d.fsrc) // as the worker does
		held := !plat.file_source_can_grow(d.fsrc)
		lg_append(p, lg_lines(100_000))
		lg_poll(d)
		in_arena := base.pt_arena_bytes(&d.pt)
		w1 := lg_wrong(d, p)
		plat.file_source_release(d.fsrc)
		lg_append(p, lg_lines(100_000))
		lg_poll(d)
		w2 := lg_wrong(d, p)
		mt_chk(bad, held && in_arena >= 100_000 && w1 == "" && w2 == "" && base.pt_arena_bytes(&d.pt) == in_arena && d.pt.src.len == d.pt.length, fmt.tprintf("while a worker reads: a copy of %d bytes; after it: none %s %s", in_arena, w1, w2))
		mt_chk(bad, lg_find_wrong(d, "ERROR") == "", "and the matches are right")
		mt_chk(bad, plat.file_source_look(d.fsrc) == .Same, "the source stands for the file as it is now")
		// Copies between growths, a short one and one that is longer than a window: each
		// growth is still known for one, and the file is not read again.
		reloads := doc_reload_count
		why = ""
		for n in ([]int{1_000, GROW_WINDOW + 700_000, 300}) {
			lg_append(p, lg_lines(500))
			lg_poll(d)
			plat.file_source_hold(d.fsrc)
			lg_append(p, lg_lines(n))
			lg_poll(d)
			plat.file_source_release(d.fsrc)
			lg_append(p, lg_lines(900))
			lg_poll(d)
			if w := lg_wrong(d, p); w != "" && why == "" {why = w}
		}
		mt_chk(bad, why == "" && doc_reload_count == reloads && d.pt.src.len == d.pt.length, fmt.tprintf("copies and growths in turn: read again %d times %s", doc_reload_count - reloads, why))
		lg_close(d)
	}

	@(private = "file")
	lg_random_part :: proc(bad: ^int, p: string) {
		fmt.println("-- 300 random growths, with searches, edits that are undone, and rewrites --")
		mt_write(p, lg_lines(1_000))
		d := lg_open(p)
		wrong := 0
		first := ""
		grown, copied := 0, 0
		for i in 0 ..< 300 {
			before := base.pt_arena_bytes(&d.pt)
			op := lg_n(40)
			switch op {
			case 0:
				mt_write(p, lg_lines(1 + lg_n(400_000)))
			case 1:
				lg_find(d, "ERROR")
			case 2:
				find_close(d)
			case 3:
				doc_end(d, false)
				doc_insert_text(d, transmute([]u8)string("x"))
				doc_undo(d)
			case 4:
				if d.fsrc != nil {plat.file_source_trim(d.fsrc)}
			case:
				lg_append(p, lg_lines(1 + lg_n(30_000 if op < 35 else 300_000)))
			}
			for _ in 0 ..< 3 {
				lg_settle(d)
				if !lg_poll(d) {break}
				// A tab with a redo is marked when its file is another one: read it again.
				if d.disk_changed {doc_reload(d)}
			}
			if d.find.active {for !find_settled(d) {find_merge(d);time.sleep(time.Millisecond)}}
			w := lg_wrong_saved(d, p) if d.fsrc != nil && d.shash == nil else lg_wrong(d, p)
			if w != "" {
				wrong += 1
				if first == "" {first = fmt.aprintf("step %d, op %d: %s", i, op, w)}
			}
			if base.pt_arena_bytes(&d.pt) > before {copied += 1} else {grown += 1}
			free_all(context.temp_allocator)
		}
		mt_chk(bad, wrong == 0, fmt.tprintf("%d steps are wrong %s (%d with a copy, %d without)", wrong, first, copied, grown))
		lg_close(d)
	}

	@(private = "file")
	lg_time_part :: proc(bad: ^int, p: string) {
		fmt.println("-- time --")
		mt_write(p, lg_lines(40_000_000, context.allocator))
		d := lg_open(p)
		for n in ([]int{1_000, 1_000_000, 50_000_000}) {
			s := lg_lines(n, context.allocator)
			lg_append(p, s)
			delete(s)
			now, _ := watch_poll(d.path, watch_stamp_of(d))
			t0 := time.tick_now()
			doc_take_disk_report(d, now, &lg_t)
			ms := time.duration_milliseconds(time.tick_since(t0))
			fmt.printfln("       +%d bytes: %.1f ms for the first piece, %d bytes in memory", n, ms, base.pt_arena_bytes(&d.pt))
			for i := 0; d.grows && i < 1000; i += 1 {lg_poll(d)}
		}
		mt_chk(bad, lg_wrong(d, p) == "" && base.pt_arena_bytes(&d.pt) == 0, "and it is right")
		lg_close(d)
	}
}
