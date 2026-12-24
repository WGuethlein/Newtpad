// Layer: program -- tail-follow: a view scrolled to the bottom of a growing file
// stays at the bottom, like `tail -f`.
//
// THE RULE IS THE VIEW'S, NOT THE CARET'S (the owner's known bug 5, audit
// 2026-12-09). It used to be "the caret is at EOF", decided inside
// doc_absorb_append, which got both halves wrong: a user scrolled to the bottom
// with the caret left at the top (where a freshly opened file puts it) never
// followed, and a user who had scrolled up to read something with the caret
// still at EOF was yanked back down on every append, because the caret moved and
// the frame loop scrolls to a caret that moved. Pinned now means "the last row is
// on screen", asked of the same scroll model the scrollbar draws from
// (doc_max_top; filter_max_top in the filter view), so it holds with wrap on
// and in the filter view without a case of its own.
package main

import "base:intrinsics"
import fmt "src:say"
import "core:strings"
import base "src:base"
import plat "src:platform"

// The view is at the bottom: scrolling down would not move it.
//
// `view_rows` is the frame's own row count (frame_doc_resync writes it), so a tab
// that has never been laid out has none and is never pinned -- it has no bottom
// to be at. The grid and full Preview lay out to their own measure and do not
// tail; Split's editor pane does.
doc_tail_pinned :: proc(doc: ^Document, t: ^plat.Text) -> bool {
	if doc == nil || doc.kind != .Text || doc_read_only_view(doc) || doc.view_rows <= 0 {return false}
	if doc_filtering(doc) {
		if filter_row_count(doc) == 0 {return false} // an empty list has no bottom to be at
		// (row, sub-row) against filter_max_top, so a wrapped list pins too (F7).
		mri, moff := filter_max_top(doc, t, doc.view_rows)
		return doc.filter_top > mri || (doc.filter_top == mri && doc.filter_top_off >= moff)
	}
	return doc.top >= doc_max_top(doc, t, doc.view_rows)
}

// The document is taller than the view, so it has a bottom that is not also its
// top. Read from the same scroll model as doc_tail_pinned.
doc_tail_scrollable :: proc(doc: ^Document, t: ^plat.Text) -> bool {
	if doc == nil || doc.view_rows <= 0 {return false}
	if doc_filtering(doc) {
		mri, moff := filter_max_top(doc, t, doc.view_rows)
		return mri > 0 || moff > 0
	}
	return doc_max_top(doc, t, doc.view_rows) > 0
}

// Put the view back at its bottom.
doc_tail_repin :: proc(doc: ^Document, t: ^plat.Text) {
	if doc_filtering(doc) {
		doc.filter_top, doc.filter_top_off = filter_max_top(doc, t, doc.view_rows)
	} else {
		doc.top = doc_max_top(doc, t, doc.view_rows)
	}
}

// The content just changed under the view (an append, or a reload). `was_pinned`
// and `old_len` are what doc_tail_pinned and pt.length said BEFORE the change.
//
// A view that was not pinned is left exactly where it was: doc.top is a byte
// offset and an append never moves an earlier one, and doc_reload_forced keeps
// the offset too. The caret only rides the tail when the view does AND it sat at
// the old end with nothing selected -- the one case where leaving it behind
// would strand it on a line that is no longer the last.
doc_tail_follow :: proc(doc: ^Document, t: ^plat.Text, was_pinned: bool, old_len: int) {
	if doc.pt.length > old_len {doc.tail_grown = true}
	if !was_pinned {return}
	if doc.cursor == old_len && doc.anchor == old_len && !carets_on(doc) { // several stay where they are
		doc.cursor = doc.pt.length
		doc.anchor = doc.cursor
	}
	doc_tail_repin(doc, t)
	// The filter list grows for as long as the search publishes, which on a big
	// tail is over several frames; doc_tail_after_merge keeps it at the bottom.
	doc.tail_follow = true
}

// Around the frame's find_merge: `pinned_before` is doc_tail_pinned read just
// before it. New filter rows arriving from a search an append started keep a
// pinned list at its bottom; a user who scrolled up in the meantime is not pinned
// any more and is left alone. Ends when the search does.
doc_tail_after_merge :: proc(doc: ^Document, t: ^plat.Text, pinned_before: bool) {
	if doc == nil || !doc.tail_follow {return}
	if pinned_before {doc_tail_repin(doc, t)}
	if find_settled(doc) {doc.tail_follow = false}
}

