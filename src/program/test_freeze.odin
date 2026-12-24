#+build-project-name !product
// Layer: program -- `freezetime <folder>`: how long the main thread stands still in the places
// that read a lot of text at once: a very long word, a log that grew by a lot, and the line
// endings of a whole file. Not in the gate: it writes hundreds of MB into <folder> and prints
// times.
//
// `freezetest`: the rules for what goes on beside the window because of that. Other line
// endings from a worker (lineend.odin), and the refused read of a tab in the background
// (faults_frame). The pieces of a growth are in loggrowtest.
package main

import "base:intrinsics"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	fz_t: plat.Text

	@(private = "file")
	FZ_MB :: 1 << 20

	// `mb` megabytes of log lines at the end of `p`.
	@(private = "file")
	fz_log :: proc(p: string, mb: int, new_file := false) {
		sb := strings.builder_make(0, 2 * FZ_MB)
		defer strings.builder_destroy(&sb)
		for i := 0; strings.builder_len(sb) < FZ_MB; i += 1 {
			fmt.sbprintf(&sb, "2026-12-24 10:%02d:%02d.%03d INFO worker-%d request %d was served in %d ms\n", i / 60 % 60, i % 60, i % 1000, i % 16, i * 31, i % 97)
		}
		f, err := os.open(p, os.O_WRONLY | os.O_CREATE | (os.O_TRUNC if new_file else os.O_APPEND))
		if err != nil {fmt.println("cannot write", p);return}
		for _ in 0 ..< mb {os.write(f, sb.buf[:])}
		os.close(f)
	}

	@(private = "file")
	fz_open :: proc(p: string) -> ^Document {
		d := new(Document)
		doc_open_into(d, p)
		if d.idx.th == nil {doc_index_start(d)}
		for !doc_index_done(d) || doc_hashes_pending(d) {time.sleep(time.Millisecond)}
		return d
	}

	@(private = "file")
	fz_close :: proc(d: ^Document) {doc_close(d);free(d)}

	@(private = "file")
	fz_ms :: proc(t: time.Tick) -> f64 {return time.duration_milliseconds(time.tick_since(t))}

	freeze_time :: proc(dir: string) {
		plat.dir_create(dir)
		p := fmt.aprintf("%s\\freeze.log", dir)
		defer os.remove(p)

		fmt.println("-- one long word --")
		b := make([]u8, 4 * FZ_MB)
		HEX := "0123456789abcdef"
		B64 := "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
		for set, k in ([]string{HEX, B64}) {
			r := u32(1)
			for &c in b {r = r * 1664525 + 1013904223;c = set[int(r >> 16) % len(set)]}
			for big in ([]bool{false, true}) {
				if big {fz_log(p, 300, true)} else {mt_write(p, "a line\n")}
				f, _ := os.open(p, os.O_WRONLY | os.O_APPEND)
				os.write(f, b)
				os.write(f, transmute([]u8)string("\nthe end\n"))
				os.close(f)
				d := fz_open(p)
				at := d.pt.length - 9 - len(b)
				d.cursor = at
				t := time.tick_now()
				doc_word_right(d, false)
				right, n := fz_ms(t), d.cursor - at
				d.cursor = at + len(b)
				t = time.tick_now()
				doc_word_left(d, false)
				left := fz_ms(t)
				t = time.tick_now()
				doc_select_word_at(d, at + len(b) / 2)
				fmt.printfln("  4 MB of %s, %d MB file: Ctrl+Right %.1f ms (%d bytes), Ctrl+Left %.1f ms, double click %.1f ms (%d bytes)", "hex" if k == 0 else "base64", d.pt.length / FZ_MB, right, n, left, fz_ms(t), abs(d.cursor - d.anchor))
				fz_close(d)
			}
		}

		fmt.println("-- a log of 300 MB that grew --")
		for hist in ([]bool{false, true}) {
			for mb in ([]int{16, 100, 250, 500}) {
				fz_log(p, 300, true)
				d := fz_open(p)
				if hist {
					doc_insert_text(d, transmute([]u8)string("x"))
					doc_undo(d)
				}
				fz_log(p, mb)
				t0 := time.tick_now()
				worst, looks := 0.0, 0
				want := plat.file_stamp(p).size
				for i64(d.pt.length) < want && looks < 10_000 {
					now, changed := watch_poll(d.path, watch_stamp_of(d))
					if !changed {break}
					t := time.tick_now()
					doc_take_disk_report(d, now, &fz_t)
					worst = max(worst, fz_ms(t))
					looks += 1
					free_all(context.temp_allocator)
				}
				fmt.printfln("  +%d MB, %s: %.1f ms in one go, %d looks, %.0f ms in all, %d MB in memory, %s", mb, "with an undone edit" if hist else "no history", worst, looks, fz_ms(t0), base.pt_arena_bytes(&d.pt) / FZ_MB, "all there" if i64(d.pt.length) == want else "NOT ALL")
				fz_close(d)
			}
		}

		fmt.println("-- line endings --")
		for mb in ([]int{1, 8, 32, 300}) {
			fz_log(p, mb, true)
			d := fz_open(p)
			t := time.tick_now()
			r := doc_set_line_ending(d, .CRLF)
			a := fz_ms(t)
			t = time.tick_now()
			doc_undo(d)
			fmt.printfln("  %d MB: to CRLF %.1f ms (%v), undo %.1f ms", mb, a, r, fz_ms(t))
			fz_close(d)
		}
	}

	// --- freezetest ---------------------------------------------------------------------

	@(private = "file")
	fz_hold: bool // atomic: the worker waits before its next piece
	@(private = "file")
	fz_hook :: proc(pos: int) {for intrinsics.atomic_load(&fz_hold) {time.sleep(time.Millisecond)}}

	// Stops the worker at its read number `fz_stop_at`, until `fz_hold` is false.
	@(private = "file")
	fz_reads, fz_stop_at: int
	@(private = "file")
	fz_there: bool
	@(private = "file")
	fz_stop_hook :: proc(pos: int) {
		if intrinsics.atomic_add(&fz_reads, 1) + 1 != intrinsics.atomic_load(&fz_stop_at) {return}
		intrinsics.atomic_store(&fz_there, true)
		for intrinsics.atomic_load(&fz_hold) {time.sleep(time.Millisecond)}
	}

	@(private = "file")
	fz_reports: [dynamic]Watch_Entry

	// One turn of the frame loop, as main.odin has it.
	@(private = "file")
	fz_frame :: proc(a: ^App) -> (changed: bool) {
		clear(&fz_reports)
		changed = beside_frame(a, &fz_reports)
		for c in fz_reports {
			if watch_report_take(a, a.docs[c.slot], c, &fz_t) {changed = true}
			delete(c.path)
		}
		faults_frame(a)
		return
	}

	@(private = "file")
	fz_until_landed :: proc(a: ^App, d: ^Document) -> bool {
		for i := 0; i < 5000 && eol_run_on(d); i += 1 {
			fz_frame(a)
			time.sleep(time.Millisecond)
		}
		return !eol_run_on(d)
	}

	// `n` bytes of lines with both kinds of break, lone CRs and long lines.
	@(private = "file")
	fz_mixed :: proc(n: int) -> string {
		sb := strings.builder_make(0, n + 100, context.temp_allocator)
		for i := 0; strings.builder_len(sb) < n; i += 1 {
			fmt.sbprintf(&sb, "line %d of the text", i)
			switch i % 7 {
			case 0:
				strings.write_string(&sb, "\r\n")
			case 3:
				strings.write_string(&sb, " a\rb\n")
			case 5:
				strings.write_string(&sb, "\r\r\n\n")
			case:
				strings.write_string(&sb, "\n")
			}
		}
		return strings.clone(strings.to_string(sb))
	}

	freeze_test :: proc() -> int {
		bad := 0
		defer mt_cleanup()
		eol_run_hook = fz_hook
		defer eol_run_hook = nil
		was := g_save_wait_ms
		g_save_wait_ms = 1
		defer g_save_wait_ms = was
		fz_eol_part(&bad)
		fz_rewrite_part(&bad)
		fz_fault_part(&bad)
		return bad
	}

	@(private = "file")
	fz_eol_part :: proc(bad: ^int) {
		store := mt_store("eol")
		a := mt_app(store, 2, nil)
		defer mt_end(a)
		p := strings.clone(mt_file(store, 0))
		old := fz_mixed(700_000)
		want := string(base.convert_line_endings(transmute([]u8)old, .CRLF))
		open :: proc(a: ^App, p, text: string) -> ^Document {
			mt_write(p, text)
			d := a.docs[0]
			doc_reload(d)
			d.disk_changed = false
			app_activate(a, 0)
			for d.idx.th != nil && !doc_index_done(d) {time.sleep(time.Millisecond)}
			return d
		}

		fmt.println("-- other line endings, beside the window --")
		d := open(a, p, old)
		mode, rev := d.eol, d.revision
		append(&d.bookmarks, strings.index(old, "line 900 "), strings.index(old, "line 20000 "))
		intrinsics.atomic_store(&fz_hold, true)
		line_ending_dispatch(a, d, .CRLF)
		mt_chk(bad, eol_run_on(d) && mt_text(d) == old && d.revision == rev && !d.modified && d.eol == mode, "it goes on, and the text is the old one")
		time.sleep((SAVE_ROW_MS + 20) * time.Millisecond)
		list, n := tab_notes(d, nil)
		N := tab_note_of(d, .Line_Ends, a)
		mt_chk(bad, n == 1 && list[0] == .Line_Ends && strings.has_prefix(N.text, "Changing the line endings, ") && N.n == 1 && N.acts[0].label == "Cancel", fmt.tprintf("the row: %q with one button", N.text))
		// The person goes elsewhere meanwhile, and another program writes to the file.
		at, other := strings.index(old, "line 15000 "), strings.index(old, "\r\r\n\n") + 2
		d.cursor, d.anchor, d.top = at + 3, other, strings.index(old, "line 14990 ")
		mt_write(p, strings.concatenate({old, "another program\n"}, context.temp_allocator))
		now, changed := watch_poll(p, watch_stamp_of(d))
		took := watch_report_take(a, d, Watch_Entry{0, d.gen, p, now, watch_stamp_of(d)}, &fz_t)
		mt_chk(bad, changed && !took && mt_text(d) == old, "what another program writes waits")
		intrinsics.atomic_store(&fz_hold, false)
		mt_chk(bad, fz_until_landed(a, d), "it lands")
		text := mt_text(d)
		mt_chk(bad, text == want && d.eol == .CRLF && d.modified && len(d.undo) == 1, fmt.tprintf("the text of convert_line_endings, in %d undo step", len(d.undo)))
		mt_chk(bad, d.cursor == strings.index(want, "line 15000 ") + 3 && d.anchor == strings.index(want, "\r\r\n") + 1 && d.top == strings.index(want, "line 14990 "), "the caret, the selection and the top are at the same characters")
		mt_chk(bad, len(d.bookmarks) == 2 && d.bookmarks[0] == strings.index(want, "line 900 ") && d.bookmarks[1] == strings.index(want, "line 20000 "), "and the bookmarks")
		wrong := 0
		for k in 0 ..< 200 {
			o := k * (len(want) / 200) + k % 7
			if no, exact := doc_line_no_at(d, o); !exact || no != strings.count(want[:o], "\n") {wrong += 1}
		}
		mt_chk(bad, wrong == 0 && doc_line_count(d) == strings.count(want, "\n") + 1, fmt.tprintf("%d of 200 line numbers are wrong", wrong))
		took = watch_report_take(a, d, Watch_Entry{0, d.gen, p, now, watch_stamp_of(d)}, &fz_t)
		mt_chk(bad, d.disk_changed && mt_text(d) == want, "...then the change of the file is said, and the text stays")
		doc_undo(d)
		mt_chk(bad, mt_text(d) == old && d.eol == mode && len(d.bookmarks) == 2 && d.bookmarks[1] == strings.index(old, "line 20000 "), "one undo gives the old text, its mode and its bookmarks")
		doc_redo(d)
		mt_chk(bad, mt_text(d) == want && d.eol == .CRLF, "and one redo the new one")

		fmt.println("-- what ends it --")
		held :: proc(a: ^App, d: ^Document, to: base.Line_Ending) {
			intrinsics.atomic_store(&fz_hold, true)
			line_ending_dispatch(a, d, to)
		}
		d = open(a, p, old)
		mode = d.eol
		held(a, d, .CRLF)
		on := eol_run_on(d)
		intrinsics.atomic_store(&fz_hold, false)
		eol_run_cancel(a, d)
		fz_frame(a)
		mt_chk(bad, on && !eol_run_on(d) && mt_text(d) == old && !d.modified && len(d.undo) == 0 && d.eol == mode && strings.contains(a.notice, "were not changed"), fmt.tprintf("Cancel: nothing changed, and %q", a.notice))

		held(a, d, .CRLF)
		d.cursor, d.anchor = 5, 5
		doc_insert_text(d, transmute([]u8)string("TYPED"))
		intrinsics.atomic_store(&fz_hold, false)
		fz_until_landed(a, d)
		mt_chk(bad, mt_text(d) == strings.concatenate({old[:5], "TYPED", old[5:]}, context.temp_allocator) && len(d.undo) == 1 && strings.contains(a.notice, "the text changed"), fmt.tprintf("a key: the letters are there, the line endings are the old ones, and %q", a.notice))

		d = open(a, p, old)
		held(a, d, .CRLF)
		intrinsics.atomic_store(&fz_hold, false)
		app_note(a, "")
		doc_reload(d)
		fz_frame(a)
		mt_chk(bad, !eol_run_on(d) && mt_text(d) == old && strings.contains(a.notice, "were not changed"), "the tab is read again: said, too")

		held(a, d, .CRLF)
		intrinsics.atomic_store(&fz_hold, false)
		line_ending_dispatch(a, d, .LF)
		fz_until_landed(a, d)
		mt_chk(bad, mt_text(d) == string(base.convert_line_endings(transmute([]u8)old, .LF, context.temp_allocator)) && len(d.undo) == 1, "the other kind chosen meanwhile: that one counts")

		b := a.docs[1]
		d = open(a, p, old)
		held(a, d, .CRLF)
		intrinsics.atomic_store(&fz_hold, false)
		app_close(a, 0)
		fz_frame(a)
		mt_chk(bad, a.docs[1] == b || len(a.docs) == 1, "the tab closes meanwhile")
	}

	// Another program writes to a large file while the worker is in the middle of its second
	// pass. What is in the tab afterwards is a text that was in the file, whole, and it is said.
	@(private = "file")
	fz_rewrite_part :: proc(bad: ^int) {
		fmt.println("-- the file is written to meanwhile --")
		eol_run_hook = fz_stop_hook
		defer eol_run_hook = fz_hook
		body :: proc(n: int, word: string) -> string {
			sb := strings.builder_make(0, n + 200)
			for i := 0; strings.builder_len(sb) < n; i += 1 {fmt.sbprintf(&sb, "%s line %08d of the text, some more words here\n", word, i)}
			return strings.to_string(sb)
		}
		MB :: 1 << 20
		old := body(20 * MB + 40_000, "OLD")
		defer delete(old)
		Case :: struct {
			name, head, text: string,
			keep, slow:       bool,
		}
		cases := []Case {
			{"another text of the same lines, longer", "", body(21 * MB, "NEW"), false, false},
			{"...before the hashes are there", "", body(21 * MB, "NEW"), false, true},
			{"...with a byte order mark", "\ufeff", body(21 * MB, "NEW"), false, false},
			{"many more line breaks", "", strings.repeat("a\n", 11 * MB), false, false},
			{"hardly any line breaks", "", strings.repeat("abcdefghijklmnopqrstuvwxyz ", MB), false, false},
			{"a log that only grew", "", body(MB, "MORE"), true, false},
		}
		for c, i in cases {
			store := mt_store(fmt.tprintf("rewrite%d", i))
			a := mt_app(store, 2, nil)
			p := strings.clone(mt_file(store, 0))
			before := strings.concatenate({c.head, old})
			after := strings.concatenate({c.head, old if c.keep else "", c.text})
			intrinsics.atomic_store(&fz_hold, true)
			if c.slow {index_hash_hook = proc(k: int) {for k > 0 && intrinsics.atomic_load(&fz_hold) {time.sleep(time.Millisecond)}}}
			mt_write(p, before)
			d := a.docs[0]
			doc_reload(d)
			d.disk_changed = false
			app_activate(a, 0)
			for d.idx.th != nil && !doc_index_done(d) || !c.slow && doc_hashes_pending(d) {time.sleep(time.Millisecond)}
			blocks := d.fsrc != nil
			reads := (d.pt.length + EOL_STEP - 1) / EOL_STEP
			intrinsics.atomic_store(&fz_reads, 0)
			intrinsics.atomic_store(&fz_there, false)
			intrinsics.atomic_store(&fz_stop_at, reads + reads / 2)
			line_ending_dispatch(a, d, .CRLF)
			for n := 0; n < 20_000 && !intrinsics.atomic_load(&fz_there); n += 1 {time.sleep(time.Millisecond)}
			there := intrinsics.atomic_load(&fz_there)
			if f, err := os.open(p, os.O_WRONLY | os.O_CREATE | os.O_TRUNC); err == nil { // the same file, in place
				os.write(f, transmute([]u8)after)
				os.close(f)
			}
			intrinsics.atomic_store(&fz_hold, false)
			landed := fz_until_landed(a, d)
			index_hash_hook = nil
			said := strings.clone(a.notice, context.temp_allocator)
			now, _ := watch_poll(p, watch_stamp_of(d))
			doc_take_disk_report(d, now, &fz_t)
			for n := 0; n < 20_000 && (doc_hashes_pending(d) || d.pt.length + len(c.head) != len(after)) && !d.modified; n += 1 {
				if now, changed := watch_poll(p, watch_stamp_of(d)); changed {doc_take_disk_report(d, now, &fz_t)}
				time.sleep(time.Millisecond)
			}
			text := mt_text(d)
			mt_chk(bad, blocks && there && landed, fmt.tprintf("%s: read in blocks, and written to in the second pass", c.name))
			mt_chk(bad, text == after[len(c.head):] && !d.modified && len(d.undo) == 0, fmt.tprintf("  the tab has the new file, whole (%d of %d bytes, modified %v)", len(text), len(after) - len(c.head), d.modified))
			mt_chk(bad, strings.contains(said, "line endings"), fmt.tprintf("  and it says %q", said))
			mt_end(a)
			delete(before)
			delete(after)
		}
	}

	@(private = "file")
	fz_fault_part :: proc(bad: ^int) {
		fmt.println("-- a refused read in a tab that is not in front --")
		was := doc_source_threshold
		doc_source_threshold = 200_000
		defer doc_source_threshold = was
		store := mt_store("fault")
		body := fz_mixed(400_000)
		for i in 0 ..< 4 {mt_write(mt_file(store, i), body)}
		a := new(App)
		a.settings = settings_default()
		for i in 0 ..< 3 {
			d := fz_open(mt_file(store, i))
			app_add(a, d)
		}
		later := new(Document)
		l := Session_Line{path = mt_file(store, 3), backup = -1}
		made := tab_later_make(a, later, &l, plat.file_stamp_id(l.path))
		app_add(a, later)
		app_activate(a, 0)
		clean, dirty := a.docs[1], a.docs[2]
		doc_pin_disabled = true
		defer doc_pin_disabled = false
		doc_insert_text(dirty, transmute([]u8)string("MINE"))
		// The same length, so that only a read can tell.
		other, _ := strings.replace_all(body, "line", "LINE", context.temp_allocator)
		for i in 1 ..= 3 {mt_write(mt_file(store, i), other)}
		for d in ([]^Document{clean, dirty}) {
			plat.file_source_trim(d.fsrc)
			one: [100]u8
			base.pt_read(&d.pt, 300_000, one[:])
		}
		both := base.pt_faulted(&clean.pt) && base.pt_faulted(&dirty.pt)
		fz_frame(a)
		fz_frame(a)
		mt_chk(bad, made && both && mt_text(clean) == other && !clean.modified, "the clean one is read again in the next frames")
		mt_chk(bad, dirty.src_damaged && dirty.modified, "the edited one is marked, so its card can say it")
		mt_chk(bad, app_active(a) == a.docs[0] && mt_text(a.docs[0]) == body, "the tab in front is as it was")
		later.pt.fault = true
		reloads := doc_reload_count
		fz_frame(a)
		mt_chk(bad, later.later != nil && later.pt.length == 0 && doc_reload_count == reloads, "a tab whose file is not read yet is not read for this")
		mt_end(a)
	}
}
