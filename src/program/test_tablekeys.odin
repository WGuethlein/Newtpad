#+build-project-name !product
// Layer: program, tests -- `newtpad tablekeystest`: the table by keyboard and mouse,
// through the frame's own event procedure and its update phase.
//
// Part 1 walks the keys one by one. Part 2 is a random walk beside a model of the table
// that shares no code with it: after every key the whole file is compared byte for byte,
// so a cell edit that touched one byte outside its cell fails here. Part 3 is large files
// and the clock. The frame on screen is tools/drive/tablekeystest.py.
package main

import "core:fmt"
import "core:math/rand"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"
import "core:unicode/utf8"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	Tk :: struct {
		a:   App,
		w:   plat.Window,
		h:   Headless_Gpu,
		bad: int,
		d:   ^Document,
	}
	@(private = "file")
	TK_PX :: f32(14)
	@(private = "file")
	TK_CW :: f32(8)

	@(private = "file")
	tk_chk :: proc(t: ^Tk, ok: bool, label: string) {
		if !ok {t.bad += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	tk_open :: proc(t: ^Tk, content: string, delim: u8 = ',', eol := base.Line_Ending.LF) -> ^Document {
		d := new(Document)
		d^ = doc_from_content(transmute([]u8)strings.clone(content), "", .UTF8)
		d.eol = eol
		doc_saved_mark(d)
		d.table, d.table_delim = true, delim
		table_compute_widths(d, &t.h.text, TK_CW, TK_PX)
		d.table_cols = len(d.table_widths)
		app_activate(&t.a, app_add(&t.a, d))
		t.d = d
		delete(t.a.notice)
		t.a.notice = ""
		return d
	}
	@(private = "file")
	tk_shut :: proc(t: ^Tk) {
		for d in t.a.docs {if d != nil {d.modified = false}}
		for i in 0 ..< len(t.a.docs) {if t.a.docs[i] != nil {app_close(&t.a, i)}}
		t.d = nil
		free_all(context.temp_allocator)
	}
	@(private = "file")
	tk_rows :: proc(t: ^Tk) -> int {return table_visible_rows(t.d, f32(t.w.height), TK_PX)}

	// The events that wait, and the frame's update phase after them.
	@(private = "file")
	tk_run :: proc(t: ^Tk) {
		for plat.window_input_pending(&t.w) {
			fd: Frame_Doc
			_, _, _, _ = frame_doc_resync(&fd, &t.a, &t.h.text, &t.w, app_active(&t.a), 20, TK_PX, TK_CW)
			_ = frame_input(&t.a, &t.w, &t.h.text, &fd, 20, TK_PX, TK_CW)
			t.a.edits_dropped = false
		}
		tk_frame(t)
	}
	@(private = "file")
	tk_frame :: proc(t: ^Tk) {
		table_frame(&t.a, t.d, &t.h.text, TK_PX, TK_CW, f32(t.w.width), tk_rows(t))
		// The widths, as the draw makes them.
		if t.d.table && len(t.d.table_widths) == 0 {table_compute_widths(t.d, &t.h.text, TK_CW, TK_PX)}
		if t.d.table {
			table_widths_cover_visible(t.d, &t.h.text, tk_rows(t))
			t.d.table_cols = len(t.d.table_widths)
		}
	}
	@(private = "file")
	tk_key :: proc(t: ^Tk, key: plat.Key, ctrl := false, shift := false) {
		test_key(&t.w, key, ctrl = ctrl, shift = shift)
		tk_run(t)
	}
	@(private = "file")
	tk_type :: proc(t: ^Tk, s: string) {
		test_type(&t.w, s)
		tk_run(t)
	}
	@(private = "file")
	tk_clip :: proc() -> string {
		s, _ := plat.drive_clip_get(context.temp_allocator)
		return s
	}

	// The current cell as the user would name it: its text, and where it is.
	@(private = "file")
	tk_at :: proc(t: ^Tk) -> string {
		c, ok := table_cur(t.d)
		if !ok {return "none"}
		if c.below {return fmt.tprintf("below %d:", c.col)}
		return fmt.tprintf("%s%d:%s", "head " if c.head else "", c.col, table_shown_cell(t.d, c.p, c.col))
	}
	// ...and is it on the screen, whole or as much of it as fits?
	@(private = "file")
	tk_seen :: proc(t: ^Tk) -> bool {
		W := f32(t.w.width)
		r, ok := table_cur_rect(t.d, TK_PX, TK_CW, W, tk_rows(t))
		if !ok {return false}
		c, _ := table_cur(t.d)
		for k in table_cols_layout(t.d, TK_CW, W) {
			if k.c == c.col {return k.x >= table_gutter_w(t.d) - 1.5 && (r.w >= k.w - 1.5 || r.w >= table_view_w(t.d, W) - 1.5)}
		}
		return false
	}
	@(private = "file")
	tk_is :: proc(t: ^Tk, want: string, label: string) {
		got := tk_at(t)
		tk_chk(t, got == want && tk_seen(t), fmt.tprintf("%s: %s (is %q, seen %v)", label, want, got, tk_seen(t)))
	}
	@(private = "file")
	tk_text :: proc(t: ^Tk, want: string, label: string) {
		got := doc_debug_string(t.d)
		tk_chk(t, got == want, fmt.tprintf("%s: %q%s", label, want if len(want) < 90 else "the text", "" if got == want else fmt.tprintf(" (is %q)", got)))
	}
	@(private = "file")
	tk_press :: proc(t: ^Tk, row, col: int, count := 1, shift := false) {
		W := f32(t.w.width)
		for k in table_cols_layout(t.d, TK_CW, W) {
			if k.c != col {continue}
			t.w.mouse_x, t.w.mouse_y = i32(max(k.x, table_gutter_w(t.d)) + 12), i32(table_row_rect_y(TK_PX, row) + 5)
		}
		t.w.mouse_pressed, t.w.mouse_count, t.w.mouse_shift = true, count, shift
		table_press(&t.a, t.d, &t.h.text, &t.w, TK_PX, TK_CW, tk_rows(t))
		t.w.mouse_pressed = false
		tk_frame(t)
	}

	// A row with a new value waits in its place while the user is in it, and goes to its new one
	// however they leave: the random user found Shift and a click, and a search.
	@(private = "file")
	tk_waiting_row :: proc(t: ^Tk) {
		fmt.println("-- the row that waits --")
		for way in 0 ..< 5 {
			d := tk_open(t, "k,v\nb,1\nc,2\nd,3\ne,4\n")
			table_sort_set(d, 0, false)
			tk_frame(t)
			p, _ := table_sort_row_at(d, 2) // d
			table_cur_put(d, {p = p, col = 0})
			if way == 4 { // still open when Filter... is chosen
				f := table_field_on(d, p, 0)
				table_edit_begin(d, {p = p, col = 0}, f.s, f.e, f.val)
				clear(&d.table_edit_buf)
				table_filter_open(d, 1)
			} else {
				table_delete(&t.a, d)
			}
			tk_frame(t)
			first, _ := table_sort_row_at(d, 0)
			tk_chk(t, first != p, "the row of the current cell waits")
			switch way {
			case 0:
				tk_press(t, 0, 0)
			case 1:
				tk_press(t, 0, 0, 1, true)
			case 2:
				d.cursor, d.anchor = 5, 5 // a search that jumps
				tk_frame(t)
			case 3, 4:
				table_sort_scroll_top(d) // the marks of a filter were changed
			}
			first, _ = table_sort_row_at(d, 0)
			tk_chk(t, first == p && !d.table_cur.owed, fmt.tprintf("...and goes to its place after %s", "a click" if way == 0 else "Shift and a click" if way == 1 else "a search" if way == 2 else "a check mark"))
			tk_shut(t)
		}
	}

	tablekeys_test :: proc() -> int {
		t := new(Tk)
		defer free(t)
		if !headless_gpu_init(&t.h, 700, 400, "tablekeystest") {return 1}
		defer headless_gpu_destroy(&t.h)
		menu_init(&t.a.menu)
		t.a.settings = settings_default()
		t.w.width, t.w.height = 700, 400
		active_render_ctx_set_for_test(t)
		defer active_render_ctx = nil
		tk_moves(t)
		tk_edits(t)
		tk_undo_button(t)
		tk_undo_all(t)
		tk_message(t)
		tk_blocks(t)
		tk_header(t)
		tk_shapes(t)
		tk_places(t)
		tk_lost(t)
		tk_events(t)
		tk_random(t)
		tk_large(t)
		tk_waiting_row(t)
		app_destroy(&t.a)
		return t.bad
	}

	@(private = "file")
	g_tk_rc: Render_Ctx
	@(private = "file")
	active_render_ctx_set_for_test :: proc(t: ^Tk) {
		g_tk_rc = {gfx = &t.h.gfx, text = &t.h.text, app = &t.a, window = &t.w, px = TK_PX, char_w = TK_CW, line_h = 20}
		active_render_ctx = &g_tk_rc
	}

	@(private = "file")
	tk_grid :: proc(rows, cols: int) -> string {
		sb := strings.builder_make(context.temp_allocator)
		for c in 0 ..< cols {fmt.sbprintf(&sb, "%sh%d", "," if c > 0 else "", c)}
		strings.write_byte(&sb, '\n')
		for r in 1 ..= rows {
			for c in 0 ..< cols {fmt.sbprintf(&sb, "%s%c%d", "," if c > 0 else "", rune('a' + c), r)}
			strings.write_byte(&sb, '\n')
		}
		return strings.to_string(sb)
	}

	@(private = "file")
	tk_moves :: proc(t: ^Tk) {
		fmt.println("-- moving --")
		tk_open(t, tk_grid(100, 20))
		tk_key(t, .Escape)
		page := tk_rows(t) - 1
		tk_is(t, "0:a1", "a file as it was opened")
		tk_chk(t, t.d.cursor == 0, "...and the caret of the text was not moved for it")
		tk_key(t, .Right)
		tk_is(t, "1:b1", "Right")
		tk_key(t, .Down)
		tk_is(t, "1:b2", "Down")
		tk_key(t, .Left)
		tk_key(t, .Left)
		tk_is(t, "0:a2", "Left stops at the first column")
		tk_key(t, .Up)
		tk_is(t, "0:a1", "Up")
		tk_key(t, .Tab)
		tk_is(t, "1:b1", "Tab")
		tk_key(t, .Tab, shift = true)
		tk_key(t, .Tab, shift = true)
		tk_is(t, "head 19:h19", "Shift+Tab in front of the first cell: the last name of the header")
		tk_key(t, .Tab)
		tk_is(t, "0:a1", "...and Tab comes back")
		tk_key(t, .Enter)
		tk_is(t, "0:a2", "Enter")
		tk_key(t, .Enter, shift = true)
		tk_is(t, "0:a1", "Shift+Enter")
		tk_key(t, .End)
		tk_is(t, "19:t1", "End, sideways too")
		tk_key(t, .Tab)
		tk_is(t, "0:a2", "Tab after the last column")
		tk_key(t, .Tab, shift = true)
		tk_is(t, "19:t1", "Shift+Tab before the first")
		tk_key(t, .Home)
		tk_is(t, "0:a1", "Home")
		tk_key(t, .Right, ctrl = true)
		tk_is(t, "19:t1", "Ctrl+Right")
		tk_key(t, .Down, ctrl = true)
		tk_is(t, "19:t100", "Ctrl+Down")
		tk_key(t, .Right)
		tk_is(t, "19:t100", "nothing right of the last cell")
		tk_key(t, .Tab)
		tk_is(t, "below 0:", "Tab in the last cell: the empty row below")
		tk_key(t, .Down)
		tk_key(t, .Enter)
		tk_key(t, .Page_Down)
		tk_is(t, "below 0:", "...and nothing below that")
		tk_key(t, .Up)
		tk_is(t, "0:a100", "Up: the last row")
		tk_key(t, .Down)
		tk_is(t, "below 0:", "Down goes there too")
		tk_key(t, .Up, ctrl = true)
		tk_is(t, "0:a1", "Ctrl+Up")
		tk_key(t, .End, ctrl = true)
		tk_key(t, .Left, ctrl = true)
		tk_is(t, "0:a100", "Ctrl+Left")
		tk_key(t, .Up, ctrl = true)
		tk_is(t, "0:a1", "Ctrl+Up")
		tk_key(t, .End, ctrl = true)
		tk_is(t, "19:t100", "Ctrl+End")
		tk_key(t, .Home, ctrl = true)
		tk_is(t, "0:a1", "Ctrl+Home")
		tk_key(t, .Down)
		tk_key(t, .Down)
		tk_key(t, .Page_Down)
		tk_is(t, fmt.tprintf("0:a%d", 3 + page), "Page Down")
		p2, _ := table_row_start(t.d, 2)
		c, _ := table_cur(t.d)
		tk_chk(t, p2 == c.p, "...at the same place of the screen")
		tk_key(t, .Page_Up)
		tk_is(t, "0:a3", "Page Up")
		tk_key(t, .Page_Up)
		tk_is(t, "0:a1", "Page Up at the top")
		for _ in 0 ..< 30 {tk_key(t, .Page_Down)}
		tk_is(t, "0:a100", "Page Down to the end")
		// The wheel leaves the cell where it is; the next key comes back to it.
		doc_scroll(t.d, &t.h.text, -60, tk_rows(t))
		tk_frame(t)
		tk_chk(t, !tk_seen(t), "the wheel can go away from it")
		tk_key(t, .Up)
		tk_is(t, "0:a99", "...and a key brings it back")
		tk_chk(t, t.d.anchor == t.d.cursor && !t.d.modified, "no hidden selection, nothing changed")
		tk_shut(t)
	}

	@(private = "file")
	tk_edits :: proc(t: ^Tk) {
		fmt.println("-- editing --")
		tk_open(t, "h,i\nab,\"q\"\nc,\n")
		tk_type(t, "xyz")
		tk_chk(t, t.d.table_editing && !t.d.modified, "typing opens the cell, and writes nothing yet")
		tk_key(t, .Escape)
		tk_text(t, "h,i\nab,\"q\"\nc,\n", "Esc leaves the old value")
		tk_type(t, "xyz\n")
		tk_text(t, "h,i\nxyz,\"q\"\nc,\n", "typing replaces it")
		tk_is(t, "0:c", "...and Enter goes down")
		tk_key(t, .Z, ctrl = true)
		tk_text(t, "h,i\nab,\"q\"\nc,\n", "one undo step")
		tk_is(t, "0:ab", "...and the changed cell is current")
		tk_chk(t, !t.d.modified, "...and the tab is as it was saved")
		tk_key(t, .Right)
		tk_press(t, 5, 0)
		tk_is(t, "1:q", "a press below the last row does nothing")
		tk_key(t, .End, ctrl = true)
		tk_key(t, .Y, ctrl = true)
		tk_text(t, "h,i\nxyz,\"q\"\nc,\n", "redo")
		tk_is(t, "0:xyz", "...and the changed cell is current, from wherever")
		tk_key(t, .Z, ctrl = true)
		tk_key(t, .F2)
		tk_type(t, "!\t")
		tk_text(t, "h,i\nab!,\"q\"\nc,\n", "F2 adds to it")
		tk_is(t, "1:q", "...and Tab goes right")
		tk_type(t, "new")
		tk_key(t, .Right)
		tk_text(t, "h,i\nab!,\"new\"\nc,\n", "a cell in quotes stays in quotes; Right accepts what was typed")
		tk_key(t, .F2)
		tk_key(t, .Left)
		tk_key(t, .Left)
		tk_type(t, "-\n")
		tk_text(t, "h,i\nab!,\"n-ew\"\nc,\n", "after F2 the arrows move in the text")
		tk_is(t, "1:", "an empty cell")
		tk_type(t, "a,\"b\"")
		tk_key(t, .Enter, shift = true)
		tk_text(t, "h,i\nab!,\"n-ew\"\nc,\"a,\"\"b\"\"\"\n", "quotes where they are needed")
		tk_is(t, "1:n-ew", "Shift+Enter goes up")
		n := len(t.d.undo)
		tk_key(t, .Delete)
		tk_text(t, "h,i\nab!,\"\"\nc,\"a,\"\"b\"\"\"\n", "Delete empties the cell")
		tk_is(t, "1:", "...and stays on it")
		tk_key(t, .Delete)
		tk_chk(t, len(t.d.undo) == n + 1, "an empty cell deleted again is no undo step")
		tk_key(t, .Home)
		tk_key(t, .Backspace)
		tk_type(t, "z")
		tk_key(t, .Down)
		tk_text(t, "h,i\nz,\"\"\nc,\"a,\"\"b\"\"\"\n", "Backspace opens it empty; Down accepts")
		tk_is(t, "0:c", "...and goes down")
		// The mouse.
		tk_press(t, 0, 1)
		tk_chk(t, !t.d.table_editing, "a press opens nothing")
		tk_is(t, "1:", "...and makes the cell current")
		tk_press(t, 0, 0)
		tk_press(t, 0, 0, count = 2)
		tk_chk(t, t.d.table_editing && string(t.d.table_edit_buf[:]) == "z", "a double click opens it with what is in it")
		tk_type(t, "z")
		tk_press(t, 1, 0)
		tk_text(t, "h,i\nzz,\"\"\nc,\"a,\"\"b\"\"\"\n", "a press elsewhere accepts it")
		tk_is(t, "0:c", "...and goes there at once")
		// In the open cell.
		tk_type(t, "one two")
		tk_key(t, .A, ctrl = true)
		tk_key(t, .X, ctrl = true)
		tk_chk(t, tk_clip() == "one two" && len(t.d.table_edit_buf) == 0, "Ctrl+A and Ctrl+X in the open cell")
		tk_key(t, .V, ctrl = true)
		tk_key(t, .V, ctrl = true)
		tk_key(t, .Backspace, ctrl = true)
		tk_chk(t, len(t.d.table_edit_buf) == 0, "Ctrl+V, Ctrl+Backspace")
		tk_key(t, .Z, ctrl = true)
		tk_chk(t, string(t.d.table_edit_buf[:]) == "c", "Ctrl+Z puts the old value back in it")
		tk_key(t, .Escape)
		tk_chk(t, t.a.notice == "", fmt.tprintf("not one notice in all this (%q)", t.a.notice))
		// The commands that have no meaning here say so; the text stays.
		before := doc_debug_string(t.d)
		for c in ([]Command_Id{.Duplicate_Line, .Delete_Line, .Move_Line_Down, .Insert_Time_Date, .Delete_Word_Fwd, .Sort_Lines}) {
			delete(t.a.notice)
			t.a.notice = ""
			command_dispatch(c, {}, &t.a, &t.w, &t.h.text, 10)
			if doc_debug_string(t.d) != before || !strings.contains(t.a.notice, "table") {tk_chk(t, false, fmt.tprintf("%v in the table (%q)", c, t.a.notice))}
		}
		tk_shut(t)
	}

	@(private = "file")
	tk_blocks :: proc(t: ^Tk) {
		fmt.println("-- blocks --")
		SRC :: "h,i,j\na1,b1,c1\na2,\"b,2\",c2\na3,b3,c3\n"
		tk_open(t, SRC)
		tk_key(t, .Down, shift = true)
		tk_key(t, .Right, shift = true)
		tk_key(t, .C, ctrl = true)
		tk_chk(t, tk_clip() == "a1\tb1\r\na2\tb,2", fmt.tprintf("Shift+Down, Shift+Right, copy (%q)", tk_clip()))
		plat.drive_clip_set("")
		tk_key(t, .Apps)
		tk_chk(t, menu_row_label(&t.a, t.a.menu.ctx_items[0]) == "Copy cells", "the menu names the block")
		menu_run_pick(&t.a, t.a.menu.ctx_items[0], {}, &t.w, &t.h.text, tk_rows(t))
		tk_chk(t, tk_clip() == "a1\tb1\r\na2\tb,2", "...and copies it")
		tk_key(t, .Delete)
		tk_text(t, "h,i,j\n,,c1\n,\"\",c2\na3,b3,c3\n", "Delete empties the block")
		tk_key(t, .Z, ctrl = true)
		tk_text(t, SRC, "...in one undo step")
		tk_is(t, "0:a1", "...and its first cell is current")
		tk_key(t, .C, ctrl = true)
		tk_chk(t, tk_clip() == "a1", "a cell alone")
		tk_press(t, 1, 1)
		tk_press(t, 2, 2, shift = true)
		tk_key(t, .X, ctrl = true)
		tk_chk(t, tk_clip() == "b,2\tc2\r\nb3\tc3", fmt.tprintf("Shift+click, cut (%q)", tk_clip()))
		tk_text(t, "h,i,j\na1,b1,c1\na2,\"\",\na3,,\n", "...is gone")
		tk_key(t, .Home, ctrl = true)
		tk_key(t, .V, ctrl = true)
		tk_text(t, "h,i,j\n\"b,2\",c2,c1\nb3,\"c3\",\na3,,\n", "paste of a block")
		tk_is(t, "0:b,2", "...its first cell is current")
		b, _ := table_block(t.d)
		tk_chk(t, b.many && b.c0 == 0 && b.c1 == 1, "...and it is marked")
		tk_key(t, .Escape)
		b, _ = table_block(t.d)
		tk_chk(t, !b.many, "Esc ends the block")
		tk_key(t, .Z, ctrl = true)
		tk_key(t, .Z, ctrl = true)
		tk_text(t, SRC, "both back, one step each")
		// One value into every marked cell.
		plat.drive_clip_set("7\r\n")
		tk_key(t, .Home, ctrl = true)
		tk_key(t, .End, ctrl = true, shift = true)
		tk_key(t, .V, ctrl = true)
		tk_text(t, "h,i,j\n7,7,7\n7,\"7\",7\n7,7,7\n", "one value into a block")
		tk_key(t, .Z, ctrl = true)
		// More rows than there are.
		plat.drive_clip_set("x\ty\r\nz\t\"a \"\"b\"\"\"\r\n\"1\t2\"\t3\r\n")
		tk_key(t, .End, ctrl = true)
		tk_key(t, .Left)
		tk_key(t, .V, ctrl = true)
		tk_text(t, "h,i,j\na1,b1,c1\na2,\"b,2\",c2\na3,x,y\n,z,\"a \"\"b\"\"\"\n,1\t2,3\n", "rows that are not there are added at the end")
		tk_chk(t, strings.contains(t.a.notice, "2 rows were added"), fmt.tprintf("...and it is said (%q)", t.a.notice))
		tk_key(t, .Z, ctrl = true)
		tk_text(t, SRC, "...one step")
		tk_key(t, .End)
		tk_key(t, .V, ctrl = true)
		tk_text(t, SRC, "more columns than there are: nothing is pasted")
		tk_chk(t, strings.contains(t.a.notice, "Nothing was pasted. The copied cells have 2 columns, and the table has 1"), fmt.tprintf("...and it is said (%q)", t.a.notice))
		plat.drive_clip_set("\"two\r\nlines\"\tb")
		tk_key(t, .Home, ctrl = true)
		tk_key(t, .V, ctrl = true)
		tk_text(t, "h,i,j\ntwo lines,b,c1\na2,\"b,2\",c2\na3,b3,c3\n", "a line break in a cell is pasted as a space")
		tk_chk(t, t.a.notice == TABLE_BREAKS_NOTE, "...and it is said")
		tk_key(t, .Z, ctrl = true)
		// A copied row goes into every row of a marked block.
		plat.drive_clip_set("x\ty\r\n")
		tk_key(t, .Home, ctrl = true)
		tk_key(t, .Down, shift = true)
		tk_key(t, .Down, shift = true)
		tk_key(t, .V, ctrl = true)
		tk_text(t, "h,i,j\nx,y,c1\na2,\"b,2\",c2\na3,b3,c3\n", "two cells into a block one wide: once")
		tk_key(t, .Z, ctrl = true)
		tk_key(t, .Down, shift = true)
		tk_key(t, .Down, shift = true)
		tk_key(t, .Right, shift = true)
		tk_key(t, .V, ctrl = true)
		tk_text(t, "h,i,j\nx,y,c1\nx,\"y\",c2\nx,y,c3\n", "a row of two into three marked rows: each of them")
		tk_key(t, .Z, ctrl = true)
		tk_text(t, SRC, "...one step")
		// A block ends with any other edit: its rows can be others then.
		tk_key(t, .Down, shift = true)
		at := t.d.cursor
		doc_replace_range(t.d, 6, 0, transmute([]u8)string("NEW,ROW,1\n"))
		t.d.cursor, t.d.anchor = at, at
		b, _ = table_block(t.d)
		tk_chk(t, !b.many, "a block does not outlive an edit made elsewhere")
		tk_shut(t)
		tk_open(t, SRC)
		// Everything.
		tk_key(t, .A, ctrl = true)
		tk_key(t, .C, ctrl = true)
		tk_chk(t, tk_clip() == "a1\tb1\tc1\r\na2\tb,2\tc2\r\na3\tb3\tc3", fmt.tprintf("Ctrl+A, copy (%q)", tk_clip()))
		tk_shut(t)

		// The view stays on its rows when a block above the first of them, in the file, gets
		// longer. A sorted table can have that.
		tk_open(t, tk_grid(60, 2))
		table_sort_set(t.d, 0, true)
		tk_frame(t)
		for _ in 0 ..< 3 {tk_key(t, .Page_Down)}
		top, _ := table_row_start(t.d, 0)
		first := strings.clone(table_shown_cell(t.d, top, 0), context.temp_allocator)
		plat.drive_clip_set("long text\r\nlong text\r\n")
		tk_key(t, .Right)
		tk_key(t, .V, ctrl = true)
		top, _ = table_row_start(t.d, 0)
		tk_chk(t, table_shown_cell(t.d, top, 0) == first, fmt.tprintf("a paste leaves the view where it is (%q, was %q)", table_shown_cell(t.d, top, 0), first))
		tk_shut(t)
		tk_open(t, tk_grid(60, 2))
		for _ in 0 ..< 3 {tk_key(t, .Page_Down)}
		tk_key(t, .Up, ctrl = true)
		// ...and with the block off the screen above it (the wheel).
		tk_key(t, .Down, shift = true)
		t.d.top, _ = table_step(t.d, 6, 30)
		top = t.d.top
		first = strings.clone(table_shown_cell(t.d, top, 0), context.temp_allocator)
		res, _, _ := table_write(&t.a, t.d, {p = 6}, {rows = 2, cols = 1, cells = {"much longer"}, wide = 1})
		top, _ = table_row_start(t.d, 0)
		tk_chk(t, res == .Done && table_shown_cell(t.d, top, 0) == first && t.d.top == top, fmt.tprintf("a block written above the view: the same row on top (%q, was %q)", table_shown_cell(t.d, top, 0), first))
		tk_shut(t)

		// A row that is not sorted in yet takes its place before a block begins on it.
		tk_open(t, "n,x\n1,a\n2,b\n3,c\n4,d\n")
		table_sort_set(t.d, 0, false)
		tk_frame(t)
		tk_type(t, "35\t") // still on top, belongs last
		tk_key(t, .Up, shift = true)
		tk_key(t, .C, ctrl = true)
		tk_chk(t, tk_clip() == "d\r\na", fmt.tprintf("Shift+Up from a row whose sorted value changed: the row above in the new order (%q)", tk_clip()))
		tk_shut(t)

		// Pieces are never copied.
		tk_open(t, "h,i\na,\"l1\nl2\",c\nd,e\n")
		for col in 0 ..< 2 {
			plat.drive_clip_set("before")
			tk_key(t, .Home, ctrl = true)
			if col == 1 {tk_key(t, .Right)} else {tk_key(t, .Down)}
			tk_key(t, .C, ctrl = true)
			tk_chk(t, tk_clip() == "before" && strings.contains(t.a.notice, "Nothing was copied"), fmt.tprintf("a part of a longer record: nothing is copied (%q)", t.a.notice))
			free_notices(t)
		}
		tk_key(t, .A, ctrl = true)
		tk_key(t, .X, ctrl = true)
		tk_chk(t, tk_clip() == "before" && !t.d.modified, "...nor a block with such a row, and nothing is cut")
		free_notices(t)
		tk_key(t, .Home, ctrl = true)
		tk_key(t, .C, ctrl = true)
		tk_chk(t, tk_clip() == "a", "...a whole cell in front of it is")
		plat.drive_clip_set("before")
		tk_key(t, .Down, shift = true)
		tk_key(t, .C, ctrl = true)
		tk_chk(t, tk_clip() == "before", fmt.tprintf("...but not with the row below it, which begins inside the record (%q)", tk_clip()))
		free_notices(t)
		tk_shut(t)
		long := strings.repeat("x", 9000, context.temp_allocator)
		tk_open(t, fmt.tprintf("h,i\nd,e\na,%s\nb,c\n", long))
		plat.drive_clip_set("before")
		tk_key(t, .A, ctrl = true)
		tk_key(t, .C, ctrl = true)
		tk_chk(t, tk_clip() == "before" && strings.contains(t.a.notice, "8192"), fmt.tprintf("a line over the limit: nothing is copied (%q)", t.a.notice))
		free_notices(t)
		tk_shut(t)

		// The file's own line breaks and quotes.
		tk_open(t, "\"h\";\"i\"\r\n\"a\";\"b\"", ';', .CRLF)
		plat.drive_clip_set("1\t2\n3\t4")
		tk_key(t, .V, ctrl = true)
		tk_text(t, "\"h\";\"i\"\r\n\"1\";\"2\"\r\n\"3\";\"4\"", "a file in quotes, CRLF, no line break at its end")
		tk_shut(t)
	}

	@(private = "file")
	tk_header :: proc(t: ^Tk) {
		fmt.println("-- the header and the menus --")
		SRC :: "name,n\nc,3\na,1\nb,2\n"
		tk_open(t, SRC)
		tk_key(t, .Up)
		tk_is(t, "head 0:name", "Up from the first row")
		tk_key(t, .Right)
		tk_is(t, "head 1:n", "Right")
		tk_key(t, .Enter)
		tk_chk(t, table_sorted(t.d) && !t.d.table_sort.keys[0].desc && t.d.table_sort.keys[0].col == 1, "Enter sorts")
		tk_is(t, "head 1:n", "...and the header keeps the keyboard")
		tk_key(t, .Down)
		tk_is(t, "1:1", "Down: the first row of the new order")
		tk_key(t, .Down)
		tk_key(t, .Down)
		tk_is(t, "1:3", "Down goes by the sorted rows")
		tk_key(t, .Up, ctrl = true)
		tk_is(t, "1:1", "Ctrl+Up: the first row")
		tk_key(t, .Up, ctrl = true)
		tk_is(t, "head 1:n", "...and once more: the header")
		tk_key(t, .Enter)
		tk_chk(t, t.d.table_sort.keys[0].desc, "Enter again: the other way round")
		tk_key(t, .Left)
		tk_key(t, .Enter, shift = true)
		tk_chk(t, t.d.table_sort.nkeys == 2 && t.d.table_sort.keys[1].col == 0, "Shift+Enter adds a second column")
		tk_key(t, .C, ctrl = true)
		tk_chk(t, tk_clip() == "name", "copy of a name")
		tk_type(t, "x")
		tk_key(t, .Delete)
		tk_key(t, .V, ctrl = true)
		tk_text(t, SRC, "the names are not written")
		tk_chk(t, strings.contains(t.a.notice, "column names"), fmt.tprintf("...and it is said (%q)", t.a.notice))
		tk_key(t, .Apps)
		tk_chk(t, t.a.menu.ctx && t.a.menu.target.surface == .Table_Header && t.a.menu.item >= 0, "the menu key: the column's menu")
		menu_close(&t.a)
		tk_key(t, .Down)
		tk_key(t, .Apps)
		c, _ := t.a.menu.target.v.(Cell_Target)
		cur, _ := table_cur(t.d)
		tk_chk(t, t.a.menu.ctx && t.a.menu.target.surface == .Table_Cell && c.line == cur.p && c.col == 0, "the menu key on a cell: the cell's menu")
		menu_run_pick(&t.a, {cmd = .Table_Sort_Asc}, {}, &t.w, &t.h.text, tk_rows(t))
		tk_run(t)
		tk_chk(t, table_sorted(t.d) && t.d.table_sort.nkeys == 1 && t.d.table_sort.keys[0].col == 0, "...which sorts by its column")
		tk_is(t, "0:a", "...and the top row is current")
		// A row goes to its place when the user leaves it.
		tk_type(t, "zz\t")
		tk_is(t, "1:1", "Tab stays in the row")
		p, _ := table_row_start(t.d, 0)
		cur, _ = table_cur(t.d)
		tk_chk(t, p == cur.p, "...which stays where it is")
		tk_key(t, .Down)
		tk_is(t, "1:2", "Down: the row that was below")
		got, _, _ := table_block_text(t.d, {p0 = table_row_start_or_zero(t.d, 0), p1 = table_row_start_or_zero(t.d, 2), c0 = 0, c1 = 0}, allocator = context.temp_allocator)
		tk_chk(t, got == "b\r\nc\r\nzz", fmt.tprintf("...and now it is sorted in (%q)", got))
		tk_key(t, .Z, ctrl = true)
		tk_is(t, "0:a", "undo: the changed cell")
		tk_chk(t, table_sorted(t.d), "...and still sorted")
		tk_shut(t)
	}
	@(private = "file")
	table_row_start_or_zero :: proc(d: ^Document, r: int) -> int {
		p, _ := table_row_start(d, r)
		return p
	}

	@(private = "file")
	tk_shapes :: proc(t: ^Tk) {
		fmt.println("-- other shapes of a table --")
		tk_open(t, "h,i,j\na,b,c\nd\n\ne,f,g\n")
		tk_key(t, .End)
		tk_key(t, .Down)
		tk_is(t, "2:", "a short row: the column stays")
		tk_key(t, .Down)
		tk_key(t, .Down)
		tk_is(t, "2:g", "...and is there again below")
		tk_key(t, .Up)
		tk_key(t, .Up)
		tk_type(t, "x\n")
		tk_text(t, "h,i,j\na,b,c\nd,,x\n\ne,f,g\n", "a cell that a short row does not have")
		tk_type(t, "y\n")
		tk_text(t, "h,i,j\na,b,c\nd,,x\n,,y\ne,f,g\n", "...and an empty line")
		tk_key(t, .Z, ctrl = true)
		tk_is(t, "2:", "undo: the same column")
		tk_shut(t)

		tk_open(t, "h\nonly")
		tk_key(t, .Tab)
		tk_key(t, .Down)
		tk_is(t, "below 0:", "one column, one row, no line break at the end")
		tk_key(t, .Up)
		tk_type(t, "x\n")
		tk_text(t, "h\nx", "...the value")
		tk_type(t, "y\n")
		tk_text(t, "h\nx\ny", "...and one more: a new row")
		tk_key(t, .Z, ctrl = true)
		tk_text(t, "h\nx", "undo")
		tk_is(t, "below 0:", "...the empty row again")
		tk_shut(t)

		tk_open(t, "a,b\n")
		tk_is(t, "below 0:", "a header and nothing below it: the empty row")
		for k in ([]plat.Key{.Down, .Page_Down, .Delete, .Enter, .Apps}) {tk_key(t, k)}
		tk_key(t, .Down, ctrl = true)
		tk_key(t, .End, ctrl = true)
		tk_key(t, .A, ctrl = true)
		tk_key(t, .C, ctrl = true)
		tk_text(t, "a,b\n", "...takes every key and stays")
		tk_key(t, .Up)
		tk_is(t, "head 1:b", "...with the header above it")
		tk_key(t, .Down)
		tk_key(t, .Home)
		tk_type(t, "1\t2\t3\n")
		tk_text(t, "a,b\n1,2\n3,\n", "...and values are typed in it")
		tk_shut(t)
		tk_open(t, "a,b")
		plat.drive_clip_set("1\t2\r\n3\t4\r\n")
		tk_key(t, .V, ctrl = true)
		tk_text(t, "a,b\n1,2\n3,4", "a paste under a header, no line break at its end")
		tk_key(t, .Z, ctrl = true)
		tk_text(t, "a,b", "...undone")
		tk_shut(t)

		tk_open(t, "")
		for k in ([]plat.Key{.Down, .Up, .Tab, .End, .Delete, .Enter, .Apps, .Page_Down, .Page_Up}) {tk_key(t, k)}
		tk_key(t, .Up, ctrl = true)
		tk_text(t, "", "an empty text takes every key")
		tk_type(t, "x")
		app_settle_cell_edits(&t.a)
		tk_frame(t)
		tk_type(t, "x\ny\n")
		tk_text(t, "xx\ny\n", "...and values, with a save in the middle of the first")
		menu_close(&t.a)
		tk_shut(t)
		tk_open(t, "")
		tk_key(t, .V, ctrl = true)
		tk_text(t, "1,2\n3,4\n", "...and a paste of any width")
		tk_shut(t)

		d := tk_open(t, "1,2\n3,4\n")
		d.table_headerless = true
		tk_is(t, "0:1", "no header: the first line is a row")
		tk_key(t, .Up)
		tk_is(t, "0:1", "...and nothing is above it")
		tk_type(t, "9\n")
		tk_text(t, "9,2\n3,4\n", "...and it is edited like any other")
		tk_shut(t)

		// A record of two lines: shown, passed over, never written.
		ML :: "h,i\na,\"l1\nl2\",c\nd,e\n"
		tk_open(t, ML)
		tk_key(t, .Right)
		tk_type(t, "x")
		tk_text(t, ML, "a cell that goes on in the next line")
		tk_chk(t, strings.contains(t.a.notice, "continues on the next line"), fmt.tprintf("...says so (%q)", t.a.notice))
		tk_key(t, .Down)
		tk_key(t, .Delete)
		tk_text(t, ML, "...and the next line")
		tk_key(t, .Home, ctrl = true)
		tk_key(t, .End, ctrl = true, shift = true)
		tk_key(t, .Delete)
		tk_text(t, ML, "a block with one such cell: nothing of it is written")
		tk_key(t, .Escape)
		tk_key(t, .Left)
		tk_type(t, "D\n")
		tk_text(t, "h,i\na,\"l1\nl2\",c\nD,e\n", "...and the row after it is written")
		tk_shut(t)

		// The check for such records is kept from cell to cell, and an edit in the text drops it.
		d = tk_open(t, "h,i\na,b\nc,d\ne,f\n")
		_, _ = table_line_open(d, 12)
		_, why := table_line_open(d, 8)
		tk_chk(t, why == .None, "a row between two others")
		doc_replace_range(d, 6, 0, transmute([]u8)string("\"")) // a,"b
		_, why = table_line_open(d, 9)
		tk_chk(t, why == .Continuation, fmt.tprintf("...that a quote typed above it makes a part of a longer record (%v)", why))
		tk_shut(t)

		// A long text in an open cell: the box grows, and shows the end of it.
		tk_open(t, "h,i\na,b\n")
		tk_type(t, strings.repeat("0123456789", 20, context.temp_allocator))
		b := table_edit_box(t.d, &t.h.text, TK_PX, TK_CW, f32(t.w.width), tk_rows(t))
		tk_chk(t, b.ok && b.x + b.w <= table_right(f32(t.w.width)) + 0.5 && b.off > 0 && b.end == 200, fmt.tprintf("a long text shows its end, in the window (%d to %d)", b.off, b.end))
		tk_key(t, .Escape)
		tk_shut(t)
	}

	// Table to text and back, a find, a session: one place.
	@(private = "file")
	tk_places :: proc(t: ^Tk) {
		fmt.println("-- one place with the text --")
		d := tk_open(t, tk_grid(200, 6))
		for _ in 0 ..< 3 {tk_key(t, .Page_Down)}
		tk_key(t, .Right)
		tk_key(t, .Right)
		at := tk_at(t)
		cur := d.cursor
		tk_key(t, .T, ctrl = true)
		tk_chk(t, !d.table && d.cursor == cur && strings.has_prefix(doc_debug_string(d)[d.cursor:], at[2:]), fmt.tprintf("Ctrl+T: the caret is at the beginning of %q", at))
		tk_key(t, .T, ctrl = true)
		tk_frame(t)
		tk_is(t, at, "Ctrl+T again")
		tk_key(t, .T, ctrl = true)
		doc_set_caret_for_test(d, cur + 1)
		tk_key(t, .Down)
		mid := d.cursor
		tk_key(t, .T, ctrl = true)
		tk_chk(t, d.table && d.cursor == mid, "from the middle of a word: the caret is left alone")
		c, _ := table_cur(d)
		tk_chk(t, c.col == 2, "...and the word's cell is current")
		// Something else moves the caret: a find.
		i := strings.index(doc_debug_string(d), "f150")
		d.anchor, d.cursor = i, i + 4
		tk_frame(t)
		tk_is(t, "5:f150", "a find brings its cell on the screen")
		tk_key(t, .C, ctrl = true)
		tk_chk(t, tk_clip() == "f150", "...and copy takes the cell")
		tk_shut(t)

		// A line over 8,192 bytes is several rows, and one can begin inside a character. The
		// message there says "Edit it in the text view": what is typed there then must not
		// cut the character in two (randomuser.py).
		for keys in ([][]plat.Key{{.Down, .Down, .Down}, {.End, .Up}, {.End}}) {
			d = tk_open(t, fmt.tprintf("a,b\n1,2\n%s", strings.repeat("日本,", 3000, context.temp_allocator)))
			for key in keys {tk_key(t, key, ctrl = key == .End)}
			tk_chk(t, base.pt_char_floor(&d.pt, d.cursor) == d.cursor, fmt.tprintf("a row inside a long line: the caret at %d is not inside a character (%v)", d.cursor, keys))
			tk_key(t, .T, ctrl = true)
			tk_type(t, "Z")
			tk_chk(t, !d.table && d.modified && utf8.valid_string(doc_debug_string(d)), "...and a letter typed in the text view cuts none")
			free_notices(t)
			tk_shut(t)
		}
	}
	@(private = "file")
	doc_set_caret_for_test :: proc(d: ^Document, at: int) {d.cursor, d.anchor = at, at}

	// Another program replaces the file while a cell is open.
	@(private = "file")
	tk_lost :: proc(t: ^Tk) {
		fmt.println("-- the file is replaced under an open cell --")
		dir := os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator)
		path := fmt.aprintf("%s\\tk_big.csv", dir)
		defer delete(path)
		line :: "name of the thing,another column,12345,a last cell\n"
		mine, theirs := strings.repeat(line, 360_000), strings.repeat("name of the thing,another column,99999,a last cell\n", 360_000)
		defer {delete(mine);delete(theirs)}
		for how in ([]string{"Enter", "a press elsewhere", "closing the tab", "closing the window"}) {
			if err := os.write_entire_file(path, transmute([]u8)mine); err != nil {tk_chk(t, false, fmt.tprintf("%q is written (%v)", path, err));return}
			app_open_path(&t.a, path)
			d := app_active(&t.a)
			if d == nil || d.fsrc == nil {tk_chk(t, false, fmt.tprintf("the large file opens as one (%q, %d, %q, %v)", d.path if d != nil else "", d.pt.length if d != nil else 0, t.a.notice, os.exists(path)));return}
			d.table, d.table_delim, d.table_headerless = true, ',', true
			table_compute_widths(d, &t.h.text, TK_CW, TK_PX)
			d.table_cols = len(d.table_widths)
			t.d = d
			tk_key(t, .Down)
			tk_type(t, "My value")
			opened := d.table_editing
			plat.file_write_atomic(path, transmute([]u8)theirs)
			tabs := app_live_count(&t.a)
			stays := true
			switch how {
			case "Enter":
				tk_key(t, .Enter)
			case "a press elsewhere":
				tk_press(t, 3, 1)
			case "closing the tab":
				request_close_tab(&t.a, t.a.active, &t.w)
				stays = app_live_count(&t.a) == tabs
				tk_frame(t)
			case "closing the window":
				t.w.should_close = true
				stays = window_close_request(&t.a, &t.w, false, false) && !t.w.should_close
				tk_frame(t)
			}
			body := doc_debug_string(d)
			tk_chk(t, opened && stays && body == theirs && !d.modified, fmt.tprintf("%s: the new file is shown, whole; the value is not written into another row", how))
			tk_chk(t, t.a.notice_id == .Cell_Lost && strings.contains(t.a.notice, "My value"), fmt.tprintf("...and it is on the screen (%q)", t.a.notice))
			plat.drive_clip_set("")
			command_dispatch(.Table_Copy_Lost, {}, &t.a, &t.w, &t.h.text, 10)
			tk_chk(t, tk_clip() == "My value", "...and its button copies it")
			notice_next(&t.a)
			if how == "Enter" || how == "a press elsewhere" {
				// The person looks up, waits, and types a letter at the cell that is selected now.
				time.sleep((TYPED_HELD_MS + 100) * time.Millisecond)
				tk_frame(t)
				tk_type(t, "8")
				tk_chk(t, d.table_editing && string(d.table_edit_buf[:]) == "8", fmt.tprintf("...after a pause, a letter replaces the value of the cell (%q)", string(d.table_edit_buf[:])))
				table_edit_cancel(d)
			}
			tk_shut(t)
		}
		os.remove(path)
	}

	// --- what happens while a cell is open -----------------------------------------
	//
	// The person types, something happens that is not their own "I am done", and they type
	// on. The file must be what it is without that event: each case runs twice, and the run
	// without the event is the answer.

	@(private = "file")
	Tk_Event :: enum {
		None,
		Append,
		Rewrite, // by another program; the row is the same afterwards
		Wheel,
		Wheel_Away,
		Wheel_Short,
		Wheel_Sideways,
		Save,
		Autosave,
		Sign_Out,
		Close_Canceled,
		Other_Tab,
		Smaller,
		Palette,
	}

	@(private = "file")
	tk_events :: proc(t: ^Tk) {
		fmt.println("-- an event while a cell is open --")
		dir := os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator)
		path := fmt.aprintf("%s\\tk_event.csv", dir)
		defer delete(path)
		sb := strings.builder_make()
		defer strings.builder_destroy(&sb)
		strings.write_string(&sb, "name,qty,city\npear,3,Oslo\n")
		for i in 0 ..< 60 {fmt.sbprintf(&sb, "n%d,%d,x\n", i, i)}
		full := strings.to_string(sb)
		SHORT :: "name,qty,city\npear,3,Oslo\nfig,7,Lima\n"
		ADDED :: "kiwi,9,Rome\n"

		Next :: struct {
			name: string,
			run:  proc(t: ^Tk),
		}
		nexts := []Next {
			{"a letter", proc(t: ^Tk) {tk_type(t, "5")}},
			{"a word", proc(t: ^Tk) {tk_type(t, " Smith")}},
			{"Backspace", proc(t: ^Tk) {tk_key(t, .Backspace)}},
			{"Left, a letter", proc(t: ^Tk) {tk_key(t, .Left);tk_type(t, "9")}},
			{"Esc", proc(t: ^Tk) {tk_key(t, .Escape)}},
			{"Enter, a letter", proc(t: ^Tk) {tk_key(t, .Enter);tk_type(t, "8")}},
			{"Tab, a letter", proc(t: ^Tk) {tk_key(t, .Tab);tk_type(t, "8")}},
			{"Ctrl+A, a letter", proc(t: ^Tk) {tk_key(t, .A, ctrl = true);tk_type(t, "z")}},
		}
		How :: enum {
			Over, // `12` over 3
			Added, // F2 and `!` on pear
			Opened, // F2 on pear, nothing typed yet
			New_Row, // in the empty row below the last
		}
		one :: proc(t: ^Tk, path, body: string, how: How, ev: Tk_Event, next: Next) -> (got: string, open_seen: bool) {
			app_open_path(&t.a, path)
			d := app_active(&t.a)
			d.table, d.table_delim = true, ','
			clear(&d.table_widths)
			t.d = d
			tk_frame(t)
			tk_key(t, .Home, ctrl = true)
			switch how {
			case .Over:
				tk_key(t, .Right)
				tk_type(t, "12")
			case .Added:
				tk_key(t, .F2)
				tk_type(t, "!")
			case .Opened:
				tk_key(t, .F2)
			case .New_Row:
				tk_key(t, .Down, ctrl = true)
				tk_key(t, .Down)
				tk_type(t, "12")
			}
			wheel :: proc(t: ^Tk, dy, dx: int) {
				t.w.scroll_delta, t.w.hscroll_delta = dy, dx
				frame_wheel(&t.a, &t.h.gfx, &t.h.text, &t.w, t.d, TK_PX, TK_CW, tk_rows(t), tk_rows(t))
				tk_frame(t)
			}
			switch ev {
			case .None:
			case .Append:
				tf_append(path, transmute([]u8)string(ADDED))
				doc_take_disk_change(d, plat.file_stamp(path), &t.h.text)
			case .Rewrite:
				_ = os.write_entire_file(path, transmute([]u8)strings.concatenate({"NAME", body[4:]}, context.temp_allocator))
				// The size is the same, and the file's clock has steps of up to 16 ms: a later time.
				if st, err := os.stat(path, context.temp_allocator); err == nil {
					later := time.time_add(st.modification_time, time.Second)
					os.change_times(path, later, later)
				}
				doc_take_disk_change(d, plat.file_stamp(path), &t.h.text)
			case .Wheel, .Wheel_Short:
				wheel(t, 1, 0)
			case .Wheel_Away:
				wheel(t, 30 if how != .New_Row else -30, 0)
			case .Wheel_Sideways:
				wheel(t, 0, 3)
			case .Save:
				save_request(&t.a, d, path, &t.w)
			case .Autosave:
				_ = session_save(&t.a, false)
			case .Sign_Out:
				c := End_Session_Ctx{app = &t.a, owns = true}
				_ = on_end_session(&c, false)
			case .Close_Canceled:
				request_close_tab(&t.a, t.a.active, &t.w)
				question_drop_all(&t.a)
			case .Other_Tab:
				slot := t.a.active
				app_new_scratch(&t.a)
				app_activate(&t.a, slot)
			case .Smaller:
				t.w.height = 220
			case .Palette:
				palette_open(&t.a)
				palette_close(&t.a)
			}
			t.d = app_active(&t.a)
			tk_frame(t)
			open_seen = t.d.table_editing
			next.run(t)
			tk_key(t, .Enter)
			t.w.height = 400
			got = doc_debug_string(t.d)
			return
		}
		cases, bad, closed := 0, 0, 0
		for how in How {
			for next in nexts {
				answers: [2]string
				for ev in Tk_Event {
					// Closed by the switch to another tab, and Esc and the arrows then have no
					// field to work in. What was typed is there all the same (below).
					if ev == .Other_Tab && (next.name[0] == 'L' || next.name[0] == 'E' || next.name[0] == 'C') {continue}
					if ev == .Close_Canceled && how == .Opened {continue} // nothing to ask about: it closes
					// The save wrote it: Esc leaves that.
					if ev == .Save && next.name == "Esc" {continue}
					body := SHORT if ev == .Wheel_Short else full
					_ = os.write_entire_file(path, transmute([]u8)body)
					got, open := one(t, path, body, how, ev, next)
					defer delete(got)
					k := 1 if ev == .Wheel_Short else 0
					if ev == .None {
						answers[0] = strings.clone(got)
						tk_shut(t)
						_ = os.write_entire_file(path, transmute([]u8)string(SHORT))
						answers[1], _ = one(t, path, SHORT, how, .None, next)
						tk_shut(t)
						continue
					}
					want := answers[k]
					#partial switch ev {
					case .Append:
						// The new row is in the file too, before a row that was typed at the end.
						if how == .New_Row {
							want = strings.concatenate({full, ADDED, want[len(full):]}, context.temp_allocator)
						} else {
							want = strings.concatenate({want, ADDED}, context.temp_allocator)
						}
					case .Rewrite:
						if how == .Opened {want = strings.concatenate({"NAME", want[4:]}, context.temp_allocator)}
					}
					cases += 1
					if !open {closed += 1}
					if got != want {
						bad += 1
						if bad < 12 {
							diff := 0
							for diff < min(len(got), len(want)) && got[diff] == want[diff] {diff += 1}
							tk_chk(t, false, fmt.tprintf("%v, %v, then %s: %q, want %q", how, ev, next.name, got[max(0, diff - 12):min(len(got), diff + 20)], want[max(0, diff - 12):min(len(want), diff + 20)]))
						}
					}
					tk_shut(t)
				}
				delete(answers[0])
				delete(answers[1])
			}
		}
		tk_chk(t, bad == 0 && cases > 280 && closed < cases / 8, fmt.tprintf("%d cases: the file is what it is without the event (%d wrong; the cell stayed open in %d)", cases, bad, cases - closed))
		os.remove(path)

		// A search ends the edit, and its cell is the current one.
		SRC :: "n,q\npear,1\nfig,2\nkiwi,3\n"
		for late in ([]bool{false, true}) {
			tk_open(t, SRC)
			tk_key(t, .F2)
			tk_type(t, "1")
			if late {
				i := strings.index(doc_debug_string(t.d), "kiwi")
				t.d.anchor, t.d.cursor = i, i + 4 // a search that ended while the cell was open
				tk_frame(t)
			} else {
				tk_key(t, .F, ctrl = true)
				tk_chk(t, !t.d.table_editing && t.d.find.active, "Ctrl+F ends the edit")
				tk_type(t, "kiwi\n")
				tk_key(t, .Escape)
			}
			tk_is(t, "0:kiwi", "the found cell is current")
			tk_type(t, "7\n")
			tk_text(t, "n,q\npear1,1\nfig,2\n7,3\n", "...and what is typed goes there")
			tk_shut(t)
		}

		// A column of values, typed to the end and on.
		tk_open(t, "n,q\na,1\n")
		tk_key(t, .Right)
		tk_type(t, "10\n20\n30\n")
		tk_text(t, "n,q\na,10\n,20\n,30\n", "Enter on the last row: each value in a row of its own")
		tk_key(t, .End, ctrl = true)
		tk_type(t, "A\tB\tC\tD\n")
		tk_text(t, "n,q\na,10\n,20\n,A\nB,C\nD,\n", "Tab in the last cell: the next row")
		tk_shut(t)
		d := tk_open(t, "n,q\na,1\nb,1\n")
		table_filter_to_value(d, 0, 4)
		tk_frame(t)
		tk_key(t, .Home, ctrl = true)
		tk_key(t, .Right)
		tk_type(t, "10\n20\n")
		tk_text(t, "n,q\na,1020\nb,1\n", "under a filter there is no new row, and nothing typed is replaced")
		tk_chk(t, strings.contains(t.a.notice, "Clear the filter"), fmt.tprintf("...and it is said (%q)", t.a.notice))
		free_notices(t)
		tk_shut(t)
		// In a sorted table a new row goes to its place, and the next one is still new.
		d = tk_open(t, "n\n1\n5\n9\n")
		table_sort_set(d, 0, false)
		tk_frame(t)
		tk_key(t, .End, ctrl = true)
		tk_key(t, .Down)
		tk_type(t, "4")
		app_settle_cell_edits(&t.a)
		tk_frame(t)
		tk_type(t, "2\n6\n")
		tk_text(t, "n\n1\n5\n9\n42\n6\n", "a sorted table, a save while a new value is typed")
		tk_shut(t)
	}

	// --- the random walk ---------------------------------------------------------

	@(private = "file")
	Mc :: struct { // a cell of the model
		val:    string,
		quoted: bool,
	}
	@(private = "file")
	Ml :: struct { // a line of it
		cells: []Mc,
		eol:   string,
		open:  int, // from this cell on it cannot be written (len+1: all can be)
	}
	@(private = "file")
	Model :: struct {
		lines: []Ml,
		head:  bool,
		delim: u8,
		cols:  int, // what the program's table has
	}

	@(private = "file")
	m_needs :: proc(m: ^Model, v: string) -> bool {
		for i in 0 ..< len(v) {if v[i] == m.delim || v[i] == '"' || v[i] == '\n' || v[i] == '\r' {return true}}
		return false
	}
	@(private = "file")
	m_raw :: proc(sb: ^strings.Builder, c: Mc) {
		if !c.quoted {strings.write_string(sb, c.val);return}
		strings.write_byte(sb, '"')
		for i in 0 ..< len(c.val) {
			if c.val[i] == '"' {strings.write_byte(sb, '"')}
			strings.write_byte(sb, c.val[i])
		}
		strings.write_byte(sb, '"')
	}
	@(private = "file")
	m_text :: proc(m: ^Model, starts: ^[dynamic]int = nil) -> string {
		sb := strings.builder_make(context.temp_allocator)
		for l in m.lines {
			if starts != nil {append(starts, strings.builder_len(sb))}
			for c, i in l.cells {
				if i > 0 {strings.write_byte(&sb, m.delim)}
				if i == l.open {
					strings.write_byte(&sb, '"') // the opening quote only
					strings.write_string(&sb, c.val)
				} else if l.open < 0 && i == 0 {
					strings.write_string(&sb, c.val)
					strings.write_byte(&sb, '"') // the closing one
				} else {
					m_raw(&sb, c)
				}
			}
			strings.write_string(&sb, l.eol)
		}
		return strings.to_string(sb)
	}
	@(private = "file")
	m_clone :: proc(m: Model) -> (o: Model) {
		o = m
		o.lines = make([]Ml, len(m.lines), context.temp_allocator)
		for l, i in m.lines {o.lines[i] = {slice.clone(l.cells, context.temp_allocator), l.eol, l.open}}
		return
	}
	// Can the cell be written?
	@(private = "file")
	m_can :: proc(l: Ml, c: int) -> bool {return l.open >= 0 && c < l.open}
	@(private = "file")
	m_set :: proc(m: ^Model, li, c: int, v: string, style_of: ^Mc = nil) {
		l := &m.lines[li]
		if c < len(l.cells) {
			if l.cells[c].val == v {return}
			l.cells[c] = {v, l.cells[c].quoted || m_needs(m, v)}
			return
		}
		if v == "" {return}
		style := style_of.quoted if style_of != nil else l.cells[len(l.cells) - 1].quoted
		cells := make([]Mc, c + 1, context.temp_allocator)
		copy(cells, l.cells)
		cells[c] = {v, style || m_needs(m, v)}
		l.cells = cells
		l.open = max(l.open, 1000)
	}

	// A last line that is empty and has no line break is no line of the file any more.
	@(private = "file")
	m_drop :: proc(m: ^Model) {
		l := m.lines[len(m.lines) - 1]
		if l.eol == "" && len(l.cells) == 1 && l.cells[0] == {} {m.lines = m.lines[:len(m.lines) - 1]}
	}

	@(private = "file")
	m_word :: proc(m: ^Model) -> string {
		alphabet := []string{"a", "b", "7", " ", "é", "漢", ",", ";", "\t", "\"", "x", "0", "-", "|"}
		n := rand.int_max(5)
		sb := strings.builder_make(context.temp_allocator)
		for _ in 0 ..< n {strings.write_string(&sb, alphabet[rand.int_max(len(alphabet))])}
		return strings.to_string(sb)
	}

	@(private = "file")
	m_make :: proc() -> (m: Model) {
		delims := [4]u8{',', ';', '\t', '|'}
		m.delim = delims[rand.int_max(4)]
		m.head = rand.int_max(4) > 0
		cols := 1 + rand.int_max(5)
		n := 1 + rand.int_max(30)
		eol := "\r\n" if rand.int_max(2) == 0 else "\n"
		all_quoted := rand.int_max(3) == 0
		lines := make([dynamic]Ml, context.temp_allocator)
		for i in 0 ..< n {
			k := cols
			if i > 0 && rand.int_max(8) == 0 {k = 1 + rand.int_max(cols + 1)}
			cells := make([]Mc, k, context.temp_allocator)
			for &c in cells {
				c.val = m_word(&m)
				c.quoted = all_quoted || m_needs(&m, c.val) || rand.int_max(6) == 0
				// A quote inside a cell that is in none is only a character.
				if !all_quoted && len(c.val) > 1 && c.val[0] != '"' && strings.index_byte(c.val, m.delim) < 0 && rand.int_max(2) == 0 {c.quoted = false}
			}
			append(&lines, Ml{cells, "\n" if rand.int_max(40) == 0 else eol, 1000})
			if i > 0 && i < n - 1 && rand.int_max(20) == 0 {
				// One record on two lines.
				a, b := &lines[len(lines) - 1], make([]Mc, 2, context.temp_allocator)
				a.open = len(a.cells) - 1
				a.cells[a.open].val = "first line"
				b[0].val, b[1].val = "second line", "z"
				append(&lines, Ml{b, eol, -1})
			}
		}
		if rand.int_max(3) == 0 {lines[len(lines) - 1].eol = ""}
		m.lines = lines[:]
		// The last line must not be empty without its line break: that is no row.
		last := &m.lines[len(m.lines) - 1]
		if last.eol == "" && len(last.cells) == 1 && last.cells[0].val == "" && !last.cells[0].quoted {last.cells[0].val = "e"}
		return
	}

	@(private = "file")
	M_State :: struct {
		m:      Model,
		li, c:  int, // the cell that the edit AFTER this state changed first
		cli, cc: int, // ...and the one BEFORE it
	}

	@(private = "file")
	tk_random :: proc(t: ^Tk) {
		fmt.println("-- a random walk beside a model --")
		seeds := 400
		edits, moves, refusals, undos, sorted_ops := 0, 0, 0, 0, 0
		trace := os.get_env("TK_TRACE", context.temp_allocator) != ""
		walk: for seed in 0 ..< seeds {
			rand.reset(u64(seed) + 9000)
			tk_shut(t)
			m := m_make()
			d := tk_open(t, m_text(&m), m.delim, .CRLF if m.lines[0].eol == "\r\n" else .LF)
			d.table_headerless = !m.head
			clear(&d.table_widths)
			tk_frame(t)
			first := 1 if m.head else 0
			if len(m.lines) <= first {continue}
			history := make([dynamic]M_State, context.temp_allocator)
			append(&history, M_State{m = m_clone(m)})
			now := 0
			tk_key(t, .Home, ctrl = true)
			li, col := first, 0
			bl, resume := false, false // in the empty row below the last; a letter goes on with the value
			for step in 0 ..< 60 {
				if len(m.lines) == 0 {break}
				m.cols = table_col_count(d)
				starts := make([dynamic]int, context.temp_allocator)
				_ = m_text(&m, &starts)
				order := make([dynamic]int, context.temp_allocator) // the rows of the view, as line numbers
				if table_indexed(d) {
					sorted_ops += 1
					for pos in 0 ..< table_sort_rows(d) {
						off, _ := table_sort_row_at(d, pos)
						k, found := slice.binary_search(starts[:], off)
						if !found {tk_chk(t, false, fmt.tprintf("seed %d step %d: the view has a row at %d, where no line begins", seed, step, off));break walk}
						append(&order, k)
					}
				} else {
					for k in first ..< len(m.lines) {append(&order, k)}
				}
				pos, here := slice.linear_search(order[:], li)
				if bl {
					pos = len(order)
				} else if !here {
					// Hidden by the filter: where is the user now?
					c, ok := table_cur(d)
					if !ok {break}
					li, _ = slice.binary_search(starts[:], c.p)
					col = c.col
					pos, _ = slice.linear_search(order[:], li)
				}
				rows := tk_rows(t)
				what := ""
				changed := false
				write :: proc(m: ^Model, order: []int, pos, col, h, w: int, val: proc(ctx: rawptr, r, c: int) -> string, ctx: rawptr) -> bool {
					for r in 0 ..< h {
						if pos + r >= len(order) {break}
						l := m.lines[order[pos + r]]
						for c in col ..< col + w {if !m_can(l, c) {return false}}
					}
					for r in 0 ..< h {
						if pos + r >= len(order) {break}
						was := m.lines[order[pos + r]].cells
						end := was[len(was) - 1] // the style of the row before the paste
						for c in 0 ..< w {m_set(m, order[pos + r], col + c, val(ctx, r, c), &end)}
					}
					m_drop(m)
					return true
				}
				switch op := rand.int_max(20); op {
				case 0 ..< 8:
					moves += 1
					keys := [10]plat.Key{.Up, .Down, .Left, .Right, .Tab, .Enter, .Home, .End, .Page_Up, .Page_Down}
					k := keys[rand.int_max(10)]
					ctrl := rand.int_max(5) == 0 && k != .Tab && k != .Enter && k != .Page_Up && k != .Page_Down
					shift := rand.int_max(4) == 0 && (k == .Tab || k == .Enter)
					what = fmt.tprintf("%v ctrl %v shift %v", k, ctrl, shift)
					last := len(order) - 1
					npos := pos
					filtered := table_filtered(d)
					if bl {
						to := -1
						#partial switch k {
						case .Up:
							to = 0 if ctrl else last
						case .Enter:
							if shift {to = last}
						case .Page_Up:
							to = max(0, last - (max(rows - 1, 1) - 1))
						case .Left:
							col = 0 if ctrl else max(0, col - 1)
						case .Right:
							col = m.cols - 1 if ctrl else min(m.cols - 1, col + 1)
						case .Home:
							col = 0
							if ctrl {to = 0}
						case .End:
							col = m.cols - 1
							if ctrl {to = last}
						case .Tab:
							if !shift {col = min(m.cols - 1, col + 1)} else if col > 0 {col -= 1} else {to, col = last, m.cols - 1}
						}
						if len(order) == 0 && (k == .Up || k == .Enter && shift || k == .Page_Up || k == .Tab && shift && col == m.cols - 1 && to >= -1) {continue}
						if to >= 0 && len(order) > 0 {li, bl = order[to], false}
						resume = false
						tk_key(t, k, ctrl = ctrl, shift = shift)
						break
					}
					if (k == .Down && !ctrl || k == .Enter && !shift) && pos == last && !filtered {bl = true}
					#partial switch k {
					case .Up:
						npos = 0 if ctrl else pos - 1
					case .Down:
						npos = last if ctrl else pos + 1
					case .Enter:
						npos = pos - 1 if shift else pos + 1
					case .Page_Up:
						npos = max(0, pos - max(rows - 1, 1)) if pos > 0 else -1
					case .Page_Down:
						npos = pos + max(rows - 1, 1)
					case .Left:
						col = 0 if ctrl else max(0, col - 1)
					case .Right:
						col = m.cols - 1 if ctrl else min(m.cols - 1, col + 1)
					case .Home:
						col = 0
						if ctrl {npos = 0}
					case .End:
						col = m.cols - 1
						if ctrl {npos = last}
					case .Tab:
						if shift {
							if col > 0 {col -= 1} else if pos > 0 {npos = pos - 1;col = m.cols - 1} else {continue}
						} else {
							if col < m.cols - 1 {col += 1} else if pos < last {npos = pos + 1;col = 0} else if !filtered {bl, col = true, 0}
						}
					}
					if (k == .Up && pos == 0 || k == .Enter && shift && pos == 0 || k == .Page_Up && pos == 0) && k != .Page_Up {continue} // the header has its own test
					resume = false
					if !bl {li = order[clamp(npos, 0, last)]}
					tk_key(t, k, ctrl = ctrl, shift = shift)
				case 8 ..< 12:
					// Type a value, or add to one, and leave by Enter, Tab or Esc.
					v := m_word(&m)
					add := rand.int_max(3) == 0
					leave := rand.int_max(5)
					if v == "" && !add || m.delim == '\t' && strings.index_byte(v, '\t') >= 0 || strings.index_byte(v, '\t') >= 0 {continue}
					add = add || resume
					event := rand.int_max(6) // while it is typed: 0 the wheel, 1 a save, 2 another tab and back
					if table_filtered(d) && event == 2 {event = 5} // the row can hide then, and the next one is current
					what = fmt.tprintf("type %q add %v leave %d event %d below %v", v, add, leave, event, bl)
					last_line := m.lines[len(m.lines) - 1]
					can := m_can(m.lines[li], col) if !bl else last_line.open >= len(last_line.cells)
					if !can {
						if add {tk_key(t, .F2)} else {tk_type(t, "q")}
						if d.table_editing {tk_chk(t, false, fmt.tprintf("seed %d step %d: a cell opened that cannot be written", seed, step));break walk}
						refusals += 1
						break
					}
					old := ""
					if !bl && col < len(m.lines[li].cells) {old = m.lines[li].cells[col].val}
					v0 := old if add else ""
					// Write `val` where the user is. A new line is as wide as the first one, in the
					// style of the last one.
					put :: proc(m: ^Model, li: ^int, bl: ^bool, col: int, val: string, eol: string) -> bool {
						if !bl^ {
							l := m.lines[li^]
							if col < len(l.cells) && l.cells[col].val == val || col >= len(l.cells) && val == "" {return false}
							m_set(m, li^, col, val)
							m_drop(m)
							if li^ >= len(m.lines) {bl^ = true}
							return true
						}
						if val == "" {return false}
						lines := make([dynamic]Ml, context.temp_allocator)
						append(&lines, ..m.lines)
						q := &lines[len(lines) - 1]
						style, tail, brk := q.cells, q.eol, q.eol
						if brk == "" {brk = lines[len(lines) - 2].eol if len(lines) > 1 else eol}
						q.eol = brk
						cells := make([]Mc, max(len(m.lines[0].cells), col + 1), context.temp_allocator)
						for &c, k in cells {
							if k == col {c.val = val}
							c.quoted = k < len(style) && style[k].quoted || m_needs(m, c.val)
						}
						append(&lines, Ml{cells, tail, 1000})
						m.lines = lines[:]
						li^, bl^ = len(lines) - 1, false
						return true
					}
					keep :: proc(history: ^[dynamic]M_State, now: ^int, m: Model, was, wc: int) {
						resize(history, now^ + 1)
						history[now^].li, history[now^].c = was, wc
						append(history, M_State{m = m_clone(m), cli = was, cc = wc})
						now^ += 1
					}
					eol := "\r\n" if d.eol == .CRLF else "\n"
					was, wc := li if !bl else len(m.lines), col
					if add {tk_key(t, .F2)}
					cut := 0
					for r, i in v {if i > 0 && rand.int_max(2) == 0 {cut = i};_ = r}
					tk_type(t, v[:cut])
					flushed := false
					if cut > 0 || add {
						switch event {
						case 0:
							t.w.scroll_delta = rand.int_max(9) - 4
							frame_wheel(&t.a, &t.h.gfx, &t.h.text, &t.w, d, TK_PX, TK_CW, rows, rows)
							tk_frame(t)
						case 1:
							app_settle_cell_edits(&t.a)
							tk_frame(t)
							flushed = put(&m, &li, &bl, col, strings.concatenate({v0, v[:cut]}, context.temp_allocator), eol)
							if bl {li = len(m.lines)}
							if flushed {keep(&history, &now, m, was, wc)}
						case 2:
							table_edit_settle(d)
							tk_frame(t)
							if put(&m, &li, &bl, col, strings.concatenate({v0, v[:cut]}, context.temp_allocator), eol) {keep(&history, &now, m, was, wc)}
							// A sorted row is in its place now.
							clear(&order)
							starts3 := make([dynamic]int, context.temp_allocator)
							_ = m_text(&m, &starts3)
							if table_indexed(d) {
								for k in 0 ..< table_sort_rows(d) {
									off, _ := table_sort_row_at(d, k)
									n, _ := slice.binary_search(starts3[:], off)
									append(&order, n)
								}
							} else {
								for k in first ..< len(m.lines) {append(&order, k)}
							}
							if leave == 0 && cut == len(v) {leave = 1}
							if !d.table_editing && cut == len(v) {tk_key(t, .F2)}
						}
					}
					tk_type(t, v[cut:])

					switch leave {
					case 0:
						tk_key(t, .Escape)
						if flushed {
							now -= 1
							m = m_clone(history[now].m)
							li, bl = was, was >= len(m.lines)
						}
						resume = false
					case:
						new_line := bl
						if new_line {was = len(m.lines)} else {was = li}
						if put(&m, &li, &bl, col, strings.concatenate({v0, v}, context.temp_allocator), eol) {
							keep(&history, &now, m, was, wc)
							edits += 1
						}
						made := new_line && !bl
						if new_line && !bl || flushed || event == 2 {
							// Where the row is in the view now.
							at, found := slice.linear_search(order[:], li)
							pos = at if found else len(order) - 1
						}
						last := len(order) - 1
						filtered := table_filtered(d)
						to_bl, to_li, to_col := bl, li, col
						if leave < 3 {
							if made || (!bl && pos == last && !filtered) {to_bl = true} else if !bl && pos < last {to_li = order[pos + 1]}
							tk_key(t, .Enter)
						} else {
							if col < m.cols - 1 {
								to_col += 1
							} else if made || (!bl && pos == last && !filtered) {
								to_bl, to_col = true, 0
							} else if !bl && pos < last {
								to_li, to_col = order[pos + 1], 0
							}
							tk_key(t, .Tab)
						}
						resume = to_bl == bl && to_li == li && to_col == col
						bl, li, col = to_bl, to_li, to_col
					}
				case 12 ..< 14:
					// Delete a block.
					if bl {continue}
					resume = false
					h, w := 1 + rand.int_max(3), 1 + rand.int_max(3)
					h, w = min(h, len(order) - pos), min(w, m.cols - col)
					if d.table_cur.owed {h, w = 1, 1} // Shift+arrow puts the row in its place first
					for _ in 1 ..< h {tk_key(t, .Down, shift = true)}
					for _ in 1 ..< w {tk_key(t, .Right, shift = true)}
					bl, _ := table_block(d)
					what = fmt.tprintf("delete %d x %d (%v)", h, w, bl)
					tk_key(t, .Delete)
					before := m_text(&m)
					if !write(&m, order[:], pos, col, h, w, proc(_: rawptr, _, _: int) -> string {return ""}, nil) {
						refusals += 1
						li, col = order[pos + h - 1], col + w - 1 // still marked, the moving corner is current
					} else if m_text(&m) != before {
						changed = true
					} else {
						if h * w > 1 {li, col = order[pos + h - 1], col + w - 1}
					}
				case 14 ..< 17:
					// Paste a block.
					h, w := 1 + rand.int_max(4), 1 + rand.int_max(3)
					Pasted :: struct {
						cells: []string,
						w:     int,
					}
					pc := Pasted{make([]string, h * w, context.temp_allocator), w}
					sb := strings.builder_make(context.temp_allocator)
					for &c, i in pc.cells {
						c = m_word(&m)
						if i > 0 {strings.write_string(&sb, "\r\n" if i % w == 0 else "\t")}
						// Quoted as a spreadsheet does it.
						if len(c) > 0 && c[0] == '"' || strings.index_byte(c, '\t') >= 0 {
							q, _ := strings.replace_all(c, `"`, `""`, context.temp_allocator)
							fmt.sbprintf(&sb, "\"%s\"", q)
						} else {
							strings.write_string(&sb, c)
						}
					}
					strings.write_string(&sb, "\r\n")
					plat.drive_clip_set(strings.to_string(sb))
					what = fmt.tprintf("paste %d x %d %q", h, w, strings.to_string(sb))
					before := m_text(&m)
					value :: proc(ctx: rawptr, r, c: int) -> string {p := (^Pasted)(ctx);return p.cells[r * p.w + c]}
					resume = false
					fits := col + w <= m.cols
					more := pos + h - len(order)
					last := m.lines[len(m.lines) - 1]
					open_end := last.open < len(last.cells) && more > 0
					old_n := len(m.lines)
					if fits && !open_end && (bl || write(&m, order[:], pos, col, h, w, value, &pc)) {
						if more > 0 {
							// New lines, as wide as the first line, in the style of the last one.
							lines := make([dynamic]Ml, context.temp_allocator)
							append(&lines, ..m.lines)
							end := &lines[len(lines) - 1]
							eol := end.eol
							if eol == "" {eol = lines[len(lines) - 2].eol if len(lines) > 1 else ("\r\n" if d.eol == .CRLF else "\n")}
							tail := end.eol
							end.eol = eol
							width := max(len(m.lines[0].cells), col + w)
							for r in h - more ..< h {
								cells := make([]Mc, width, context.temp_allocator)
								for &c, k in cells {
									if k >= col && k < col + w {c.val = pc.cells[r * w + k - col]}
									// The style of the last line as it was BEFORE the paste.
									q := history[now].m.lines[len(m.lines) - 1].cells
									c.quoted = k < len(q) && q[k].quoted || m_needs(&m, c.val)
								}
								append(&lines, Ml{cells, eol if r < h - 1 else tail, 1000})
							}
							m.lines = lines[:]
						}
						if bl {li, bl = old_n, false}
						changed = m_text(&m) != before
					} else {
						refusals += 1
					}
					tk_key(t, .V, ctrl = true)
				case 17:
					bl, resume = false, false
					if table_indexed(d) && rand.int_max(2) == 0 {
						what = "sort and filter off"
						table_view_reset(d)
						table_sort_scroll_top(d)
						tk_frame(t)
						li = first
						break
					}
					what = fmt.tprintf("sort by %d", col)
					table_sort_set(d, col, rand.int_max(2) == 0)
					tk_frame(t)
					off, _ := table_sort_row_at(d, 0)
					li, _ = slice.binary_search(starts[:], off)
				case 18:
					if bl {continue}
					c, _ := table_cur(d)
					what = fmt.tprintf("filter to the value of %d", col)
					if table_filter_to_value(d, col, c.p) != .Kept {continue}
					resume = false
					table_sort_scroll_top(d)
					tk_frame(t)
					if off, ok := table_sort_row_at(d, 0); ok {li, _ = slice.binary_search(starts[:], off)}
				case:
					if rand.int_max(3) > 0 && now > 0 {
						what = "undo"
						now -= 1
						m = m_clone(history[now].m)
						li, col = history[now].li, history[now].c
						tk_key(t, .Z, ctrl = true)
						bl = li >= len(m.lines)
					} else if now + 1 < len(history) {
						what = "redo"
						now += 1
						m = m_clone(history[now].m)
						li, col = history[now].cli, history[now].cc
						tk_key(t, .Y, ctrl = true)
						bl = li >= len(m.lines)
					} else {
						continue
					}
					undos += 1
					resume = false
				}
				if !bl && li >= len(m.lines) {bl = true}
				if changed {
					// The first cell that is another one now, in the order of the FILE: that is
					// where an undo goes.
					fl, fc := li, col
					old := history[now].m
					find: for l, i in m.lines {
						if i >= len(old.lines) {fl, fc = i, col;break}
						for c in 0 ..< max(len(l.cells), len(old.lines[i].cells)) {
							a := l.cells[c] if c < len(l.cells) else Mc{val = "\x00"}
							b := old.lines[i].cells[c] if c < len(old.lines[i].cells) else Mc{val = "\x00"}
							if a != b {fl, fc = i, c;break find}
						}
					}
					resize(&history, now + 1)
					history[now].li, history[now].c = fl, fc
					append(&history, M_State{m = m_clone(m), cli = fl, cc = fc})
					now += 1
					edits += 1
				}
				if trace && resume != d.table_cur.resume {fmt.printfln("    %d %s: resume %v, the model %v; filtered %v", step, what, d.table_cur.resume, resume, table_filtered(d))}
				want := m_text(&m)
				if got := doc_debug_string(d); got != want {
					tk_chk(t, false, fmt.tprintf("seed %d step %d, %s at line %d column %d: (%v %v, %q) the file is\n%q\nand must be\n%q", seed, step, what, li, col, table_indexed(d), bl, t.a.notice, got, want))
					break walk
				}
				if table_faulty(d) != "" {
					tk_chk(t, false, fmt.tprintf("seed %d step %d, %s: %s", seed, step, what, table_faulty(d)))
					break walk
				}
				// The current cell, where the model can say it: a filter can hide the row, and an
				// undo of a block names its first change.
				starts2 := make([dynamic]int, context.temp_allocator)
				_ = m_text(&m, &starts2)
				c, ok := table_cur(d)
				if ok && !table_filtered(d) && (bl != c.below || bl && (c.col != col || c.p != d.pt.length || !tk_seen(t))) {
					tk_chk(t, false, fmt.tprintf("seed %d step %d, %s: below %v column %d, seen %v; it must be below %v column %d of %q", seed, step, what, c.below, c.col, tk_seen(t), bl, col, want))
					break walk
				}
				if ok && !bl && li < len(starts2) && !table_filtered(d) {
					want_p := starts2[li]
					good := c.p == want_p && !c.head && c.col == col
					if !good || !tk_seen(t) {
						tk_chk(t, false, fmt.tprintf("seed %d step %d, %s: at offset %d column %d, seen %v; it must be line %d (%d) column %d, order %v indexed %v, of %q", seed, step, what, c.p, c.col, tk_seen(t), li, want_p, col, order[:], table_indexed(d), want))
						break walk
					}
				}
				if ok {
					// Go on from what the program says, where the model did not check it.
					if !c.below && !c.head {li, _ = slice.binary_search(starts2[:], c.p)}
					col, bl = c.col, c.below
				} else {
					break // the filter hides every row
				}
				d.table_cur.block = false
				free_notices(t)
			}
			if d.modified != (now != 0) && now == 0 && !d.modified {continue}
		}
		tk_chk(t, edits > 3000 && moves > 3000 && refusals > 200 && undos > 500 && sorted_ops > 1000, fmt.tprintf("%d tables: %d edits, %d moves, %d refusals, %d undos and redos, %d steps in a sorted or filtered view; the file was byte for byte right after each", seeds, edits, moves, refusals, undos, sorted_ops))
	}
	@(private = "file")
	free_notices :: proc(t: ^Tk) {
		for t.a.notice != "" {notice_next(&t.a)}
	}
	// Anything about the table that is wrong by itself.
	@(private = "file")
	table_faulty :: proc(d: ^Document) -> string {
		if d.anchor != d.cursor {return "a hidden selection"}
		if d.table_editing {return "a cell is still open"}
		if table_indexed(d) {
			for off in ts_offs(d) {
				if off > 0 && table_byte_at(d, off - 1) != '\n' {return "a row of the index begins inside a line"}
			}
		}
		return ""
	}

	// Large tables: nothing walks the file for a key.
	@(private = "file")
	tk_large :: proc(t: ^Tk) {
		fmt.println("-- large --")
		N :: 5_000_000
		sb := strings.builder_make(0, 96 * 1024 * 1024)
		strings.write_string(&sb, "id,name,n\n")
		for i in 1 ..= N {
			strings.write_int(&sb, i)
			strings.write_string(&sb, ",abc,")
			strings.write_int(&sb, i % 97)
			strings.write_byte(&sb, '\n')
		}
		d := tk_open(t, strings.to_string(sb))
		strings.builder_destroy(&sb)
		tk_frame(t)
		slowest: time.Duration
		at := ""
		timed :: proc(t: ^Tk, key: plat.Key, ctrl := false, shift := false) -> time.Duration {
			t0 := time.tick_now()
			tk_key(t, key, ctrl = ctrl, shift = shift)
			return time.tick_since(t0)
		}
		for k in ([]plat.Key{.Down, .Page_Down, .Page_Down, .End, .Up}) {
			if e := timed(t, k); e > slowest {slowest, at = e, fmt.tprintf("%v", k)}
			if e := timed(t, k, ctrl = k == .Down || k == .End || k == .Up); e > slowest {slowest, at = e, fmt.tprintf("Ctrl+%v", k)}
		}
		tk_chk(t, slowest < 60 * time.Millisecond, fmt.tprintf("5 million rows: the slowest key is %s, %v", at, slowest))
		tk_key(t, .End, ctrl = true)
		tk_is(t, fmt.tprintf("2:%d", N % 97), "Ctrl+End in 5 million rows")
		t0 := time.tick_now()
		for _ in 0 ..< 5 {if !d.table_editing {tk_key(t, .F2)}} // this build scans slowly
		first := time.tick_since(t0)
		tk_key(t, .Escape)
		free_notices(t)
		tk_type(t, "x\n")
		tk_chk(t, strings.has_suffix(tk_tail(d), ",abc,x\n"), fmt.tprintf("the last cell of them is typed over, after %v (once for a file: the check of every row before it)", first))
		tk_key(t, .Z, ctrl = true)
		// All of them: too much for the clipboard and for one delete, and said at once.
		tk_key(t, .A, ctrl = true)
		t0 = time.tick_now()
		tk_key(t, .C, ctrl = true)
		copied := time.tick_since(t0)
		tk_chk(t, strings.contains(t.a.notice, "too large to copy"), fmt.tprintf("a copy of all is refused after %v (%q)", copied, t.a.notice))
		free_notices(t)
		t0 = time.tick_now()
		tk_key(t, .Delete)
		tk_chk(t, strings.contains(t.a.notice, "Nothing was deleted. The limit is") && d.pt.length > 60_000_000, fmt.tprintf("...and a delete of all after %v (%q)", time.tick_since(t0), t.a.notice))
		free_notices(t)
		tk_shut(t)

		// The largest write there is, sorted and not.
		for sorted in ([]bool{false, true}) {
			d = tk_open(t, tk_grid(99_000, 4))
			if sorted {table_sort_set(d, 0, true)}
			tk_key(t, .A, ctrl = true)
			c := &d.table_cur
			c.far_col = 0
			before := d.pt.length
			t0 = time.tick_now()
			tk_key(t, .Delete)
			took := time.tick_since(t0)
			gone := before - d.pt.length
			t0 = time.tick_now()
			tk_key(t, .Z, ctrl = true)
			tk_chk(t, gone > 99_000 * 4 && d.pt.length == before && took < 6 * time.Second, fmt.tprintf("99,000 cells deleted in one step, sorted %v: %v, undone in %v", sorted, took, time.tick_since(t0)))
			tk_shut(t)
		}
	}
	// The Undo button of the "Replaced" card while a cell is open: what is being typed counts.
	@(private = "file")
	tk_undo_button :: proc(t: ^Tk) {
		fmt.println("-- the Undo button of a replace, with an open cell --")
		for typed in ([]bool{true, false}) {
			tk_open(t, "h,i\npin,q\nfig,r\n")
			t.d.table = false
			find_open(t.d, true, true)
			find_input_rune(t.d, 'i')
			append(&t.d.find.replace, "III")
			find_wait(t.d)
			command_dispatch(.Find_Replace_All, {}, &t.a, nil, nil, 20)
			tk_chk(t, replace_undo_live(&t.a), fmt.tprintf("the replace is made, and its card has the button (%q)", t.a.notice))
			find_close(t.d)
			t.d.table = true
			tk_frame(t)
			tk_press(t, 1, 1)
			if typed {tk_type(t, "mine")} else {tk_key(t, .F2)}
			tk_chk(t, t.d.table_editing, "a cell is open")
			command_dispatch(.Replace_Undo, {}, &t.a, nil, nil, 20)
			if typed {
				tk_text(t, "h,III\npIIIn,q\nfIIIg,mine\n", "the value is written, and the replace stays")
				tk_chk(t, strings.contains(t.a.notice, "The text changed after the replace"), fmt.tprintf("...and it says why (%q)", t.a.notice))
				tk_key(t, .Z, ctrl = true)
				tk_key(t, .Z, ctrl = true)
			}
			tk_text(t, "h,i\npin,q\nfig,r\n", "two undo steps bring everything back" if typed else "a cell that was only opened does not stop it")
			free_notices(t)
			tk_shut(t)
		}
	}

	// Undo in the table of a Replace all that was made in the text and changed the header too:
	// a cell of the rows stays current, and Enter does not sort.
	@(private = "file")
	tk_undo_all :: proc(t: ^Tk) {
		fmt.println("-- the undo of a replace that changed the header too --")
		tk_open(t, "hi,i\npin,q\nfig,r\n")
		t.d.table = false
		find_open(t.d, true, true)
		find_input_rune(t.d, 'i')
		append(&t.d.find.replace, "III")
		find_wait(t.d)
		command_dispatch(.Find_Replace_All, {}, &t.a, nil, nil, 20)
		find_close(t.d)
		t.d.table = true
		tk_frame(t)
		tk_press(t, 1, 1)
		tk_key(t, .Z, ctrl = true)
		tk_text(t, "hi,i\npin,q\nfig,r\n", "the text is as it was")
		tk_is(t, "0:pin", "a cell of the rows is current")
		tk_key(t, .Enter)
		tk_chk(t, !table_indexed(t.d), "Enter does not sort")
		free_notices(t)
		tk_shut(t)
	}

	// A message that comes up takes rows from the table: the cell that was in the last one
	// is brought into sight, and one that the person scrolled away from is not.
	@(private = "file")
	tk_message :: proc(t: ^Tk) {
		fmt.println("-- a message comes up under the rows --")
		sb := strings.builder_make() // tk_shut frees the temporary memory
		defer strings.builder_destroy(&sb)
		strings.write_string(&sb, "h,i\n")
		for k in 0 ..< 200 {fmt.sbprintf(&sb, "r%d,x\n", k)}
		for away in ([]bool{false, true}) {
			d := tk_open(t, strings.to_string(sb))
			tk_frame(t)
			last := tk_rows(t) - 1
			tk_press(t, last, 0, 2)
			tk_type(t, "abc")
			if away {
				d.top, _ = table_step(d, d.top, 60)
				tk_frame(t)
			}
			top := d.top
			d.note_h = 90
			tk_frame(t)
			box := table_edit_box(d, &t.h.text, TK_PX, TK_CW, f32(t.w.width), tk_rows(t))
			if away {
				tk_chk(t, d.table_editing && !box.ok && d.top == top, fmt.tprintf("scrolled away before: the view stays (%d, %d)", d.top, top))
			} else {
				tk_chk(t, tk_rows(t) <= last && d.table_editing && box.ok, fmt.tprintf("the open cell of row %d is in sight with %d rows left", last, tk_rows(t)))
			}
			d.table_editing = false
			tk_shut(t)
		}
	}

	@(private = "file")
	tk_tail :: proc(d: ^Document) -> string {
		n := min(40, d.pt.length)
		b := make([]u8, n, context.temp_allocator)
		base.pt_read(&d.pt, d.pt.length - n, b)
		return string(b)
	}
}