// One external change, reported by the watcher, applied to one document. The
// frame loop's merge calls this and nothing else for it, so tailfollowtest drives
// the same procedure the product runs.
//
// The three-way decision in the middle is the watcher merge's, moved here
// verbatim: a modified buffer is never touched, a pure append is absorbed, and
// anything else is a full reload. Only the pin is new -- read before, applied
// after, whichever branch changed the bytes (both bump `revision`).
//
// WHAT IS NEVER DISCARDED WITHOUT A CHOICE. A reload throws away the tab's text and
// its history, so it is only for a tab with nothing in it that is not in the file:
//   - unsaved edits (d.modified);
//   - the redo list, which can hold text the user typed and undid a moment ago;
//   - the last copy of a file that was deleted (`last_copy`; doc_take_disk_report).
//     Another file at that path is not that file, and only one that is provably the
//     same file, grown, is taken as an append.
// Those tabs are marked. All of it only while the text is Newtpad's to keep
// (doc_text_here): the text of a large file that is not went with the file.
doc_merge_disk_change :: proc(d: ^Document, stamp: plat.File_Stamp, t: ^plat.Text, last_copy := false) {
	pinned, rev, old_len := doc_tail_pinned(d, t), d.revision, d.pt.length
	mark :: proc(d: ^Document, stamp: plat.File_Stamp) {
		d.disk_changed = true
		d.disk_stamp = stamp
		doc_modified_settle(d)
	}
	same_file := plat.file_stamp_has_id(stamp) && plat.file_stamp_has_id(d.disk_stamp) && plat.file_stamp_same_file(stamp, d.disk_stamp)
	if doc_disk_same(d, stamp, last_copy) {
		// The bytes the tab knows, or the text it shows, under a new time.
	} else if d.modified {
		// Never discard the user's edits silently. Mark and let them choose.
		mark(d, stamp)
	} else if last_copy {
		if !same_file || !doc_absorb_append(d, stamp) {mark(d, stamp)}
	} else if doc_hashes_pending(d) && stamp.ok && stamp.size > d.disk_stamp.size {
		// A file source whose stride hashes are still being published (the
		// index's hash pass): a growth cannot be verified yet, and a reload would
		// restart the index and the pass it is waiting for -- on a multi-GB log
		// growing every second, forever. So nothing happens: disk_stamp stays,
		// and the watcher reports the change again on its next poll, by when the
		// pass may be done. A shrink or a rewrite does not wait (it reloads).
	} else if doc_growth_reads_again(d, stamp) && doc_reload(d) {
		// Read in blocks from here on, whatever had been in memory of it.
		d.no_source = d.fsrc == nil
	} else if doc_absorb_append(d, stamp) {
		// Absorbed, and only after proving it was an append (06-01). It set
		// disk_stamp itself, to the bytes it actually took.
	} else if len(d.redo) > 0 && doc_text_here(d) {
		mark(d, stamp)
	} else if !doc_reload(d) {
		d.disk_changed = true
		d.disk_stamp = stamp
	}
	if d.revision != rev {doc_tail_follow(d, t, pinned, old_len)}
}

// A growth that is better read again than put at the end of the text. A log that was small
// when it was opened is in memory whole, and each new line went there too, for as long as
// the program runs; from doc_source_threshold on it is read in blocks like any large file.
// And after a night with the PC asleep a log can have grown by more than a frame may read
// (56 MB take 60 ms): its lines are counted by the worker then.
//
// Only a tab with no history: a reload has nothing to go back to. And only once for a file
// that cannot be read in blocks after all.
GROW_MAX :: 256 * 1024 * 1024

doc_growth_reads_again :: proc(d: ^Document, now: plat.File_Stamp) -> bool {
	if !now.ok || now.size <= d.disk_stamp.size || d.modified || len(d.undo) > 0 || len(d.redo) > 0 {return false}
	if d.fsrc != nil {return now.size - d.disk_stamp.size > grow_max}
	return !d.no_source && d.enc == .UTF8 && !d.had_bom && now.size >= i64(doc_source_threshold) && plat.drive_is_fixed_live(d.path)
}

when NEWTPAD_TESTS {
	grow_max := i64(GROW_MAX) // loggrowtest
} else {
	grow_max :: i64(GROW_MAX)
}

// --- a growth of any size ---------------------------------------------------
//
// ONE FRAME TAKES ABSORB_STEP OF IT, and the next frame goes on: about 8 ms each.
// All of it at once held the window for as long as the reads took, 500 ms for
// 500 MB. The pieces end where a line ends, so no line is on the screen cut in two.
ABSORB_STEP :: 8 * 1024 * 1024

when NEWTPAD_TESTS {
	absorb_step := i64(ABSORB_STEP) // loggrowtest
} else {
	absorb_step :: i64(ABSORB_STEP)
}

// How far this call goes, for a file that had `old` bytes and has `size`.
absorb_until :: proc(r: ^plat.File_Reader, old, size: i64) -> i64 {
	if size - old <= absorb_step {return size}
	cut := old + absorb_step
	buf: [16 * 1024]u8
	if plat.file_reader_read(r, cut - len(buf), buf[:]) != len(buf) {return cut}
	#reverse for b, i in buf {
		if at := cut - len(buf) + i64(i) + 1; b == '\n' && at > old {return at}
	}
	// A very long line: at least not in the middle of a character.
	#reverse for b, i in buf[len(buf) - 4:] {
		if b & 0xC0 == 0x80 {continue}
		return cut - 4 + i64(i) if b >= 0xC0 else cut
	}
	return cut
}

// Does this tab take the next piece now? Not while a worker searches it: the piece would be
// copied into memory for that (doc_grow), and the search is over in a moment. A long one is
// not waited for, the watcher goes on once a second. And not while the text is being
// written or converted (watch_report_take).
@(private = "file")
grow_ready :: proc(d: ^Document) -> bool {
	busy :: proc(s: ^Search) -> bool {return s.th != nil && !intrinsics.atomic_load(&s.done)}
	return !busy(&d.search) && !busy(&d.fcount.s) && watch_report_free(d)
}

// Once per frame, after watcher_take: the next piece of ONE tab, the one in front first. It
// is a report like the watcher's, so everything about it is decided where those are.
grow_frame :: proc(a: ^App, out: ^[dynamic]Watch_Entry) {
	pick := -1
	for d, i in a.docs {
		if d != nil && d.grows && grow_ready(d) && (i == a.active || pick < 0) {pick = i}
	}
	if pick < 0 {return}
	d := a.docs[pick]
	d.grows = false
	seen := watch_stamp_of(d)
	now, changed := watch_poll(d.path, seen)
	// (A file that is not there may be on its way back: the worker looks twice.)
	if changed && now.ok {append(out, Watch_Entry{pick, d.gen, strings.clone(d.path), now, seen})}
}

