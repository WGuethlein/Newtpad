#+build-project-name !product
// Layer: program -- `bomtest`: a file keeps or omits
// its BOM as opened. A BOM-less UTF-16 file used to gain FF FE on every save.
//
// Every expected file is a byte literal written out here, never the product's
// encoder: the reference encoder had the same bug as the save, which is why
// savestreamtest could not see it. Each case asserts what the open detected
// before it saves, or a detection change could make the case pass vacuously.
// The dispatch arm is in test_modes.odin.
package main

import "core:fmt"
import "core:strings"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	bt_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	bt_path :: proc(name: string) -> string {
		root, _ := session_dir()
		dir := strings.concatenate({root, "\\bom-fixtures"}, context.temp_allocator)
		plat.dir_create(dir)
		return strings.concatenate({dir, "\\", name}, context.temp_allocator)
	}

	@(private = "file")
	bt_disk :: proc(p: string) -> string {
		b, ok := plat.file_read_all(p, context.temp_allocator)
		return string(b) if ok else "<missing>"
	}

	// The first bytes, for a FAIL line a person can read.
	@(private = "file")
	bt_head :: proc(s: string) -> []u8 {
		return transmute([]u8)s[:min(len(s), 12)]
	}

	// Four lines of "hi" in each encoding: 16 bytes of UTF-16 is the 8 pairs the
	// BOM-less parity test needs.
	LE_BODY :: "h\x00i\x00\r\x00\n\x00h\x00i\x00\r\x00\n\x00h\x00i\x00\r\x00\n\x00h\x00i\x00\r\x00\n\x00"
	BE_BODY :: "\x00h\x00i\x00\r\x00\n\x00h\x00i\x00\r\x00\n\x00h\x00i\x00\r\x00\n\x00h\x00i\x00\r\x00\n"

	@(private = "file")
	Bt_Case :: struct {
		name:    string,
		raw:     string, // the file as another program wrote it
		enc:     base.Encoding, // what the open must detect
		had_bom: bool,
		x:       string, // "X" in that encoding, appended by the edited row
	}

	// One file: open it, optionally append "X", save it over itself. Returns the
	// bytes on disk.
	@(private = "file")
	bt_round_trip :: proc(bad: ^int, c: Bt_Case, edit: bool) {
		a: App
		defer app_destroy(&a)
		p := bt_path(fmt.tprintf("%s-%s", c.name, "edited" if edit else "unedited"))
		plat.file_delete(p)
		plat.file_write_atomic(p, transmute([]u8)c.raw)
		app_new_scratch(&a)
		label := fmt.tprintf("%-10s %-8s", c.name, "edited" if edit else "unedited")
		if !app_open_path(&a, p) {
			bt_chk(bad, false, fmt.tprintf("%s: could not open the fixture", label))
			return
		}
		d := a.docs[a.active]
		detected := d.enc == c.enc && d.had_bom == c.had_bom
		if edit {
			d.cursor = d.pt.length
			d.anchor = d.cursor
			doc_insert_text(d, transmute([]u8)string("X"))
		}
		err := doc_save_err(d, p)
		want := c.raw if !edit else strings.concatenate({c.raw, c.x}, context.temp_allocator)
		got := bt_disk(p)
		bt_chk(bad, detected && err == .None && got == want, fmt.tprintf("%s: opened as %v bom=%v (want %v bom=%v), save %v, %d bytes on disk (want %d), head %v (want %v)", label, d.enc, d.had_bom, c.enc, c.had_bom, err, len(got), len(want), bt_head(got), bt_head(want)))
		plat.file_delete(p)
	}

	// 1-4 and the matrix around them: every encoding, with and without a BOM,
	// edited and unedited, compared byte for byte.
	@(private = "file")
	bt_matrix_part :: proc() -> (bad: int) {
		fmt.println("-- 1-4: open, (edit,) save: the bytes on disk, per encoding --")
		cases := []Bt_Case {
			{"utf16le", LE_BODY, .UTF16LE, false, "X\x00"},
			{"utf16be", BE_BODY, .UTF16BE, false, "\x00X"},
			{"utf16le+bom", "\xff\xfe" + LE_BODY, .UTF16LE, true, "X\x00"},
			{"utf16be+bom", "\xfe\xff" + BE_BODY, .UTF16BE, true, "\x00X"},
			{"utf8", "caf\xc3\xa9 hi\r\n", .UTF8, false, "X"},
			{"utf8+bom", "\xef\xbb\xbfcaf\xc3\xa9 hi\r\n", .UTF8, true, "X"},
			{"cp1252", "caf\xe9 \x93hi\x94\r\n", .CP1252, false, "X"},
		}
		for c in cases {
			bt_round_trip(&bad, c, false)
			bt_round_trip(&bad, c, true)
		}
		return
	}

	// 5. A deliberate conversion still writes a BOM (doc_set_encoding sets had_bom).
	@(private = "file")
	bt_convert_part :: proc() -> (bad: int) {
		fmt.println("-- 5: a UTF-8 file saved as UTF-16 gets its BOM --")
		Conv :: struct {
			enc:  base.Encoding,
			want: string,
		}
		for c in ([]Conv{{.UTF16LE, "\xff\xfeh\x00i\x00\n\x00"}, {.UTF16BE, "\xfe\xff\x00h\x00i\x00\n"}}) {
			a: App
			p := bt_path(fmt.tprintf("convert-%v", c.enc))
			plat.file_delete(p)
			plat.file_write_atomic(p, transmute([]u8)string("hi\n"))
			app_new_scratch(&a)
			opened := app_open_path(&a, p)
			ok := false
			got := ""
			if opened {
				d := a.docs[a.active]
				ok = d.enc == .UTF8 && !d.had_bom
				doc_set_encoding(d, c.enc)
				err := doc_save_err(d, p)
				got = bt_disk(p)
				ok = ok && err == .None && got == c.want
			}
			bt_chk(&bad, ok, fmt.tprintf("5  UTF-8 -> %v: %v (want %v)", c.enc, bt_head(got), bt_head(c.want)))
			app_destroy(&a)
			plat.file_delete(p)
		}
		return
	}

	// 6. A dirty BOM-less UTF-16 tab through the real session store: had_bom
	// rides in the session line, so the restored tab saves BOM-less too.
	@(private = "file")
	bt_session_write :: proc(p: string) -> bool {
		a: App
		defer app_destroy(&a)
		a.settings = settings_default()
		app_new_scratch(&a)
		if !app_open_path(&a, p) {return false}
		d := a.docs[a.active]
		if d.enc != .UTF16LE || d.had_bom {return false}
		d.cursor = d.pt.length
		d.anchor = d.cursor
		doc_insert_text(d, transmute([]u8)string("X"))
		return session_save(&a)
	}

	@(private = "file")
	bt_session_part :: proc() -> (bad: int) {
		fmt.println("-- 6: a dirty BOM-less UTF-16 tab across a session restore --")
		p := bt_path("session-utf16le")
		plat.file_delete(p)
		plat.file_write_atomic(p, transmute([]u8)string(LE_BODY))
		wrote := bt_session_write(p)
		{
			r: App
			r.settings = settings_default()
			restored := session_restore(&r)
			slot := -1
			for d, i in r.docs {if d != nil && d.path == p {slot = i}}
			ok := false
			enc: base.Encoding
			hb := true
			got := ""
			if restored && slot >= 0 {
				d := r.docs[slot]
				enc, hb = d.enc, d.had_bom
				err := doc_save_err(d, p)
				got = bt_disk(p)
				ok = err == .None && got == LE_BODY + "X\x00"
			}
			bt_chk(&bad, wrote && ok && enc == .UTF16LE && !hb, fmt.tprintf("6  session written %v, restored slot %d as %v bom=%v, saved head %v, %d bytes (want %d, no BOM)", wrote, slot, enc, hb, bt_head(got), len(got), len(LE_BODY) + 2))
			app_destroy(&r)
		}
		// Leave a clean session behind.
		empty: App
		app_new_scratch(&empty)
		session_save(&empty)
		app_destroy(&empty)
		plat.file_delete(p)
		return
	}

	// 7. Over SAVE_CHUNK of internal UTF-8, with a 3-byte rune straddling the
	// chunk edge: the streamed save writes no BOM at the start and none per chunk.
	@(private = "file")
	bt_large_part :: proc() -> (bad: int) {
		fmt.println("-- 7: a BOM-less UTF-16 LE file over 1 MB --")
		// "ab中\n": 6 bytes of UTF-8, 8 of UTF-16 LE (中 is U+4E2D).
		UNIT :: "a\x00b\x00\x2d\x4e\n\x00"
		reps := SAVE_CHUNK / 6 + 4000
		raw := strings.repeat(UNIT, reps, context.temp_allocator)
		a: App
		defer app_destroy(&a)
		p := bt_path("large-utf16le")
		plat.file_delete(p)
		plat.file_write_atomic(p, transmute([]u8)raw)
		app_new_scratch(&a)
		ok := false
		got := ""
		utf8_len := 0
		if app_open_path(&a, p) {
			d := a.docs[a.active]
			utf8_len = d.pt.length
			err := doc_save_err(d, p)
			got = bt_disk(p)
			ok = d.enc == .UTF16LE && !d.had_bom && utf8_len > SAVE_CHUNK && err == .None && got == raw
		}
		// The reference encoder agrees too (b2 proved it writes no BOM unasked).
		ref := base.encode_from_utf8(transmute([]u8)strings.repeat("ab\u4e2d\n", reps, context.temp_allocator), .UTF16LE, false, context.temp_allocator)
		bt_chk(&bad, ok && string(ref) == raw, fmt.tprintf("7  %d bytes of UTF-8 (> SAVE_CHUNK %d): on disk %d bytes, head %v; equal to the fixture %v, reference equal %v", utf8_len, SAVE_CHUNK, len(got), bt_head(got), got == raw, string(ref) == raw))
		plat.file_delete(p)
		return
	}

	// --- 8: a BOM-less UTF-16 file the next open would read wrongly gets its BOM ---
	// Opened as UTF-16 by hand (Reopen as, the force_enc of doc_open_into)
	// because detection does not see it, or edited until it would not; saved;
	// opened again with detection alone. It must come back as the same encoding
	// and the same text.

	// What a plain open (no forced encoding) sees.
	@(private = "file")
	bt_reopen :: proc(p: string) -> (enc: base.Encoding, had_bom: bool, text: string) {
		d: Document
		if !doc_open_into(&d, p) {return .UTF8, false, "<could not open>"}
		enc, had_bom = d.enc, d.had_bom
		text = strings.clone(string(base.pt_collect(&d.pt, context.temp_allocator)), context.temp_allocator)
		doc_close(&d)
		return
	}

	@(private = "file")
	Bt_Reopen :: struct {
		name:   string,
		raw:    string, // the file another program wrote, no BOM
		force:  Maybe(base.Encoding), // Reopen as; nil: plain open
		top:    string, // typed at the start ("" none)
		tail:   string, // typed at the end ("" none)
		enc:    base.Encoding,
		text:   string, // the UTF-8 text after the edits
		bom:    string, // the BOM the save must write
		body16: string, // the UTF-16 bytes after the BOM
	}

	@(private = "file")
	bt_reopen_one :: proc(bad: ^int, c: Bt_Reopen) {
		p := bt_path(fmt.tprintf("reopen-%s", c.name))
		plat.file_delete(p)
		plat.file_write_atomic(p, transmute([]u8)c.raw)
		err := plat.Write_Error.None
		opened_as: base.Encoding
		{
			d: Document
			if !doc_open_into(&d, p, c.force) {
				bt_chk(bad, false, fmt.tprintf("8  %s: could not open", c.name))
				return
			}
			opened_as = d.enc
			if c.top != "" {
				d.cursor, d.anchor = 0, 0
				doc_insert_text(&d, transmute([]u8)c.top)
			}
			if c.tail != "" {
				d.cursor = d.pt.length
				d.anchor = d.cursor
				doc_insert_text(&d, transmute([]u8)c.tail)
			}
			err = doc_save_err(&d, p)
			doc_close(&d)
		}
		disk := bt_disk(p)
		want := strings.concatenate({c.bom, c.body16}, context.temp_allocator)
		enc, hb, text := bt_reopen(p)
		ok := opened_as == c.enc && err == .None && disk == want && enc == c.enc && text == c.text && hb == (c.bom != "")
		bt_chk(bad, ok, fmt.tprintf("8  %-28s opened as %v, saved head %v (want %v), reopened as %v bom=%v, same text %v", c.name, opened_as, bt_head(disk), bt_head(want), enc, hb, text == c.text))
		plat.file_delete(p)
	}

	@(private = "file")
	bt_reopen_part :: proc() -> (bad: int) {
		fmt.println("-- 8: saved so that the next open reads it right --")
		HI_LE :: "h\x00i\x00\r\x00\n\x00"
		HI_BE :: "\x00h\x00i\x00\r\x00\n"
		// "привет " in UTF-16 LE (U+043F 0440 0438 0432 0435 0442 0020).
		CYR_LE :: "\x3f\x04\x40\x04\x38\x04\x32\x04\x35\x04\x42\x04\x20\x00"
		LAT_LE :: "l\x00o\x00g\x00 \x00l\x00i\x00n\x00e\x00\r\x00\n\x00"
		cyr_raw := strings.concatenate({strings.repeat(CYR_LE, 400, context.temp_allocator), strings.repeat(LAT_LE, 50, context.temp_allocator)}, context.temp_allocator)
		cyr_text := strings.concatenate({strings.repeat("привет ", 400, context.temp_allocator), strings.repeat("log line\r\n", 50, context.temp_allocator)}, context.temp_allocator)
		lat_raw := strings.repeat(LAT_LE, 500, context.temp_allocator)
		lat_text := strings.repeat("log line\r\n", 500, context.temp_allocator)
		zh_le := strings.repeat("\x36\x04", 1500, context.temp_allocator) // "ж" (U+0436) in UTF-16 LE
		zh := strings.repeat("ж", 1500, context.temp_allocator)
		cases := []Bt_Reopen {
			{"short LE, reopened, edited", HI_LE, .UTF16LE, "", "X", .UTF16LE, "hi\r\nX", "\xff\xfe", HI_LE + "X\x00"},
			{"short BE, reopened, edited", HI_BE, .UTF16BE, "", "X", .UTF16BE, "hi\r\nX", "\xfe\xff", HI_BE + "\x00X"},
			{"short LE, reopened, unedited", HI_LE, .UTF16LE, "", "", .UTF16LE, "hi\r\n", "\xff\xfe", HI_LE},
			{"Cyrillic LE, reopened", cyr_raw, .UTF16LE, "", "X", .UTF16LE, strings.concatenate({cyr_text, "X"}, context.temp_allocator), "\xff\xfe", strings.concatenate({cyr_raw, "X\x00"}, context.temp_allocator)},
			{"Latin LE, Cyrillic typed on top", lat_raw, nil, zh, "", .UTF16LE, strings.concatenate({zh, lat_text}, context.temp_allocator), "\xff\xfe", strings.concatenate({zh_le, lat_raw}, context.temp_allocator)},
			// Detected right and edited a little: no BOM, the bytes stay the user's.
			{"Latin LE, one word on top", lat_raw, nil, "ok ", "", .UTF16LE, strings.concatenate({"ok ", lat_text}, context.temp_allocator), "", strings.concatenate({"o\x00k\x00 \x00", lat_raw}, context.temp_allocator)},
		}
		for c in cases {bt_reopen_one(&bad, c)}
		return
	}

	bom_test :: proc() -> int {
		bad := 0
		fmt.println("bomtest:")
		bad += bt_matrix_part()
		bad += bt_convert_part()
		bad += bt_session_part()
		bad += bt_large_part()
		bad += bt_reopen_part()
		return bad
	}
}
