#+build-project-name !product
// Layer: program -- `clipnultest` (data safety 1, A6): Copy and Cut carry every
// character of a selection that holds NUL characters.
//
// The virtual clipboard holds the very blocks the real path hands to
// GlobalAlloc (clipboard_set_text_nuls): the CF_UNICODETEXT units with their
// terminator, and the private exact block. So "what another program reads" here
// is read from the same units SetClipboardData would get, up to the first 0, the
// way every reader of CF_UNICODETEXT stops. Before this batch the virtual branch
// stored the UTF-8 string before the truncating count ran, and no headless test
// could see the bug. Expected values are literals written out here. Never the
// real clipboard: mode_done fails a mode that reached OpenClipboard.
// The dispatch arm is in test_modes.odin.
package main

import "core:fmt"
import "core:strings"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	cn_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	cn_units_eq :: proc(a, b: []u16) -> bool {
		if len(a) != len(b) {return false}
		for i in 0 ..< len(a) {if a[i] != b[i] {return false}}
		return true
	}

	// The whole buffer's bytes.
	@(private = "file")
	cn_doc_bytes :: proc(d: ^Document) -> string {
		return string(base.pt_collect(&d.pt, context.temp_allocator))
	}

	// The private block, written out by hand: a little-endian u64, then the bytes.
	@(private = "file")
	cn_exact_by_hand :: proc(s: string) -> string {
		n := len(s)
		head := [8]u8{u8(n), u8(n >> 8), u8(n >> 16), u8(n >> 24), 0, 0, 0, 0}
		return strings.concatenate({string(head[:]), s}, context.temp_allocator)
	}

	// An App with one LF document holding `body`, active.
	@(private = "file")
	cn_app :: proc(a: ^App, body: string) -> ^Document {
		d := new(Document)
		d^ = doc_from_content(transmute([]u8)strings.clone(body), "", .UTF8)
		d.eol = .LF // Paste converts to the document's endings; these bodies are LF
		app_activate(a, app_add(a, d))
		return d
	}

	@(private = "file")
	cn_run :: proc(a: ^App, cmd: Command_Id, t: ^plat.Text = nil) {
		w: plat.Window
		zt: plat.Text
		command_dispatch(cmd, plat.Key_Event{}, a, &w, t if t != nil else &zt, 20)
	}

	@(private = "file")
	cn_select_all_by_hand :: proc(d: ^Document) {
		// By hand, not Select All: its trailing-blank-row trim would make the
		// expected text depend on another feature.
		d.anchor = 0
		d.cursor = d.pt.length
	}

	@(private = "file")
	cn_blocks :: proc() -> (text: []u16, exact: []u8, has: bool) {
		return plat.drive_clip_blocks(context.temp_allocator)
	}

	// --- 1, 2: the payload ------------------------------------------------------
	@(private = "file")
	cn_payload_part :: proc() -> (bad: int) {
		fmt.println("-- 1, 2: clipboard_payload, the CF_UNICODETEXT block --")
		{
			u, n, ok, _ := plat.clipboard_payload("ab\x00cd")
			want := []u16{'a', 'b', 0x2400, 'c', 'd', 0}
			cn_chk(&bad, ok && n == 1 && cn_units_eq(u, want), fmt.tprintf("1  \"ab\\x00cd\": %v, nuls %d (want %v, 1)", u, n, want))
		}
		Row :: struct {
			name: string,
			s:    string,
			want: []u16,
			nuls: int,
		}
		rows := []Row {
			{"NUL alone", "\x00", {0x2400, 0}, 1},
			{"two NULs", "\x00\x00", {0x2400, 0x2400, 0}, 2},
			{"NUL at the end", "x\x00", {'x', 0x2400, 0}, 1},
			{"empty", "", {0}, 0},
			{"NUL at the start", "\x00ab", {0x2400, 'a', 'b', 0}, 1},
			{"three in a row", "a\x00\x00\x00b", {'a', 0x2400, 0x2400, 0x2400, 'b', 0}, 3},
			// U+1F600 is the pair D83D DE00; a NUL between two of them must not
			// disturb either half.
			{"NUL between surrogate pairs", "\U0001F600\x00\U0001F600", {0xD83D, 0xDE00, 0x2400, 0xD83D, 0xDE00, 0}, 1},
			{"no NUL", "plain", {'p', 'l', 'a', 'i', 'n', 0}, 0},
		}
		for r in rows {
			u, n, ok, _ := plat.clipboard_payload(r.s)
			cn_chk(&bad, ok && n == r.nuls && cn_units_eq(u, r.want), fmt.tprintf("2  %-28s %v, nuls %d (want %v, %d)", r.name, u, n, r.want, r.nuls))
		}
		{
			u, _, ok, stray := plat.clipboard_payload("keep\xffme")
			cn_chk(&bad, ok && stray == 1 && cn_units_eq(u, {'k', 'e', 'e', 'p', 0xFFFD, 'm', 'e', 0}), fmt.tprintf("2  a byte that is no character: %v, stray %d", u, stray))
		}
		return
	}

	DOC_BODY :: "line1\nab\x00cd\nline3\n"
	DOC_SHOWN :: "line1\nab\u2400cd\nline3\n"

	// --- 3, 8: Copy -------------------------------------------------------------
	@(private = "file")
	cn_copy_part :: proc() -> (bad: int) {
		fmt.println("-- 3, 8: Copy of a selection with a NUL --")
		a: App
		defer app_destroy(&a)
		plat.drive_clip_set("sentinel")
		d := cn_app(&a, DOC_BODY)
		cn_select_all_by_hand(d)
		cn_run(&a, .Copy)
		other, _ := plat.drive_clip_get(context.temp_allocator)
		tb, xb, has := cn_blocks()
		// The count SetClipboardData gets: every unit of the text, then one 0.
		want_units, _, _, _ := plat.clipboard_payload(DOC_SHOWN)
		cn_chk(&bad, has && other == DOC_SHOWN, fmt.tprintf("3  other programs read %q (want %q)", other, DOC_SHOWN))
		cn_chk(&bad, cn_units_eq(tb, want_units) && len(tb) == 19 && tb[8] == 0x2400, fmt.tprintf("3  the CF_UNICODETEXT block is %d units, last %v, unit 8 is %4x (want 19, 0, 2400)", len(tb), tb[len(tb) - 1] if len(tb) > 0 else 99, tb[8] if len(tb) > 8 else 0))
		cn_chk(&bad, string(xb) == cn_exact_by_hand(DOC_BODY), fmt.tprintf("3  the exact block is the length then the original bytes (%d bytes, want %d)", len(xb), 8 + len(DOC_BODY)))
		cn_chk(&bad, cn_doc_bytes(d) == DOC_BODY, "3  Copy left the document alone")
		want_note := "Copied. 1 NUL character shows as \u2400 in other programs; a paste in Newtpad keeps it."
		cn_chk(&bad, a.notice == want_note && a.notice_kind == .Info && len(a.notice_wait) == 0, fmt.tprintf("8  one Info note: %q (%v)", a.notice, a.notice_kind))
		return
	}

	// --- 4: Paste the copy into an empty document -------------------------------
	@(private = "file")
	cn_paste_part :: proc() -> (bad: int) {
		fmt.println("-- 4: Paste in Newtpad gives the exact bytes back --")
		a: App
		defer app_destroy(&a)
		d := cn_app(&a, "")
		// The blocks case 3 left (a fresh copy, so this case stands alone).
		u, _, _, _ := plat.clipboard_payload(DOC_BODY)
		plat.drive_clip_set_blocks(u, plat.clipboard_exact_block(DOC_BODY))
		cn_run(&a, .Paste)
		got := cn_doc_bytes(d)
		cn_chk(&bad, got == DOC_BODY, fmt.tprintf("4  pasted %q (want %q)", got, DOC_BODY))
		return
	}

	// --- 5: Cut, then Paste -------------------------------------------------------
	@(private = "file")
	cn_cut_part :: proc() -> (bad: int) {
		fmt.println("-- 5: Cut takes all of it, Paste puts all of it back --")
		a: App
		defer app_destroy(&a)
		plat.drive_clip_set("sentinel")
		d := cn_app(&a, DOC_BODY)
		cn_select_all_by_hand(d)
		cn_run(&a, .Cut)
		after_cut := cn_doc_bytes(d)
		other, _ := plat.drive_clip_get(context.temp_allocator)
		_, xb, _ := cn_blocks()
		cn_chk(&bad, after_cut == "" && other == DOC_SHOWN && string(xb) == cn_exact_by_hand(DOC_BODY), fmt.tprintf("5  after Cut: document %q, other programs read %q, exact block %d bytes", after_cut, other, len(xb)))
		want_note := "Cut. 1 NUL character shows as \u2400 in other programs; a paste in Newtpad keeps it."
		cn_chk(&bad, a.notice == want_note, fmt.tprintf("5  the note says Cut: %q", a.notice))
		cn_run(&a, .Paste)
		got := cn_doc_bytes(d)
		cn_chk(&bad, got == DOC_BODY, fmt.tprintf("5  after Paste the document is byte for byte as it began: %q", got))
		return
	}

	// --- 6: no NUL ----------------------------------------------------------------
	@(private = "file")
	cn_plain_part :: proc() -> (bad: int) {
		fmt.println("-- 6: Copy of text with no NUL --")
		a: App
		defer app_destroy(&a)
		d := cn_app(&a, "plain text\n")
		cn_select_all_by_hand(d)
		cn_run(&a, .Copy)
		other, _ := plat.drive_clip_get(context.temp_allocator)
		_, xb, _ := cn_blocks()
		cn_chk(&bad, other == "plain text\n" && xb == nil && a.notice == "", fmt.tprintf("6  other programs read %q, exact block %v, note %q", other, xb != nil, a.notice))
		return
	}

	// --- 7: another program's copy replaces ours ---------------------------------
	@(private = "file")
	cn_other_part :: proc() -> (bad: int) {
		fmt.println("-- 7: another program copies after us --")
		{
			a: App
			defer app_destroy(&a)
			d := cn_app(&a, DOC_BODY)
			cn_select_all_by_hand(d)
			cn_run(&a, .Copy)
			_, x0, _ := cn_blocks()
			plat.drive_clip_set("other") // EmptyClipboard, then its text
			_, x1, _ := cn_blocks()
			cn_chk(&bad, x0 != nil && x1 == nil, fmt.tprintf("7  the exact block was there (%v) and the other copy removed it (%v)", x0 != nil, x1 == nil))
		}
		{
			a: App
			defer app_destroy(&a)
			d := cn_app(&a, "")
			plat.drive_clip_set("other")
			cn_run(&a, .Paste)
			got := cn_doc_bytes(d)
			cn_chk(&bad, got == "other", fmt.tprintf("7  Paste gives %q, not the old exact text", got))
		}
		{
			// A program that set its text WITHOUT emptying the clipboard leaves
			// our private block beside text it no longer matches.
			a: App
			defer app_destroy(&a)
			d := cn_app(&a, "")
			u, _, _, _ := plat.clipboard_payload("other")
			plat.drive_clip_set_blocks(u, plat.clipboard_exact_block("a\x00b"))
			cn_run(&a, .Paste)
			got := cn_doc_bytes(d)
			cn_chk(&bad, got == "other", fmt.tprintf("7b an exact block that does not match the text is ignored: %q", got))
		}
		return
	}

	// --- several megabytes, several NULs, only NULs -------------------------------
	@(private = "file")
	cn_large_part :: proc() -> (bad: int) {
		fmt.println("-- 10, 11: megabytes with one NUL; a run of NULs; only NULs --")
		{
			line := "2026-12-19 12:00:00 INFO request served in 12 ms\n" // 50 bytes
			reps := 4 * 1024 * 1024 / len(line)
			half := strings.repeat(line, reps / 2, context.temp_allocator)
			body := strings.concatenate({half, "\x00", half}, context.temp_allocator)
			shown := strings.concatenate({half, "\u2400", half}, context.temp_allocator)
			a: App
			defer app_destroy(&a)
			d := cn_app(&a, body)
			cn_select_all_by_hand(d)
			cn_run(&a, .Cut)
			other, _ := plat.drive_clip_get(context.temp_allocator)
			left := cn_doc_bytes(d)
			cn_chk(&bad, left == "" && len(other) == len(shown) && other == shown, fmt.tprintf("10 %d bytes cut with one NUL in the middle: other programs read %d bytes (want %d, the NUL as \u2400), document left %d bytes", len(body), len(other), len(shown), len(left)))
			cn_run(&a, .Paste)
			got := cn_doc_bytes(d)
			cn_chk(&bad, got == body, fmt.tprintf("10 Paste restores all %d bytes exactly (%v, got %d)", len(body), got == body, len(got)))
		}
		Row :: struct {
			body, shown, note: string,
		}
		for r in ([]Row {
				{"log\x00\x00\x00tail\n", "log\u2400\u2400\u2400tail\n", "Copied. 3 NUL characters show as \u2400 in other programs; a paste in Newtpad keeps them."},
				{"\x00\x00", "\u2400\u2400", "Copied. 2 NUL characters show as \u2400 in other programs; a paste in Newtpad keeps them."},
				{"\x00start and end\x00", "\u2400start and end\u2400", "Copied. 2 NUL characters show as \u2400 in other programs; a paste in Newtpad keeps them."},
			}) {
			a: App
			defer app_destroy(&a)
			d := cn_app(&a, r.body)
			cn_select_all_by_hand(d)
			cn_run(&a, .Copy)
			other, _ := plat.drive_clip_get(context.temp_allocator)
			note := a.notice
			e := cn_app(&a, "") // the active tab now
			cn_run(&a, .Paste)
			got := cn_doc_bytes(e)
			cn_chk(&bad, other == r.shown && got == r.body && note == r.note, fmt.tprintf("11 %q: other programs read %q, Paste gives %q, note %q", r.body, other, got, note))
		}
		return
	}

	// --- the Paste read is bounded by the block -----------------------------------
	@(private = "file")
	cn_bound_part :: proc() -> (bad: int) {
		fmt.println("-- 12: Paste never reads past a block --")
		{
			// Another program's CF_UNICODETEXT block with no terminator: the read
			// stops at the block's end (GlobalSize / 2 on the real path).
			a: App
			defer app_destroy(&a)
			d := cn_app(&a, "")
			plat.drive_clip_set_blocks([]u16{'a', 'b', 'c'}, nil)
			cn_run(&a, .Paste)
			got := cn_doc_bytes(d)
			cn_chk(&bad, got == "abc", fmt.tprintf("12 an unterminated 3-unit block pastes %q", got))
		}
		{
			// An exact block whose length says more than the block holds is
			// refused; the text beside it is pasted.
			a: App
			defer app_destroy(&a)
			d := cn_app(&a, "")
			u, _, _, _ := plat.clipboard_payload("a\x00b")
			x := plat.clipboard_exact_block("a\x00b")
			x[0] = 200 // claims 200 bytes; the block holds 3
			plat.drive_clip_set_blocks(u, x)
			cn_run(&a, .Paste)
			got := cn_doc_bytes(d)
			cn_chk(&bad, got == "a\u2400b", fmt.tprintf("12 an exact block longer than itself is refused: pasted %q", got))
		}
		{
			// And a block shorter than its 8-byte header.
			a: App
			defer app_destroy(&a)
			d := cn_app(&a, "")
			u, _, _, _ := plat.clipboard_payload("a\x00b")
			plat.drive_clip_set_blocks(u, []u8{3, 0, 0})
			cn_run(&a, .Paste)
			got := cn_doc_bytes(d)
			cn_chk(&bad, got == "a\u2400b", fmt.tprintf("12 a 3-byte exact block is refused: pasted %q", got))
		}
		return
	}

	// --- a refused copy deletes nothing --------------------------------------------
	@(private = "file")
	cn_refused_part :: proc() -> (bad: int) {
		fmt.println("-- 13: a Cut whose copy is refused deletes nothing --")
		a: App
		defer app_destroy(&a)
		plat.drive_clip_set("sentinel")
		body := "keep\xff\x00me"
		d := cn_app(&a, body)
		cn_select_all_by_hand(d)
		plat.clip_test_max_bytes = 4 // a selection over the limit
		cn_run(&a, .Cut)
		plat.clip_test_max_bytes = 0
		other, _ := plat.drive_clip_get(context.temp_allocator)
		cn_chk(&bad, cn_doc_bytes(d) == body && other == "sentinel", fmt.tprintf("13 a selection that is too large: document kept %v, clipboard kept %q", cn_doc_bytes(d) == body, other))
		return
	}

	// --- the column (block) selection's Copy and Cut ---------------------------------
	// A rectangle over two rows, each with a NUL inside it. What block_text
	// gives is the oracle for the rows' text (it is not the code under test);
	// what reaches the clipboard and what Cut deletes is.
	@(private = "file")
	cn_block_set :: proc(d: ^Document) {
		// Rows "ab\x00cd" and "xy\x00zw"; cells 1..4 of each.
		d.block = true
		d.block_anchor_line_start = 0
		d.block_anchor_cell = 1
		d.block_cursor_line_start = 6
		d.block_cursor_cell = 4
	}

	@(private = "file")
	cn_block_part :: proc() -> (bad: int) {
		fmt.println("-- 14: a column selection with NULs --")
		t: plat.Text
		plat.text_load_faces(&t)
		BODY :: "ab\x00cd\nxy\x00zw\n"
		{
			a: App
			defer app_destroy(&a)
			d := cn_app(&a, BODY)
			cn_block_set(d)
			rows, rok := block_text(d, &t)
			shown, _ := strings.replace_all(rows, "\x00", "\u2400", context.temp_allocator)
			cn_run(&a, .Copy, &t)
			other, _ := plat.drive_clip_get(context.temp_allocator)
			_, xb, _ := cn_blocks()
			want_note := "Copied. 2 NUL characters show as \u2400 in other programs; a paste in Newtpad keeps them."
			cn_chk(&bad, rok && strings.count(rows, "\x00") == 2 && other == shown && string(xb) == cn_exact_by_hand(rows) && a.notice == want_note, fmt.tprintf("14 column Copy of %q: other programs read %q, exact block %d bytes, note %q", rows, other, len(xb), a.notice))
		}
		{
			// A column Cut whose copy is refused deletes nothing; one with a byte that is no
			// character works, says so, and undo gives the exact bytes back.
			a: App
			defer app_destroy(&a)
			body := "a\xff\x00cd\nxy\x00zw\n"
			plat.drive_clip_set("sentinel")
			d := cn_app(&a, body)
			cn_block_set(d)
			rows, rok := block_text(d, &t)
			plat.clip_test_max_bytes = 2
			cn_run(&a, .Cut, &t)
			plat.clip_test_max_bytes = 0
			other, _ := plat.drive_clip_get(context.temp_allocator)
			cn_chk(&bad, rok && rows != "" && cn_doc_bytes(d) == body && other == "sentinel", fmt.tprintf("14 column Cut that is too large (%q): document kept %v, clipboard kept %q", rows, cn_doc_bytes(d) == body, other))
			for a.notice != "" {notice_next(&a)}
			cn_block_set(d)
			cn_run(&a, .Cut, &t)
			other, _ = plat.drive_clip_get(context.temp_allocator)
			gone, note := cn_doc_bytes(d) != body, strings.clone(a.notice, context.temp_allocator)
			doc_undo(d)
			cn_chk(&bad, gone && cn_doc_bytes(d) == body && strings.contains(other, "\uFFFD") && strings.contains(note, "1 character could not be copied exactly"), fmt.tprintf("14 column Cut with a stray byte: other programs read %q, note %q, undone %q", other, note, cn_doc_bytes(d)))
		}
		return
	}

	// --- the private block cannot be put on the clipboard ------------------------------
	// Each of its three steps fails in turn (plat.clip_virtual_fail, through the
	// same clipboard_exact_ok the real path asks). The copy must fail, say so
	// with no "keeps them" note, and a Cut must delete nothing, or the NULs would
	// be gone from the document and come back from a paste as U+2400.
	@(private = "file")
	cn_exact_fail_part :: proc() -> (bad: int) {
		fmt.println("-- 15: the exact copy cannot be put on the clipboard --")
		defer plat.clip_virtual_fail = .None
		t: plat.Text
		plat.text_load_faces(&t)
		COPY_MSG :: "Could not copy: the clipboard did not take the exact text of the selection"
		CUT_MSG :: "Could not cut: the clipboard did not take the exact text of the selection. Nothing was deleted"
		BLOCK_BODY :: "ab\x00cd\nxy\x00zw\n"
		for step in ([]plat.Clip_Exact_Step{.Format, .Copy, .Set}) {
			plat.clip_virtual_fail = step
			// What the clipboard holds after: untouched before the open, the
			// visible text when only the second set failed.
			want_clip := DOC_SHOWN if step == .Set else "sentinel"
			{
				a: App
				defer app_destroy(&a)
				plat.drive_clip_set("sentinel")
				d := cn_app(&a, DOC_BODY)
				cn_select_all_by_hand(d)
				cn_run(&a, .Copy)
				other, _ := plat.drive_clip_get(context.temp_allocator)
				cn_chk(&bad, a.notice == COPY_MSG && a.notice_kind == .Error && other == want_clip, fmt.tprintf("15 %-6v Copy: notice %q (%v), clipboard %q", step, a.notice, a.notice_kind, other))
			}
			{
				a: App
				defer app_destroy(&a)
				plat.drive_clip_set("sentinel")
				d := cn_app(&a, DOC_BODY)
				cn_select_all_by_hand(d)
				cn_run(&a, .Cut)
				got := cn_doc_bytes(d)
				cn_chk(&bad, got == DOC_BODY && a.notice == CUT_MSG, fmt.tprintf("15 %-6v Cut: document kept %v (%q), notice %q", step, got == DOC_BODY, got, a.notice))
			}
			{
				a: App
				defer app_destroy(&a)
				plat.drive_clip_set("sentinel")
				d := cn_app(&a, BLOCK_BODY)
				cn_block_set(d)
				cn_run(&a, .Cut, &t)
				got := cn_doc_bytes(d)
				cn_chk(&bad, got == BLOCK_BODY && a.notice == CUT_MSG, fmt.tprintf("15 %-6v column Cut: document kept %v, notice %q", step, got == BLOCK_BODY, a.notice))
			}
			{
				// Text with no NUL needs no private block: the failure is not reached.
				a: App
				defer app_destroy(&a)
				d := cn_app(&a, "plain\n")
				cn_select_all_by_hand(d)
				cn_run(&a, .Cut)
				other, _ := plat.drive_clip_get(context.temp_allocator)
				cn_chk(&bad, cn_doc_bytes(d) == "" && other == "plain\n", fmt.tprintf("15 %-6v Cut of text with no NUL still works: clipboard %q", step, other))
			}
		}
		return
	}

	// --- a selection over the conversion's limit -------------------------------------
	// The real limit is 2 GB (CLIP_MAX_BYTES); plat.clip_test_max_bytes lowers it.
	@(private = "file")
	cn_too_large_part :: proc() -> (bad: int) {
		fmt.println("-- 16: a selection too large to copy --")
		plat.clip_test_max_bytes = 10
		defer plat.clip_test_max_bytes = 0
		BIG :: "0123456789A" // 11 bytes, one over
		{
			a: App
			defer app_destroy(&a)
			plat.drive_clip_set("sentinel")
			d := cn_app(&a, BIG)
			cn_select_all_by_hand(d)
			cn_run(&a, .Copy)
			other, _ := plat.drive_clip_get(context.temp_allocator)
			cn_chk(&bad, a.notice == "The selection is too large to copy." && a.notice_kind == .Error && other == "sentinel", fmt.tprintf("16 Copy of 11 bytes over a 10-byte limit: %q, clipboard %q", a.notice, other))
		}
		{
			a: App
			defer app_destroy(&a)
			d := cn_app(&a, BIG)
			cn_select_all_by_hand(d)
			cn_run(&a, .Cut)
			cn_chk(&bad, a.notice == "The selection is too large to copy. Nothing was deleted." && cn_doc_bytes(d) == BIG, fmt.tprintf("16 Cut over the limit: %q, document kept %v", a.notice, cn_doc_bytes(d) == BIG))
		}
		{
			a: App
			defer app_destroy(&a)
			d := cn_app(&a, BIG[:10])
			cn_select_all_by_hand(d)
			cn_run(&a, .Copy)
			other, _ := plat.drive_clip_get(context.temp_allocator)
			cn_chk(&bad, other == BIG[:10] && a.notice == "", fmt.tprintf("16 Copy of exactly the limit lands: %q", other))
		}
		return
	}

	clip_nul_test :: proc() -> int {
		bad := 0
		fmt.println("clipnultest:")
		cn_chk(&bad, plat.clipboard_is_virtual(), "the clipboard is virtual")
		bad += cn_payload_part()
		bad += cn_copy_part()
		bad += cn_paste_part()
		bad += cn_cut_part()
		bad += cn_plain_part()
		bad += cn_other_part()
		bad += cn_large_part()
		bad += cn_bound_part()
		bad += cn_refused_part()
		bad += cn_block_part()
		bad += cn_exact_fail_part()
		bad += cn_too_large_part()
		cn_chk(&bad, plat.clipboard_real_opens() == 0, fmt.tprintf("9  OpenClipboard was never reached (%d)", plat.clipboard_real_opens()))
		return bad
	}
}