// The wait of the frame loop meanwhile.
grow_wait_ms :: proc(a: ^App) -> (ms: int, ok: bool) {
	ms = 33
	for d in a.docs {
		if d == nil || !d.grows {continue}
		ok = true
		if grow_ready(d) {return 1, true}
	}
	return
}

// --- is a larger file really the old one, grown? ---------------------------
//
// doc_absorb_append may append [old, new) only if the disk's [0, old) is still
// the buffer. The question is what to compare the disk against.
//
//   - A MEMORY-BACKED buffer (copied at open): pt_read. Its bytes are private and
//     the document is unmodified, so they are the file as it was. IN FULL up to
//     VERIFY_FULL_MAX, which is FILE_SOURCE_THRESHOLD: every document the open
//     copied because it was small is compared byte for byte, so a same-ID in-place rewrite (an
//     ordinary CREATE_ALWAYS save, Python's 'w', .NET WriteAllText) that grows
//     the file is refused wherever it changed a byte. It used to be 1 MB and
//     sampled above that, and a 2.5 MB file whose one changed byte fell between
//     two samples was absorbed as an append: the tab kept the old byte, was not
//     marked modified, and the next edit and save wrote it back over the other
//     program's change. Cost, measured: a full verify of 16 MB
//     from a warm cache is the figure recorded there, paid only when the file
//     GREW and at most once per watcher poll (WATCH_INTERVAL_MS), however fast
//     the file grows -- the poll coalesces growth. Above FILE_SOURCE_THRESHOLD a
//     memory-backed buffer is one the open copied off a volume a file source
//     refuses, or transcoded; it keeps the head, the tail and VERIFY_SAMPLES
//     sampled regions (verify_regions), because reading a multi-GB file over SMB
//     once a second is not a price to pay for a log.
//   - A FILE SOURCE (doc.vsnap != nil): NEVER pt_read. The source reads the file
//     itself, so comparing it with the disk compares the file with itself --
//     vacuously equal -- and its cache would serve old blocks beside new ones: a
//     splice. The witness is the bytes captured at open (verify_snap_capture
//     copies the regions into private memory while they still describe the file
//     the buffer was built from) and the stride hashes, which the growth WAITS
//     for (doc_hashes_pending) until the index's hash pass has published all.
//
// Memory for a file source: two VERIFY_EDGE edges plus VERIFY_SAMPLES samples
// of VERIFY_SAMPLE bytes = 128 KB + 128 KB = 256 KB, one allocation, only for
// files of FILE_SOURCE_THRESHOLD (16 MB) or more -- at most 1.6% of the file.
// Cost per growth: the same 256 KB read and compared, about 100 us warm.
VERIFY_FULL_MAX :: plat.FILE_SOURCE_THRESHOLD
// The full compare's chunk: two buffers of this, never two of the file.
VERIFY_CHUNK :: 256 * 1024
VERIFY_EDGE :: 64 * 1024
VERIFY_SAMPLE :: 16 * 1024
VERIFY_SAMPLES :: 8

Verify_Region :: struct {
	off, len: int,
}

// The regions checked in a document of `L` bytes: [0] the head, [1] the tail,
// then VERIFY_SAMPLES samples at deterministic offsets (L - s) * i / 9. Spread
// evenly, so a rewrite that moves or inserts anything shifts every sample after
// it; deterministic, so a test can place a change inside one, or between two.
@(optimization_mode = "favor_size")
verify_regions :: #force_no_inline proc(L: int) -> (r: [2 + VERIFY_SAMPLES]Verify_Region) {
	e := min(VERIFY_EDGE, L)
	r[0] = {0, e}
	r[1] = {L - e, e}
	s := min(VERIFY_SAMPLE, L)
	for i in 1 ..= VERIFY_SAMPLES {
		r[1 + i] = {(L - s) * i / (VERIFY_SAMPLES + 1), s}
	}
	return
}

// What a file-source document's file looked like at open, region by region. `len`
// is the document length the samples were placed against; the tail region is
// moved to the new end after every absorb. len < 0: the capture itself faulted,
// so nothing can be verified and every growth reloads.
Verify_Snap :: struct {
	len:  int,
	regs: [2 + VERIFY_SAMPLES]Verify_Region,
	data: []u8, // region i's bytes at verify_slot(i), capacity per verify_slot_cap
}

@(private = "file")
verify_slot_cap :: proc(i: int) -> int {return VERIFY_EDGE if i < 2 else VERIFY_SAMPLE}

@(private = "file")
verify_slot :: proc(i: int) -> int {
	if i < 2 {return i * VERIFY_EDGE}
	return 2 * VERIFY_EDGE + (i - 2) * VERIFY_SAMPLE
}

// Captured through the source's own read, a stream read checked like any other.
// A short read means the capture itself failed, and so does no memory for it. nil: not
// even that could be noted.
@(optimization_mode = "favor_size")
verify_snap_capture :: proc(src: ^base.Source) -> ^Verify_Snap {
	s := new(Verify_Snap)
	if s == nil {return nil}
	s.len = src.len
	s.regs = verify_regions(src.len)
	s.data = make([]u8, 2 * VERIFY_EDGE + VERIFY_SAMPLES * VERIFY_SAMPLE)
	if len(s.data) == 0 {
		s.len = -1
		return s
	}
	for g, i in s.regs {
		dst := s.data[verify_slot(i):][:g.len]
		if base.src_read(src, g.off, dst, stream = true) != g.len {s.len = -1}
	}
	return s
}

