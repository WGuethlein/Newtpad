// Layer: program -- `gapstest`: rules that a one-line slip can break with nothing
// else in the suite noticing. Each part compares a whole result with one that was
// worked out another way, never with a flag:
//   G1 the tab in front at the save is the tab in front after a restart
//   G2 a new edit after an undo ends the redo list
//   G3 the line count follows undo, redo and a history jump
//   G4 whole word is judged by the bytes on both sides, also at a block border
//   G5 a crash journal with one changed byte is never read as a journal
//   G6 one instance per store: another store's process is not a second launch
// The save at Windows sign-out needs the real window procedure: that is
// tools/drive/questionparity.py, case `endsession`, a row of the sweep.
package main

import "base:intrinsics"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	gp_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	gaps_test :: proc() -> int {
		bad := 0
		gp_active_tab(&bad)
		gp_redo(&bad)
		gp_line_count(&bad)
		gp_whole_word(&bad)
		gp_journal(&bad)
		gp_instance(&bad)
		return bad
	}

	// --- G1 ---------------------------------------------------------------------

	@(private = "file")
	gp_active_tab :: proc(bad: ^int) {
		fmt.println("--- G1: the tab in front comes back in front ---")
		// The saved number counts the tabs session.txt holds, not the slots: an
		// empty first tab and a closed one take a slot and no line.
		for want in 0 ..< 3 {gp_active_case(bad, want, false)}
		for want in 0 ..< 3 {gp_active_case(bad, want, true)}
	}

	@(private = "file")
	GP_FILES := [3]string{"one.txt", "two.txt", "three.txt"}

	@(private = "file")
	gp_active_case :: proc(bad: ^int, want: int, closed_one: bool) {
		root, _ := session_dir()
		paths: [3]string
		for n, i in GP_FILES {
			paths[i] = fmt.tprintf("%s\\gaps-%s", root, n)
			plat.file_write_atomic(paths[i], transmute([]u8)n)
		}
		extra := fmt.tprintf("%s\\gaps-closed.txt", root)
		plat.file_write_atomic(extra, transmute([]u8)string("closed"))

		gp_active_save(bad, paths, extra, want, closed_one)
		front := gp_active_front()
		gp_chk(
			bad,
			front == paths[want],
			fmt.tprintf("%s, %s in front: after a restart %q is in front", "an empty tab and a closed one before" if closed_one else "an empty first tab", GP_FILES[want], front),
		)
	}

	@(private = "file")
	gp_active_save :: proc(bad: ^int, paths: [3]string, extra: string, want: int, closed_one: bool) {
		a: App
		defer app_destroy(&a)
		app_new_scratch(&a)
		if closed_one {app_open_path(&a, extra)}
		for p in paths {app_open_path(&a, p)}
		if closed_one {
			for d, i in a.docs {if d != nil && d.path == extra {app_close(&a, i);break}}
		}
		slot := -1
		for d, i in a.docs {if d != nil && d.path == paths[want] {slot = i}}
		app_activate(&a, slot)
		lines_before := 0
		for d, i in a.docs {if i < slot && d != nil && d.path != "" {lines_before += 1}}
		gp_chk(bad, slot >= 0 && slot != lines_before && session_save(&a), fmt.tprintf("precondition: slot %d is line %d of session.txt", slot, lines_before))
	}

	@(private = "file")
	gp_active_front :: proc() -> string {
		b: App
		defer app_destroy(&b)
		if !session_restore(&b) {return "<no session>"}
		d := app_active(&b)
		return strings.clone(d.path, context.temp_allocator) if d != nil else "<no tab>"
	}

	// --- G2 ---------------------------------------------------------------------

	@(private = "file")
	gp_redo :: proc(bad: ^int) {
		fmt.println("--- G2: a new edit after an undo ends the redo list ---")
		// Every route into an edit. The text before is "AAA BBB" (BBB undone).
		gp_redo_case(bad, "typing", "AAA NEW", proc(d: ^Document) {for r in "NEW" {doc_insert_rune(d, r)}})
		gp_redo_case(bad, "a paste", "AAA NEW", proc(d: ^Document) {doc_insert_text(d, transmute([]u8)string("NEW"))})
		gp_redo_case(bad, "Backspace", "AAA", proc(d: ^Document) {doc_backspace(d)})
		gp_redo_case(bad, "Delete", "AA ", proc(d: ^Document) {
			d.cursor = 0
			d.anchor = 0
			doc_delete_fwd(d)
		})
		gp_redo_case(bad, "a replaced range", "XX ", proc(d: ^Document) {doc_replace_range(d, 0, 3, transmute([]u8)string("XX"))})
		gp_redo_case(bad, "Duplicate Line", "AAA \nAAA ", proc(d: ^Document) {doc_duplicate_lines(d)})
		gp_redo_case(bad, "a batch (Replace All)", "bbb ", proc(d: ^Document) {
			doc_batch_begin(d, .Replace)
			for i in 0 ..< 3 {
				d.anchor, d.cursor = i, i + 1
				doc_replace_sel(d, transmute([]u8)string("b"))
			}
			doc_batch_end(d, 3)
		})
	}

	@(private = "file")
	gp_redo_case :: proc(bad: ^int, name, want: string, edit: proc(d: ^Document)) {
		d := doc_from_content(nil, "", .UTF8)
		defer doc_close(&d)
		doc_insert_text(&d, transmute([]u8)string("AAA "))
		doc_insert_text(&d, transmute([]u8)string("BBB"))
		doc_undo(&d)
		had := len(d.redo)
		edit(&d)
		after := doc_debug_string(&d)
		left := len(d.redo)
		doc_redo(&d)
		again := doc_debug_string(&d)
		gp_chk(bad, had == 1 && after == want, fmt.tprintf("%s: precondition, one state to redo (%d) and then %q (want %q)", name, had, after, want))
		gp_chk(bad, left == 0 && again == want, fmt.tprintf("%s: %d states left to redo, and Redo leaves %q", name, left, again))
	}

	// --- G3 ---------------------------------------------------------------------

	@(private = "file")
	gp_line_count :: proc(bad: ^int) {
		fmt.println("--- G3: the line count follows undo, redo and a history jump ---")
		gp_line_case(bad, "an empty document", "")
		gp_line_case(bad, "five lines and a final newline", "1\n2\n3\n4\n5\n")
		gp_line_case(bad, "five lines, no final newline", "1\n2\n3\n4\n5")
	}

	// What the footer shows, once the count of the original is done.
	@(private = "file")
	gp_lines :: proc(d: ^Document) -> int {
		for i := 0; i < 5000 && !intrinsics.atomic_load(&d.idx.done); i += 1 {time.sleep(time.Millisecond)}
		return doc_line_count(d) if intrinsics.atomic_load(&d.idx.done) else -1
	}

	// The same text opened fresh.
	@(private = "file")
	gp_lines_fresh :: proc(text: string) -> int {
		a: App
		defer app_destroy(&a)
		d := new(Document)
		d^ = doc_from_content(transmute([]u8)strings.clone(text), "", .UTF8)
		app_activate(&a, app_add(&a, d))
		return gp_lines(d)
	}

	@(private = "file")
	gp_line_case :: proc(bad: ^int, name, src: string) {
		a: App
		defer app_destroy(&a)
		d := new(Document)
		d^ = doc_from_content(transmute([]u8)strings.clone(src), "", .UTF8)
		app_activate(&a, app_add(&a, d))
		gp_lines(d)

		wrong, first := 0, ""
		see :: proc(d: ^Document, step: string, wrong: ^int, first: ^string) {
			text := doc_debug_string(d)
			got, want := gp_lines(d), strings.count(text, "\n") + 1
			fresh := gp_lines_fresh(text)
			if got == want && fresh == want {return}
			wrong^ += 1
			if first^ == "" {first^ = fmt.tprintf("; first after %s: it says %d, the text has %d (opened fresh: %d)", step, got, want, fresh)}
		}
		see(d, "the open", &wrong, &first)
		doc_insert_text(d, transmute([]u8)string("x\ny\nz\n"))
		see(d, "an insert of three lines", &wrong, &first)
		doc_insert_text(d, transmute([]u8)string("tail"))
		see(d, "an insert with no newline", &wrong, &first)
		d.anchor, d.cursor = 0, min(d.pt.length, 3)
		doc_backspace(d)
		see(d, "a delete over a newline", &wrong, &first)
		doc_select_all(d)
		doc_replace_sel(d, transmute([]u8)string("one\ntwo"))
		see(d, "a replace of everything", &wrong, &first)
		n := len(d.undo)
		for i in 0 ..< n {
			doc_undo(d)
			see(d, fmt.tprintf("undo %d", i + 1), &wrong, &first)
		}
		back := doc_debug_string(d)
		for i in 0 ..< n {
			doc_redo(d)
			see(d, fmt.tprintf("redo %d", i + 1), &wrong, &first)
		}
		doc_history_goto(d, 1)
		see(d, "a history jump", &wrong, &first)
		doc_history_goto(d, 0)
		see(d, "a jump to the first state", &wrong, &first)
		gp_chk(bad, n == 4 && back == src, fmt.tprintf("%s: precondition, four edits (%d) and undo gives the text back", name, n))
		gp_chk(bad, wrong == 0, fmt.tprintf("%s: %d wrong line counts%s", name, wrong, first))
	}

	// --- G4 ---------------------------------------------------------------------

	@(private = "file")
	gp_whole_word :: proc(bad: ^int) {
		fmt.println("--- G4: whole word at every alignment of the block borders ---")
		// One true match in every 14 bytes, and one that fails on each side. The
		// blocks' borders are fixed offsets, so the text is moved one byte at a
		// time instead: every byte of the pattern stands at every border once.
		UNIT :: "xcat catx cat."
		SIZE :: 3 * SEARCH_BLOCK + 12345
		wrong, runs, want_n := 0, 0, 0
		first := ""
		for case_sens in ([2]bool{false, true}) {
			for shift in 0 ..< len(UNIT) {
				got, want := gp_word_run(UNIT, SIZE, shift, case_sens)
				runs += 1
				want_n = want.n
				if got == want {continue}
				wrong += 1
				if first == "" {first = fmt.tprintf("; first at shift %d: %d matches (hash %x), %d by hand (hash %x)", shift, got.n, got.hash, want.n, want.hash)}
			}
		}
		gp_chk(bad, want_n > 1000 && want_n < MAX_MATCHES, fmt.tprintf("precondition: %d whole words, under the match limit", want_n))
		gp_chk(bad, wrong == 0, fmt.tprintf("%d of %d runs differ from a plain walk of the text%s", wrong, runs, first))
	}

	// A match list as a count and a hash of its offsets.
	@(private = "file")
	Gp_List :: struct {
		n:    int,
		hash: u64,
	}

	@(private = "file")
	gp_list_add :: proc(l: ^Gp_List, at: int) {
		v := u64(at)
		l.n += 1
		l.hash = fnv1a(l.hash, ([^]u8)(&v)[:8])
	}

	@(private = "file")
	gp_word_run :: proc(unit: string, size, shift: int, case_sens: bool) -> (got, want: Gp_List) {
		buf := make([]u8, size)
		for i in 0 ..< size {buf[i] = '-' if i < shift else unit[(i - shift) % len(unit)]}
		got, want = Gp_List{hash = FNV_OFFSET}, Gp_List{hash = FNV_OFFSET}
		word :: proc(c: u8) -> bool {return c >= 'a' && c <= 'z'} // all the pattern has
		for i := 0; i + 3 <= size; i += 1 {
			if buf[i] != 'c' || buf[i + 1] != 'a' || buf[i + 2] != 't' {continue}
			if i > 0 && word(buf[i - 1]) || i + 3 < size && word(buf[i + 3]) {continue}
			gp_list_add(&want, i)
		}
		d := doc_from_content(buf, "", .UTF8) // owns buf
		defer doc_close(&d)
		d.find.case_sens, d.find.whole_word = case_sens, true
		append(&d.find.query, ..transmute([]u8)string("cat"))
		find_open(&d, false)
		find_wait(&d)
		for m in d.find.matches {gp_list_add(&got, m)}
		find_close(&d)
		return
	}

	// --- G5 ---------------------------------------------------------------------

	@(private = "file")
	gp_journal :: proc(bad: ^int) {
		fmt.println("--- G5: a crash journal with one changed byte is refused ---")
		root, _ := session_dir()
		raw := gp_journal_write(bad)
		if raw == nil {return}
		_, whole := emergency_parse(raw)
		gp_chk(bad, whole && len(raw) > size_of(Emerg_Header) + 2 * size_of(Emerg_Rec) + size_of(Emerg_Trailer), fmt.tprintf("precondition: the unchanged journal (%d bytes) is read", len(raw)))

		// The trailer's padding says nothing, so nothing can check it.
		pad := len(raw) - size_of(Emerg_Trailer) + int(offset_of(Emerg_Trailer, _pad))
		taken, first := 0, -1
		for i in 0 ..< len(raw) {
			if i >= pad && i < pad + 4 {continue}
			for bit in ([3]u8{0x01, 0x20, 0x80}) {
				raw[i] ~= bit
				if _, ok := emergency_parse(raw); ok {
					taken += 1
					if first < 0 {first = i}
				}
				raw[i] ~= bit
			}
		}
		gp_chk(bad, taken == 0, fmt.tprintf("%d damaged journals were accepted%s", taken, fmt.tprintf("; first: byte %d of %d (the header is %d bytes)", first, len(raw), size_of(Emerg_Header)) if taken > 0 else ""))
		_, still := emergency_parse(raw)
		gp_chk(bad, still, "the bytes were put back: the journal is read again")
		plat.file_delete(fmt.tprintf("%s\\%s", root, EMERG_FILE))
	}

	@(private = "file")
	gp_journal_write :: proc(bad: ^int) -> []u8 {
		root, _ := session_dir()
		a: App
		defer app_destroy(&a)
		for t in ([2]string{"first text\n", "second text\n"}) {
			app_new_scratch(&a)
			doc_insert_text(app_active(&a), transmute([]u8)t)
		}
		append(&app_active(&a).bookmarks, 0)
		emergency_prepare(&a)
		ok := emergency_write(&a)
		emergency_close()
		raw, rok := plat.file_read_all(fmt.tprintf("%s\\%s", root, EMERG_FILE), context.allocator)
		gp_chk(bad, ok && rok, "precondition: the journal was written")
		return raw if ok && rok else nil
	}

	// --- G6 ---------------------------------------------------------------------

	@(private = "file")
	gp_instance :: proc(bad: ^int) {
		fmt.println("--- G6: one instance per store ---")
		root, _ := session_dir()
		root = strings.clone(root, context.temp_allocator)
		defer os.set_env("NEWTPAD_SESSION_DIR", root)
		claim :: proc(dir: string) -> bool {
			os.set_env("NEWTPAD_SESSION_DIR", dir)
			return plat.instance_claim()
		}
		a := strings.concatenate({root, `\store-a`}, context.temp_allocator)
		b := strings.concatenate({root, `\store-b`}, context.temp_allocator)
		first := claim(a)
		other := claim(b)
		again := claim(a)
		spelled := claim(strings.concatenate({strings.to_upper(root, context.temp_allocator), `\x\..\STORE-A\`}, context.temp_allocator))
		gp_chk(bad, first && other, fmt.tprintf("two stores: each has its own first instance (%v, %v)", first, other))
		gp_chk(bad, !again && !spelled, fmt.tprintf("the same store again, also spelled another way: a second launch (%v, %v)", again, spelled))
	}
}