verify_snap_free :: proc(s: ^^Verify_Snap) {
	if s^ == nil {return}
	delete(s^.data)
	free(s^)
	s^ = nil
}

// After an absorb of `chunk`: the tail region moves to the new end, so the
// bytes just absorbed are checked on the next growth too.
@(optimization_mode = "favor_size")
verify_snap_absorbed :: proc(doc: ^Document, chunk: []u8) {
	s := doc.vsnap
	if s == nil {return}
	if !doc_is_file_backed(doc) {
		verify_snap_free(&doc.vsnap)
		return
	}
	if s.len < 0 {return}
	L := doc.pt.length
	e := min(VERIFY_EDGE, L)
	slot := s.data[verify_slot(1):][:VERIFY_EDGE]
	old_tail := slot[:s.regs[1].len]
	// The new tail is the last `e` bytes of (old tail ++ chunk).
	tmp := make([]u8, len(old_tail) + len(chunk), context.temp_allocator)
	if len(tmp) == 0 { // no memory: this witness is of no use for the next growth
		s.len = -1
		return
	}
	copy(tmp, old_tail)
	copy(tmp[len(old_tail):], chunk)
	copy(slot, tmp[len(tmp) - e:])
	s.regs[1] = {L - e, e}
}

// THE STRIDE HASHES are the file source's witness. The
// index worker's hash pass hashes every 64 KB stride of the original after the
// line count (doc.shash), each held to the first read anyone made of it, so
// they are a witness that is not the file. A growth checks VERIFY_HASH_SAMPLES of the published
// strides plus the first and the last -- ALL of them when there are no more than
// that -- and the set ROTATES: growth g checks strides first + i * step with
// first = g mod step, step = ceil(published / VERIFY_HASH_SAMPLES), so every
// published stride is checked once in every `step` growths (10 at 20 MB, 32 at
// 63 MB, 512 at 1 GB). A log that keeps growing is therefore checked everywhere,
// a sweep at a time.
//
// It used to check EVERY published stride up to 64 MB, and that cost the main
// thread 12-14 ms per growth of a 63 MB tailed log in a release build (the whole
// prefix re-read and re-hashed, once a second for as long as the log grows),
// against ~0.1 ms for the witness before the hashes existed. A sweep is ~2 MB
// of reads and hashes per growth at any size: a merge measured ~0.5 ms in
// release at 20 MB, 63 MB and 1 GB (the project notes has the numbers; 64 samples
// measured 0.9-1.0 ms, at the budget, so it is 32).
//
// HONEST LIMIT, above VERIFY_HASH_SAMPLES strides (2 MB): a same-ID rewrite
// that changes bytes only in strides this growth did not sample, and appends,
// is absorbed as an append; a later growth's sweep reaches the stride and
// reloads. What that costs: a FILE SOURCE re-verifies every block it fills
// against the same hashes, so a read of the changed stride goes hard and a clean
// document reloads; the absorb never runs before every hash is published
// (doc_absorb_append waits, then falls back). A large COPIED document (off a
// volume a file source refuses) keeps the old bytes until the sweep reaches
// them -- it has no hashes, only the head, tail and samples.
VERIFY_HASH_SAMPLES :: 32

// Is the disk's [0, old) still this document's? `r` is the handle the absorb
// will read the new bytes through.
@(optimization_mode = "favor_size")
doc_verify_prefix :: proc(doc: ^Document, r: ^plat.File_Reader, old: int) -> bool {
	if old == 0 {return true}
	// This growth's number: what the rotating checks below are offset by.
	doc.verify_sweep += 1
	if s := doc.vsnap; s != nil {
		if s.len < 0 {return false}
		disk := make([]u8, VERIFY_EDGE, context.temp_allocator)
		if len(disk) == 0 {return false} // no memory to look: not proven
		for g, i in s.regs {
			if g.off + g.len > old {return false} // cannot happen while lengths only grow
			if plat.file_reader_read(r, i64(g.off), disk[:g.len]) != g.len {return false}
			if string(disk[:g.len]) != string(s.data[verify_slot(i):][:g.len]) {return false}
		}
		return verify_against_hashes(doc, r, old) && verify_absorbed(doc, r, old)
	}
	if old <= VERIFY_FULL_MAX {
		return verify_against_buffer(doc, r, {{0, old}})
	}
	regs := verify_regions(old)
	return verify_against_buffer(doc, r, regs[:]) && verify_against_hashes(doc, r, old) && verify_absorbed(doc, r, old)
}

// The original's strides against the hashes taken on the index's first scan.
// True when there is nothing to check (no witness, nothing published yet): the
// other checks are the floor, and refusing here would reload a large log on
// every growth until its index finished.
@(private = "file")
verify_against_hashes :: proc(doc: ^Document, r: ^plat.File_Reader, old: int) -> bool {
	hs := doc.shash
	if hs == nil {return true}
	B :: base.SRC_BLOCK
	L := doc.pt.src.len // the original's length: what the hashes were sized for
	if base.stride_count(L) != len(hs.h) {return true}
	n := base.stride_hash_published(hs)
	if n == 0 {return true}
	buf := make([]u8, B, context.temp_allocator)
	if len(buf) == 0 {return false}
	one :: proc(r: ^plat.File_Reader, hs: ^base.Stride_Hashes, buf: []u8, k, L, old: int) -> bool {
		s := k * B
		e := min(s + B, L)
		if e > old {return false} // the prefix is shorter than the original: not a growth of it
		if plat.file_reader_read(r, i64(s), buf[:e - s]) != e - s {return false}
		want, _ := base.stride_hash_get(hs, k)
		return base.stride_hash(buf[:e - s]) == want
	}
	if n <= VERIFY_HASH_SAMPLES {
		for k in 0 ..< n {if !one(r, hs, buf, k, L, old) {return false}}
		return true
	}
	// The sweep: this growth's share of what is published, the first and the
	// last stride always, and the next growth the next share.
	step := (n + VERIFY_HASH_SAMPLES - 1) / VERIFY_HASH_SAMPLES
	first := doc.verify_sweep % step
	if !one(r, hs, buf, 0, L, old) || !one(r, hs, buf, n - 1, L, old) {return false}
	for k := first; k < n; k += step {
		if !one(r, hs, buf, k, L, old) {return false}
	}
	return true
}

// Which strides growth number `sweep` checks, for a test that must place a
// change inside (or outside) one growth's share. The same arithmetic as above.
verify_sweep_hits :: proc(n, sweep, k: int) -> bool {
	if n <= VERIFY_HASH_SAMPLES || k == 0 || k == n - 1 {return true}
	step := (n + VERIFY_HASH_SAMPLES - 1) / VERIFY_HASH_SAMPLES
	return k % step == sweep % step
}

// The bytes absorbed since open, [L, old): they live in the add arena -- private,
// what was read from the disk when they arrived -- so pt_read is a true witness
// for them even while the original is the file itself. In full up to
// VERIFY_ABSORBED_FULL_MAX; above it the two edges and VERIFY_SAMPLES samples
// that move with every growth (shifted by the growth count within their
// spacing), so a log tailed for days does not re-compare everything it ever
// absorbed on every growth -- it used to, up to 16 MB of it, which was the other
// half of the 12-14 ms.
VERIFY_ABSORBED_FULL_MAX :: 256 * 1024

@(private = "file")
verify_absorbed :: proc(doc: ^Document, r: ^plat.File_Reader, old: int) -> bool {
	L := doc.pt.src.len
	if old <= L {return true}
	span := old - L
	if span <= VERIFY_ABSORBED_FULL_MAX {return verify_against_buffer(doc, r, {{L, span}})}
	regs := verify_regions(span)
	gap := (span - regs[2].len) / (VERIFY_SAMPLES + 1)
	shift := doc.verify_sweep % max(gap, 1)
	for &g, i in regs {
		if i >= 2 {g.off -= shift}
		g.off += L
	}
	return verify_against_buffer(doc, r, regs[:])
}

@(private = "file")
@(optimization_mode = "favor_size")
verify_against_buffer :: proc(doc: ^Document, r: ^plat.File_Reader, regs: []Verify_Region) -> bool {
	most := 0
	for g in regs {most = max(most, g.len)}
	most = min(most, VERIFY_CHUNK)
	disk := make([]u8, most, context.temp_allocator)
	mine := make([]u8, most, context.temp_allocator)
	if len(disk) != most || len(mine) != most {return false}
	for g in regs {
		for at := g.off; at < g.off + g.len; at += most {
			n := min(most, g.off + g.len - at)
			if plat.file_reader_read(r, i64(at), disk[:n]) != n {return false}
			if base.pt_read(&doc.pt, at, mine[:n]) != n || base.pt_faulted(&doc.pt) {return false}
			if string(disk[:n]) != string(mine[:n]) {return false}
		}
	}
	return true
}

// The whole of what the frame loop does with one reported change to `d`, in its
// order. A proc so csvedittest and tailfollowtest drive the sequence the product
// runs rather than a copy of it.
//
//  1. AN OPEN GRID CELL STAYS OPEN: another program's write is not the user's "I am
//     done", and they go on typing. Rows added to a clean tab are absorbed around it.
//     Before anything that would read the file again, what is typed so far is written
//     (table_edit_flush): that makes the tab modified, which sends the merge down its
//     MODIFIED branch -- nothing is reloaded, disk_changed is set and the user chooses.
//     With nothing typed the reload goes ahead, and the cell stays open if its line is
//     still the same (table_edit_reread).
//  2. Modified / wait / append / reload, and the tail-follow pin
//     (doc_merge_disk_change). There used to be a step between: off the mapping
//     (doc_detach_mapping), while it still held the file against truncation.
//     Nothing maps a file since the block-read swap.
doc_take_disk_change :: proc(d: ^Document, stamp: plat.File_Stamp, t: ^plat.Text, last_copy := false) {
	if d.table_editing && !d.modified && !last_copy {
		if doc_hashes_pending(d) && stamp.ok && stamp.size > d.disk_stamp.size {return} // as the merge: reported again
		pinned, rev, old_len := doc_tail_pinned(d, t), d.revision, d.pt.length
		if doc_absorb_append(d, stamp) {
			if d.revision != rev {doc_tail_follow(d, t, pinned, old_len)}
			return
		}
	}
	if !d.modified {table_edit_flush(d)}
	// Writing the cell can have read the file again already (doc_source_fresh).
	if !d.disk_changed && plat.file_stamp_same(stamp, d.disk_stamp) {return}
	open := d.table_editing
	cell := table_cell_take(d)
	doc_merge_disk_change(d, stamp, t, last_copy)
	table_cell_put(d, &cell)
	if open {table_edit_reread(d)}
}

// One report of the watcher about `d`'s file: what the frame loop does with it.
// Returns whether the session must be written again.
//
// A FILE THAT IS GONE is reported once, not once a second: from then on the watcher
// is told that the tab knows (watch_stamp_of). "Gone" is also what a network share
// says when it drops for a moment. So a file that is there again with the stamp the
// tab last saw is the same file, and nothing happened to it: no merge -- which would
// reload the tab and drop its undo history, or mark an edited one as changed on
// disk -- and a text that an undo could not call saved while the file was away is
// judged again.
//
// ANOTHER file at that path is another matter: this tab was the last copy of the old
// one, so the new one does not replace it (doc_merge_disk_change, disk_remade_notice).
doc_take_disk_report :: proc(d: ^Document, stamp: plat.File_Stamp, t: ^plat.Text) -> (changed: bool) {
	if !stamp.ok {
		changed = !d.disk_gone
		d.disk_gone = true
		return
	}
	was_gone := d.disk_gone
	last_copy := was_gone && doc_unsaved(d) // asked before the flag goes
	d.disk_gone = false
	if plat.file_stamp_same(stamp, d.disk_stamp) {
		if was_gone && d.modified {
			doc_modified_settle(d)
			if d.modified {doc_disk_same(d, stamp, true)} // a tab built from a backup
		}
		return was_gone
	}
	doc_take_disk_change(d, stamp, t, last_copy)
	return true
}

// Does the file hold bytes that this tab knows? True for two answers, and then the
// tab has the new stamp, is not marked, and keeps its history:
//
//   - the bytes Newtpad last read from it or wrote to it: a touch, a sync program, a
//     deleted file that was put back. Nothing changed; an edited tab stays edited;
//   - bytes that read as exactly the text of the tab: that text is saved now, whoever
//     wrote it.
//
// The size decides first wherever it can, so a log that grows is not read here. `keep`
// says that the tab has something to lose (as unsaved edits and a redo list do by
// themselves): only then is a file of FILE_SOURCE_THRESHOLD or more compared, because
// the alternative for it is a reload, which costs nothing.
doc_disk_same :: proc(d: ^Document, now: plat.File_Stamp, keep := false) -> bool {
	if !now.ok || d.path == "" || d.recovered || d.src_damaged {return false}
	// A text that is still read from the file needs that very file, not its twin.
	if !doc_text_here(d) {
		if !plat.file_stamp_has_id(now) || !plat.file_stamp_has_id(d.disk_stamp) || !plat.file_stamp_same_file(now, d.disk_stamp) {return false}
	}
	known := d.disk_hash_ok && now.size == d.disk_hash_size
	if !d.modified && !keep && now.size != d.disk_stamp.size {return false}
	if d.enc == .UTF8 && !known && now.size != i64(d.pt.length + (3 if d.had_bom else 0)) {return false}

	same_text := false
	hash: u64
	if now.size >= plat.FILE_SOURCE_THRESHOLD {
		if !(keep || d.modified || len(d.redo) > 0) || !doc_disk_is_text_large(d, now) {return false}
		same_text = true
	} else {
		raw, t, ok := doc_disk_text(d, now)
		if !ok {return false}
		hash = base.disk_hash_bytes(raw)
		same_text = doc_text_equal(d, 0, t.text) && len(t.text) == d.pt.length
		// The byte that is no text goes with the version of the file it is in.
		if same_text {d.odd, d.odd_byte, d.form_unknown = t.odd, t.odd_byte, false}
		if !same_text && !(known && hash == d.disk_hash) {return false}
	}
	if same_text {
		if doc_text_here(d) {
			// What the open saw of the file is no witness for this one (doc_save_err).
			verify_snap_free(&d.vsnap)
			d.shash = nil
		}
		doc_saved_mark(d)
		d.disk_hash, d.disk_hash_size = hash, now.size
		d.disk_hash_ok = now.size < plat.FILE_SOURCE_THRESHOLD
	}
	d.disk_stamp = now
	d.disk_changed, d.disk_gone = false, false
	doc_modified_settle(d)
	return true
}

// The file as this tab reads it: `raw` its first now.size bytes, `t` the same
// without the byte order mark and decoded. Both temp-allocated. Not ok when it cannot
// be read, is shorter than that, has no mark where the tab has one, is large, or when
// there is no memory for it.
doc_disk_text :: proc(d: ^Document, now: plat.File_Stamp) -> (raw: []u8, t: base.Decoded, ok: bool) {
	if !now.ok || now.size >= plat.FILE_SOURCE_THRESHOLD {return}
	b, rok := plat.file_read_all(d.path, context.temp_allocator)
	if !rok || i64(len(b)) < now.size {return}
	raw = b[:now.size]
	bom: [3]u8
	n := base.encoding_bom(bom[:], d.enc, d.had_bom)
	if len(raw) < n || string(raw[:n]) != string(bom[:n]) {return}
	t, ok = base.decode_to_utf8(raw, d.enc, n, context.temp_allocator)
	return
}

// Is `text` what the tab holds at `at`? False when a read of the original failed.
doc_text_equal :: proc(d: ^Document, at: int, text: []u8) -> bool {
	if at + len(text) > d.pt.length {return false}
	buf := make([]u8, min(len(text), SAVE_CHUNK), context.temp_allocator)
	for i := 0; i < len(text); {
		n := base.pt_read(&d.pt, at + i, buf[:min(len(buf), len(text) - i)])
		if n <= 0 || string(buf[:n]) != string(text[i:][:n]) {return false}
		i += n
	}
	return !base.pt_faulted(&d.pt)
}

// The same question for a large UTF-8 file, through a reader. Up to what a backup can
// hold: more is not worth the wait on this thread.
@(private = "file")
doc_disk_is_text_large :: proc(d: ^Document, now: plat.File_Stamp) -> bool {
	skip := 3 if d.had_bom else 0
	if d.enc != .UTF8 || now.size != i64(d.pt.length + skip) || now.size > BACKUP_MAX {return false}
	r, s, ok := plat.file_reader_open(d.path)
	if !ok {return false}
	defer plat.file_reader_close(&r)
	if s.size < now.size {return false}
	buf := make([]u8, SAVE_CHUNK, context.temp_allocator)
	if skip > 0 && (plat.file_reader_read(&r, 0, buf[:3]) != 3 || string(buf[:3]) != "\xef\xbb\xbf") {return false}
	for at := 0; at < d.pt.length; {
		n := plat.file_reader_read(&r, i64(at + skip), buf[:min(len(buf), d.pt.length - at)])
		if n <= 0 || !doc_text_equal(d, at, buf[:n]) {return false}
		at += n
	}
	return true
}

// A file that was gone is there again, and it is another one: say so, with both ways
// on. After doc_take_disk_report. Not for a tab the user edited -- the footer says that
// its file changed, and "the old text" would be wrong. An Error, because an Info goes
// after seconds and the file can come back while nobody looks (a log that rotates at
// night). "Keep the old text" only closes the card: the tab is marked, its backup
// stays, and a save asks before it writes over the new file.
disk_remade_notice :: proc(a: ^App, d: ^Document) {
	if !d.disk_changed || doc_edited(d) {return}
	msg := fmt.tprintf("%s was deleted and made again. This tab shows the old text.", doc_display_name(d))
	notice_clear_for(a, .File_Remade, d.gen)
	notice_error(a, msg, .File_Remade, {{"Show the new file", .Reload, ""}, {"Keep the old text", .None, ""}}, d.gen)
}

// Every frame: a card whose tab was read again, saved or found equal, or whose file is
// gone again, says nothing true any more. No I/O.
//
// It also ends the frame for edit_may_begin: the next one shows the new text.
disk_remade_settle :: proc(a: ^App) {
	a.edits_dropped = false
	stale :: proc(a: ^App, gen: u64) -> bool {
		for d in a.docs {if d != nil && d.gen == gen {return !d.disk_changed || d.disk_gone}}
		return true
	}
	for i := len(a.notice_wait) - 1; i >= 0; i -= 1 {
		w := a.notice_wait[i]
		if w.id == .File_Remade && stale(a, w.gen) {
			delete(w.text)
			ordered_remove(&a.notice_wait, i)
		}
	}
	if a.notice != "" && a.notice_id == .File_Remade && stale(a, a.notice_gen) {notice_next(a)}
}

// --- what a reload keeps ---------------------------------------------------
//
// doc_reload_forced rebuilds the Document from a fresh doc_open, which zeroes
// everything. On the tail-follow path that rebuild is routine -- a BOM, a UTF-16
// or CP1252 log, or a rewrite all take it on every change -- so what it drops,
// the user loses once a second. What survives:
//
//   - the find bar: open/closed, mode, query, replacement, the three toggles,
//     which field has focus. The search RE-RUNS on the new bytes, without the
//     auto-jump, and the match that was current is made current again if one
//     still starts at the same offset (find_rerun_after_reload);
//   - the filter view, and its scroll row (clamped to the new list);
//   - bookmarks, ALL of them or NONE: kept only when the new text is
//     byte-identical to the old from offset 0 through the end of the last
//     bookmarked line (doc_reload_bookmarks_keep). A bookmark is an offset, and
//     after a rewrite or a rotation an offset that is still a line start names a
//     DIFFERENT line -- a confident wrong answer, which is worse than none. The
//     first version kept every offset that was still a line start and was exactly
//     that. The compare is capped at RELOAD_BOOKMARK_CAP; past it they are
//     dropped rather than guessed at. No notice says so: none exists for lost
//     bookmarks, and this path has no App to raise one on (owed);
//   - horizontal scroll, the view's measured size, the tab's `gen` (the watcher
//     matches reports by it), and whether the file has grown before.
//
// Position (caret, selection, top) and the view mode were already kept by
// doc_reload_forced itself; a pinned view is re-pinned by doc_tail_follow.
// Undo history is deliberately NOT kept: it describes a buffer that is gone.
Reload_Carry :: struct {
	find:       Find,
	filter:     bool,
	// The top row as a LINE START (and the Gap rows above it), not a row index:
	// the re-run rebuilds the rows, and under context lines an index into the old
	// ones names a different line in the new (filter_top_ref / filter_top_resolve).
	filter_top_line: int,
	filter_top_back: int,
	bookmarks:  [dynamic]int,
	// The old text from 0 through the end of the last bookmarked line, which the
	// new text must reproduce exactly for the bookmarks to survive. nil = drop.
	bm_prefix:  []u8,
	current_at: int, // offset of the current match, -1 = none
	h_scroll:   int,
	view_cols:  int,
	view_rows:  int,
	snap_cols:  int,
	gen:        u64,
	waited:     int,
	// The tab's backup number: it is the TAB's for as long as it is open. A tab that
	// was unsaved and then reloaded may still have a backup file on disk; without
	// its number nothing could tell that the file is this tab's, and stale, and
	// after a crash it came back as a second, Recovered tab. The number only:
	// `backup_good` starts false, so nothing names the old text as this tab's.
	backup_slot: int,
	tail_grown: bool,
	// The HTML reader's consent for this tab's images from the internet: per tab
	// for the session, and a reload of the file keeps it.
	remote_ok:  bool,
}

// Move what survives out of `doc`, leaving it nothing doc_close would free twice.
doc_reload_carry_take :: proc(doc: ^Document) -> (c: Reload_Carry) {
	f := &doc.find
	c.current_at = -1
	if at, _, ok := find_current_match(doc); ok {c.current_at = at}
	// The settings, not the results: the view and `current` belong to a search
	// over bytes that are about to be freed, and keeping them would be the
	// stale-index shape the project notes calls Shape B.
	c.find = Find {
		active       = f.active,
		replace_mode = f.replace_mode,
		field        = f.field,
		regex        = f.regex,
		case_sens    = f.case_sens,
		whole_word   = f.whole_word,
		show_context = f.show_context,
		all          = f.all,
		hide         = f.hide,
		owed         = f.owed, // it ends there, with a word (replace_all_tick)
		query        = f.query,
		replace      = f.replace,
		fstate       = f.fstate,
		bad          = f.bad,
		good         = f.good,
		text_keys    = f.text_keys,
		history      = f.history,
		current      = -1,
		last_current = -1,
	}
	f.query, f.replace, f.good, f.history, f.hide = {}, {}, {}, {}, {}
	c.find.owed.search = max(u64) // no search of the new text has this number
	// The text's own history goes with the old text, so its order against the fields'
	// goes too: what was typed in Find stays, and is all there is to take back.
	for &s in c.find.history.undo {s.at = 0}
	for &s in c.find.history.redo {s.at = 0}
	clear(&c.find.history.replaced)
	c.filter = doc.filter
	c.filter_top_line, c.filter_top_back, _ = filter_top_ref(doc)
	c.bookmarks, doc.bookmarks = doc.bookmarks, nil
	if len(c.bookmarks) > 0 {
		last := c.bookmarks[len(c.bookmarks) - 1]
		if last < RELOAD_BOOKMARK_CAP {
			// Through the last bookmarked line's '\n' (or the old end, if that line
			// had none), scanning no further than the cap allows.
			e := base.pt_line_end_cap(&doc.pt, last, RELOAD_BOOKMARK_CAP - last)
			span := min(e + 1, doc.pt.length)
			if span <= RELOAD_BOOKMARK_CAP {
				c.bm_prefix = make([]u8, span)
				if base.pt_read(&doc.pt, 0, c.bm_prefix) != span || base.pt_faulted(&doc.pt) {
					delete(c.bm_prefix)
					c.bm_prefix = nil
				}
			}
		}
	}
	c.h_scroll = doc.h_scroll
	c.view_cols, c.view_rows, c.snap_cols = doc.view_cols, doc.view_rows, doc.snap_cols
	c.gen, c.waited = doc.gen, doc.waited
	c.backup_slot = doc.backup_slot
	c.tail_grown = doc.tail_grown
	when HTML_VIEW {c.remote_ok = doc.html != nil && doc.html.remote_ok}
	return
}

doc_reload_carry_put :: proc(doc: ^Document, c: ^Reload_Carry) {
	doc.gen, doc.waited = c.gen, c.waited
	doc.backup_slot = c.backup_slot
	doc.tail_grown = c.tail_grown
	when HTML_VIEW {if c.remote_ok && doc_reader(doc) == .Html {html_view_ensure(doc).remote_ok = true}}
	doc.h_scroll = c.h_scroll
	doc.view_cols, doc.view_rows, doc.snap_cols = c.view_cols, c.view_rows, c.snap_cols

	delete(doc.bookmarks) // a fresh doc_open has none; freed rather than assumed
	doc.bookmarks = c.bookmarks
	c.bookmarks = nil
	if !doc_reload_bookmarks_keep(doc, c.bm_prefix) {clear(&doc.bookmarks)}
	delete(c.bm_prefix)
	c.bm_prefix = nil

	find_fields_free(&doc.find)
	doc.find = c.find
	c.find = {}
	doc.filter = c.filter && doc.find.active
	find_rerun_after_reload(doc, c.current_at)
	if doc.filter {
		top := filter_top_resolve(doc, c.filter_top_line, c.filter_top_back) if c.filter_top_line >= 0 else 0
		doc.filter_top = clamp(top, 0, doc_filter_max_top(doc, max(1, doc.view_rows)))
	}
}

// How much old text a reload will compare to keep bookmarks. A log's bookmarks
// sit near its top or near its tail; past this the copy and the compare would
// cost a frame, and the answer on a file that big is "drop them".
RELOAD_BOOKMARK_CAP :: 4 << 20

// The new buffer starts with exactly `prefix`. nil (nothing to compare, or the
// old text was not captured) is "no".
doc_reload_bookmarks_keep :: proc(doc: ^Document, prefix: []u8) -> bool {
	if prefix == nil || doc.pt.length < len(prefix) {return false}
	now := make([]u8, len(prefix))
	defer delete(now)
	if base.pt_read(&doc.pt, 0, now) != len(now) || base.pt_faulted(&doc.pt) {return false}
	return string(now) == string(prefix)
}
