// Layer: program -- what each command does when there are several carets (carets.odin).
package main

import fmt "src:say"
import "core:hash"
import "core:time"
import "core:unicode/utf8"
import base "src:base"
import plat "src:platform"

// A new command does not compile before somebody has decided this for it. A wrong answer here is
// no danger for the text: a list of carets that does not fit the text any more counts for
// nothing (carets_on).
Carets_Class :: enum u8 {
	Each, // runs once for each caret
	Keep, // has nothing to do with the caret, or brings carets of its own (undo): the usual code runs
	End, // acts at the main caret, or changes the view: the others end, and the usual code runs
	Refuse, // it would do something else than a person expects of several places: it says so
}

carets_class :: proc(cmd: Command_Id, shift: bool) -> Carets_Class {
	switch cmd {
	case .Cursor_Left, .Cursor_Right, .Cursor_Up, .Cursor_Down, .Cursor_Home, .Cursor_End, .Doc_Start, .Doc_End, .Word_Left, .Word_Right,
	     .Page_Up, .Page_Down:
		return .Each
	case .Backspace, .Delete_Fwd, .Delete_Word_Back, .Delete_Word_Fwd, .Insert_Newline, .Insert_Tab, .Insert_Time_Date:
		return .Each
	case .Clear_Selection:
		return .Each // which leaves one of them
	case .Copy, .Cut, .Paste, .Duplicate_Line, .Delete_Line, .Join_Lines, .Toggle_Line_Comment, .Upper_Case, .Lower_Case, .Title_Case, .Trim_Trailing_Whitespace:
		return .Each
	case .Move_Line_Up, .Move_Line_Down:
		return .End if shift else .Each // with Shift they are the column selection's
	// They take the lines that are selected, or all lines when nothing is: with several carets that
	// would be a part of what the person sees selected, or the whole file.
	case .Sort_Lines, .Sort_Lines_Desc, .Remove_Duplicate_Lines, .Unwrap_Lines, .Reflow_Paragraph:
		return .Refuse
	case .Select_All, .Block_Extend_Left, .Block_Extend_Right, .Block_Extend_Up, .Block_Extend_Down, .Block_Extend_Page_Up, .Block_Extend_Page_Down,
	     .Bookmark_Cycle, .Md_Toggle_Task, .Format_Document, .Open_Link:
		return .End
	case .Toggle_Field_Wrap, .Toggle_Table, .Toggle_Preview, .Md_View_Set, .Show_As_Text, .Filter_Open, .Find_Toggle_Filter, .Filter_Jump, .All_Tabs_List:
		return .End
	// Undo and redo bring back the carets of the state they go to. The others write the text, or
	// go to a match, and that ends the carets by itself.
	case .Undo, .Redo, .History_Jump, .Eol_LF, .Eol_CRLF, .Find_Confirm, .Find_Step_Next, .Find_Step_Prev, .Find_Replace_One, .Find_Replace_All, .Replace_Undo:
		return .Keep
	case .Select_Next_Occurrence, .Select_All_Occurrences, .Add_Caret_Above, .Add_Caret_Below, .Remove_Last_Caret:
		return .Keep
	// The caret's line, and the caret stays.
	case .Bookmark_Toggle, .Goto_Line, .Find_Open, .Replace_Open, .Palette_Confirm, .Context_Menu:
		return .Keep
	case .Save, .Save_As, .Reload, .Enc_UTF8, .Enc_UTF16LE, .Enc_CP1252, .Reopen_UTF8, .Reopen_UTF16LE, .Reopen_CP1252, .Wait_Save_Close:
		return .Keep
	case .Toggle_Wrap, .Set_File_Type, .File_Type_Set, .Theme_Set, .Tab_Width_Set, .Html_Show_Remote_Images, .Stop_Following, .Filter_Context_Toggle:
		return .Keep
	case .Find_Close, .Find_Backspace, .Find_Paste, .Find_Field_Toggle, .Find_Toggle_Regex, .Find_Toggle_Case, .Find_Toggle_Word, .Find_Toggle_Replace_Mode,
	     .Find_Filter_Page_Up, .Find_Filter_Page_Down, .Filter_Focus_List, .Filter_Focus_Field, .Find_Toggle_All_Tabs, .List_Leave_Out, .List_Prev_Tab, .List_Next_Tab,
	     .Hide_Lines, .Hide_Type, .Hide_Confirm, .Hide_Edit, .Hide_Remove, .Hide_Delete, .Hide_List, .Hide_Clear,
	     .Field_Left, .Field_Right, .Field_Home, .Field_End, .Field_Delete:
		return .Keep
	case .Table_Sort_Asc, .Table_Sort_Desc, .Table_Sort_Then_Asc, .Table_Sort_Then_Desc, .Table_Sort_Remove, .Table_Sort_Clear, .Table_First_Row_Is_Data,
	     .Table_Filter_Open, .Table_Filter_Toggle, .Table_Filter_All, .Table_Filter_Clear, .Table_Filter_To_Value, .Table_Copy_Lost,
	     .Copy_Cell, .Copy_Row, .Open_Link_At:
		return .Keep
	case .None, .Tab_Reveal, .Tab_Copy_Path, .Tab_Close_This, .Tab_Close_Others, .Tab_New, .Tab_Open, .Tab_Close, .Tab_Next, .Tab_Prev,
	     .Tab_1, .Tab_2, .Tab_3, .Tab_4, .Tab_5, .Tab_6, .Tab_7, .Tab_8, .Tab_Last, .Reopen_Closed_Tab, .Open_Recent, .New_Window, .Exit,
	     .Palette_Open, .Palette_Close, .Palette_Next, .Palette_Prev, .Palette_Backspace,
	     .Menu_Close, .Menu_Next, .Menu_Prev, .Menu_Item_Next, .Menu_Item_Prev, .Menu_Activate, .Menu_Search_Back, .Menu_Sub, .Menu_First, .Menu_Last, .Menu_Mode,
	     .Settings_Open, .Settings_File_Edit, .Settings_Pick, .Theme_Edit, .Keys_Edit, .Rules_Edit, .Open_Logs_Folder, .Open_Recovered_Folder,
	     .Open_Themes_Folder, .Open_Languages_Folder, .Check_For_Updates, .Update_Install, .Update_Restart, .Install_Newtpad, .Install_Decline,
	     .License_Enter, .License_Remove, .License_Buy, .Font_Open, .Zoom_In, .Zoom_Out, .Zoom_Reset,
	     .History_Open, .History_Close, .History_Next, .History_Prev,
	     .Footer_Focus, .Footer_Prev, .Footer_Next, .Footer_Activate, .Footer_Leave,
	     .Region_Next, .Region_Leave, .Region_Item_Prev, .Region_Item_Next, .Region_Activate, .Toggle_Full_Screen, .Keyboard_Shortcuts:
		return .Keep
	}
	return .End
}

// The first key that a column selection has no meaning of its own for turns it into carets: a
// move, Enter, a paste, a word key. Typing, Tab, Backspace, Delete, Copy and Cut stay the
// column's (block.odin), and the commands that take whole lines say that they do not go
// together with it. True: the command is done.
carets_from_block :: proc(app: ^App, doc: ^Document, w: ^plat.Window, t: ^plat.Text, cmd: Command_Id) -> bool {
	r: Block_Carets
	#partial switch cmd {
	case .Cursor_Left, .Cursor_Right, .Cursor_Up, .Cursor_Down, .Cursor_Home, .Cursor_End, .Doc_Start, .Doc_End, .Word_Left, .Word_Right,
	     .Page_Up, .Page_Down, .Delete_Word_Back, .Delete_Word_Fwd, .Insert_Newline, .Insert_Time_Date:
		r = block_to_carets(doc, t)
	case .Paste:
		pads := make([dynamic]int, context.temp_allocator)
		top, at := doc.top, doc.cursor
		a_line, a_cell, c_line, c_cell := doc.block_anchor_line_start, doc.block_anchor_cell, doc.block_cursor_line_start, doc.block_cursor_cell
		if r = block_to_carets(doc, t, &pads); r == .Made && (len(pads) > 1 || doc.no_memory) {
			if !doc.no_memory && carets_paste(app, doc, w, pads[:]) {
				carets_view_settle(doc, t, top)
			} else { // nothing was pasted, and the column selection stays
				doc.cursor = at
				block_set_from_points(doc, t, a_line, a_cell, c_line, c_cell)
			}
			return true
		}
	case:
		return false
	}
	if doc.no_memory {return true} // for the carets: the frame says so, and the text stays as it is
	// Where it cannot be done, the key acts at one caret, as it did before there were several.
	if r == .Too_Many {carets_added_note(app, .Too_Many)}
	return false
}

// Run a command with several carets. False: the usual code for one caret goes on with it.
// command_dispatch asks this once, after everything that can refuse a command.
@(optimization_mode = "favor_size")
carets_command :: proc(app: ^App, doc: ^Document, cmd: Command_Id, ev: plat.Key_Event, w: ^plat.Window, t: ^plat.Text, rows: int) -> bool {
	switch carets_class(cmd, ev.shift) {
	case .Keep:
		return false
	case .End:
		carets_end(doc)
		return false
	case .Refuse:
		app_note(app, fmt.tprintf("%s works with one caret only. Press Escape first.", command_table[cmd].title))
		return true
	case .Each:
	}
	top := doc.top
	#partial switch cmd {
	case .Clear_Selection:
		carets_end(doc) // the main one keeps its selection; the next Esc ends that
	case .Backspace:
		carets_delete(doc, .Back)
	case .Delete_Fwd:
		carets_delete(doc, .Forward)
	case .Delete_Word_Back:
		carets_delete(doc, .Word_Back)
	case .Delete_Word_Fwd:
		carets_delete(doc, .Word_Forward)
	case .Insert_Newline:
		// As doc_insert_newline.
		carets_insert(doc, {transmute([]u8)string("\r\n" if doc.eol == .CRLF else "\n")}, .Newline)
	case .Insert_Tab:
		carets_insert(doc, {{'\t'}}, .Type)
	case .Insert_Time_Date:
		carets_insert(doc, {transmute([]u8)plat.clock_text(context.temp_allocator)}, .Paste)
	case .Copy, .Cut:
		if md_pdoc(doc).md_sel_on {return false} // the selection of the preview beside the text
		if !carets_copy(app, doc, w, cmd == .Cut) {return true}
		if cmd == .Cut {carets_delete(doc, .Selected)}
	case .Paste:
		carets_paste(app, doc, w, nil)
	case .Duplicate_Line, .Delete_Line, .Join_Lines, .Toggle_Line_Comment, .Upper_Case, .Lower_Case, .Title_Case, .Trim_Trailing_Whitespace, .Move_Line_Up, .Move_Line_Down:
		r := carets_line_command(doc, cmd)
		if r == .Unchanged && (cmd == .Move_Line_Up || cmd == .Move_Line_Down) {return true} // as with one: no line there
		if note := line_result_note(doc, r, command_table[cmd].title); note != "" {app_note(app, note)}
	case:
		carets_move(doc, t, caret_move_run, {cmd, ev.shift, rows})
		return true
	}
	carets_view_settle(doc, t, top)
	return true
}

// Up and Down at thousands of carets can take longer than the time to the next repeat of a held key.
// The repeats that have waited are dropped, so the carets stop when the person lets go and Esc comes
// through. Only for moves: what types or deletes is done as often as it was sent.
CARETS_LATE :: 250 * time.Millisecond

carets_late_repeat :: proc(doc: ^Document, ev: plat.Input_Event, cmd: Command_Id) -> bool {
	#partial switch cmd {
	case .Cursor_Left, .Cursor_Right, .Cursor_Up, .Cursor_Down, .Cursor_Home, .Cursor_End, .Doc_Start, .Doc_End, .Word_Left, .Word_Right, .Page_Up, .Page_Down:
		return ev.repeat && ev.at != {} && time.tick_since(ev.at) > CARETS_LATE && carets_on(doc)
	}
	return false
}

@(private = "file")
caret_move_run :: proc(doc: ^Document, t: ^plat.Text, m: Caret_Move) {
	#partial switch m.cmd {
	case .Cursor_Left:
		doc_cursor_left(doc, m.select)
	case .Cursor_Right:
		doc_cursor_right(doc, m.select)
	case .Cursor_Up:
		doc_cursor_up(doc, t, m.select)
	case .Cursor_Down:
		doc_cursor_down(doc, t, m.select)
	case .Cursor_Home:
		doc_cursor_home(doc, m.select)
	case .Cursor_End:
		doc_cursor_end(doc, m.select)
	case .Doc_Start:
		doc_start(doc, m.select)
	case .Doc_End:
		doc_end(doc, m.select)
	case .Word_Left:
		doc_word_left(doc, m.select)
	case .Word_Right:
		doc_word_right(doc, m.select)
	case .Page_Up:
		doc_cursor_page(doc, t, -1, m.rows, m.select)
	case .Page_Down:
		doc_cursor_page(doc, t, 1, m.rows, m.select)
	}
}

// After an edit above the first row of the view that row can begin somewhere else.
@(private = "file")
carets_view_settle :: proc(doc: ^Document, t: ^plat.Text, was: int) {
	if doc.top != was {doc.top = eff_row_start(doc, t, min(doc.top, doc.pt.length), doc.view_cols)}
}

// A typed character (editor_input_rune).
carets_type :: proc(doc: ^Document, t: ^plat.Text, r: rune) {
	buf, n := utf8.encode_rune(r)
	top := doc.top
	carets_insert(doc, {buf[:n]}, .Type)
	carets_view_settle(doc, t, top)
}

// --- the clipboard ----------------------------------------------------------------------------

// What is selected at each caret, one below the other. A caret with nothing selected gives an
// empty line, so that as many lines come back in a paste as there are carets. False: nothing is
// on the clipboard that was not there before.
@(private = "file")
carets_copy :: proc(app: ^App, doc: ^Document, w: ^plat.Window, cut: bool) -> bool {
	all := carets_all(doc)
	brk := doc_eol_bytes(doc)
	total, some := 0, false
	for c, i in all {
		lo, hi := caret_span(c)
		total += hi - lo + (len(brk) if i > 0 else 0)
		if lo < hi {some = true}
	}
	if !some {return false}
	buf := make([]u8, total, context.temp_allocator)
	sizes := make([]int, len(all), context.temp_allocator)
	if len(buf) != total || len(sizes) != len(all) {
		doc.no_memory = true
		return false
	}
	n := 0
	for c, i in all {
		lo, hi := caret_span(c)
		if i > 0 {n += copy(buf[n:], brk)}
		n += base.pt_read(&doc.pt, lo, buf[n:n + hi - lo])
		sizes[i] = hi - lo
	}
	if base.pt_faulted(&doc.pt) {
		app_note(app, line_result_note(doc, .Faulted, command_table[Command_Id.Cut if cut else .Copy].title))
		return false
	}
	ok, nuls, why, stray := plat.clipboard_set_text_nuls(w.hwnd, string(buf))
	if !ok {
		app_error(app, clip_fail_text(why, cut))
		return false
	}
	clip_parts_keep(doc, string(buf), sizes)
	clip_inexact_note(app, nuls, stray, cut)
	return true
}

// What Copy and Cut took from several places, one part for each: a paste at as many places gives
// each one its own again, also a part of two lines or an empty one. It counts while the clipboard
// has that very text, and nothing that Newtpad has put there since.
@(private = "file")
g_clip_parts: struct {
	sizes: [dynamic]int,
	size:  int, // of all of it, with the line breaks between the parts
	brk:   int, // of one of these
	hash:  u64,
	set:   u64, // plat.clipboard_sets
}

// `text` is on the clipboard now, and these are its parts. No `sizes`: they are the lines, which is
// what the rows of a column selection are.
clip_parts_keep :: proc(doc: ^Document, text: string, sizes: []int = nil) {
	p := &g_clip_parts
	p.brk, p.size, p.hash, p.set = len(doc_eol_bytes(doc)), len(text), hash.fnv64a(transmute([]u8)text), plat.clipboard_sets
	clear(&p.sizes)
	if sizes != nil {
		append(&p.sizes, ..sizes)
		return
	}
	from := 0
	for i in 0 ..= len(text) {
		if i < len(text) && text[i] != '\n' {continue}
		append(&p.sizes, i - from - (p.brk - 1 if i < len(text) else 0))
		from = i + 1
	}
}

// The `n` parts of `text`. Not `own`: it was not copied in as many. nil without memory.
@(private = "file")
clip_parts :: proc(doc: ^Document, text: string, n: int) -> (parts: [][]u8, own: bool) {
	p := &g_clip_parts
	if n < 2 || n != len(p.sizes) || p.set != plat.clipboard_sets || p.size != len(text) || p.hash != hash.fnv64a(transmute([]u8)text) {return}
	size := p.brk * (n - 1)
	for s in p.sizes {size += s}
	if size != len(text) {return} // there was no memory for all of the list
	parts = make([][]u8, n, context.temp_allocator)
	at := 0
	for &part, i in parts {
		part = base.convert_line_endings(transmute([]u8)text[at:][:p.sizes[i]], doc.eol, context.temp_allocator)
		if part == nil && p.sizes[i] > 0 {return nil, true}
		at += p.sizes[i] + p.brk
	}
	return parts, true
}

// The most that one paste at several carets makes the text longer.
CARETS_PASTE_MAX :: 256 << 20

// As many lines as carets: one for each. Else all of the text at each.
//
// `pads` is for the rows of a column selection (block_to_carets). A line for each row: one that is
// too short for the column gets spaces up to it, as when something is typed there. Else the short
// rows get nothing, as they show nothing of the selection. False: the text is as it was.
@(private = "file")
carets_paste :: proc(app: ^App, doc: ^Document, w: ^plat.Window, pads: []int) -> bool {
	clip := plat.clipboard_read(w.hwnd, context.temp_allocator)
	if clip.why == .No_Memory {doc.no_memory = true}
	n := carets_count(doc)
	texts := carets_paste_texts(doc, clip.text, n)
	if texts == nil && clip.text != "" {
		doc.no_memory = true
		return false
	}
	total := len(clip.text)
	if len(texts) > 1 && len(texts) == len(pads) {
		for pad, i in pads {
			if pad == 0 || len(texts[i]) == 0 {continue}
			total += pad
			if total > CARETS_PASTE_MAX {break}
			b := make([]u8, pad + len(texts[i]), context.temp_allocator)
			if len(b) == 0 {
				doc.no_memory = true
				return false
			}
			for &c in b[:pad] {c = ' '}
			copy(b[pad:], texts[i])
			texts[i] = b
		}
	} else {
		if carets_drop_short(doc, pads) {
			n = carets_count(doc)
			texts = carets_paste_texts(doc, clip.text, n)
		}
		if len(texts) == 1 && n > 1 {total = len(texts[0]) * n}
	}
	if clip.text == "" {return false}
	if texts == nil {
		doc.no_memory = true
		return false
	}
	if n > 1 && total > CARETS_PASTE_MAX {
		app_note(app, fmt.tprintf("The text was not pasted. At %s it is longer than %d MB.", count_noun(n, "caret", "carets"), CARETS_PASTE_MAX >> 20))
		return false
	}
	if !carets_insert(doc, texts, .Paste) {return false}
	if clip.replaced > 0 {app_note(app, paste_replaced_text(clip.replaced))}
	return true
}

// The carets of the rows that are too short go. When no row reaches the column, the one of the
// moving corner stays. True when some went.
@(private = "file")
carets_drop_short :: proc(doc: ^Document, pads: []int) -> bool {
	all := carets_all(doc)
	if len(all) != len(pads) {return false}
	n := 0
	for c, i in all {
		if pads[i] > 0 {continue}
		all[n] = c
		n += 1
	}
	if n == len(pads) {return false}
	if n > 0 {carets_put(doc, all[:n])} else {carets_end(doc)}
	return true
}

// One text for each of `n` places, or all of it as one. nil without memory.
@(private = "file")
carets_paste_texts :: proc(doc: ^Document, clip: string, n: int) -> [][]u8 {
	if parts, own := clip_parts(doc, clip, n); own {return parts}
	text := base.convert_line_endings(transmute([]u8)clip, doc.eol, context.temp_allocator) // as with one caret
	return carets_paste_lines(text, n) if text != nil else nil
}

// `text` cut into `n` lines when it has that many, else all of it as one. A line break at its
// end begins no line: a cell that is copied in Excel has one there, and the last caret would lose
// what is selected and get nothing for it. nil without memory for the list.
carets_paste_lines :: proc(text: []u8, n: int) -> [][]u8 {
	lines := 0
	for b in text {if b == '\n' {lines += 1}}
	if len(text) > 0 && text[len(text) - 1] != '\n' {lines += 1}
	out := make([][]u8, n if lines == n else 1, context.temp_allocator)
	if len(out) == 1 {
		out[0] = text
		return out
	}
	at := 0
	for &line in out {
		end := at
		for end < len(text) && text[end] != '\n' {end += 1}
		line = text[at:end]
		if end < len(text) && end > at && text[end - 1] == '\r' {line = text[at:end - 1]}
		at = min(end + 1, len(text))
	}
	return out
}

// --- the commands that make carets ----------------------------------------------------------

// Why there cannot be several carets here, or "".
carets_view_note :: proc(doc: ^Document) -> string {
	switch carets_view(doc) {
	case .Ok:
	case .Read_Only:
		return "Several carets do not work in this view."
	case .Filter:
		return "Several carets do not work in the filter view. Press Enter first."
	case .Field_Wrap:
		return "Several carets need field wrap off. Press Alt+Shift+Z."
	}
	return ""
}

// Each frame, after the view has followed the caret. Alt+click leaves the old caret where it is,
// and Ctrl+D may go far: a person who sees only one of the two types at both. Said once, and not
// while the button is down: the press can become a column selection.
carets_second_frame :: proc(app: ^App, doc: ^Document, t: ^plat.Text, drawn: int, held: bool) {
	if !doc.more.second || held {return}
	doc.more.second = false
	if carets_count(doc) != 2 {return}
	if !caret_on_screen(doc, t, doc.more.list[0].cursor, drawn) {app_note(app, "2 carets. Esc goes back to one.")}
}

// Is the place `off` in the part of the text that is drawn? The caret at the end of a row is.
caret_on_screen :: proc(doc: ^Document, t: ^plat.Text, off, drawn: int) -> bool {
	row, p := eff_row_start(doc, t, off, doc.view_cols), doc.top
	for _ in 1 ..< drawn {
		if p >= row {break}
		next, more := eff_next_row(doc, t, p, doc.view_cols)
		if !more {break}
		p = next
	}
	if p != row {return false}
	if wrap, _ := eff_wrap_at(doc, t, off); wrap {return true}
	col := line_cell_col(doc, t, row, off) - doc.h_scroll
	return col >= 0 && col <= doc.view_cols
}

carets_added_note :: proc(app: ^App, r: Carets_Added) {
	if r == .Too_Many {app_note(app, fmt.tprintf("There can be no more than %s carets.", count_text(carets_max)))}
}

@(optimization_mode = "favor_size")
carets_make_command :: proc(app: ^App, doc: ^Document, t: ^plat.Text, cmd: Command_Id) {
	if doc == nil || doc.kind != .Text {return}
	// In a log with field wrap Ctrl+D goes on moving its one selection to the next use of the word.
	one := cmd == .Select_Next_Occurrence && carets_view(doc) == .Field_Wrap
	if note := carets_view_note(doc); note != "" && !one {
		app_note(app, note)
		return
	}
	doc.last_edit = .None // the next letter is an undo step of its own
	if cmd == .Remove_Last_Caret {
		carets_remove_last(doc)
		return
	}
	if block_active(doc) {block_clear(doc)}
	#partial switch cmd {
	case .Select_Next_Occurrence:
		if note := select_next_note(doc_select_next(doc)); note != "" {app_note(app, note)}
	case .Select_All_Occurrences:
		if find_field_has_keys(doc) {
			carets_at_matches(app, doc)
			return
		}
		r := doc_select_all_same(doc)
		note := select_next_note(r)
		if r == .Gave_Up {note = "The text is too long for this. Use Find (Ctrl+F), and press Alt+Enter there."}
		if note != "" {app_note(app, note)}
	case .Add_Caret_Above:
		carets_added_note(app, carets_add_row(doc, t, -1))
	case .Add_Caret_Below:
		carets_added_note(app, carets_add_row(doc, t, 1))
	}
}

// Alt+Enter in a field of Find: a caret with each match, and the keyboard goes to the text. The
// current match stays the main one.
@(private = "file")
carets_at_matches :: proc(app: ^App, doc: ^Document) {
	n := find_total(doc)
	switch {
	case !find_settled(doc):
		app_note(app, "The search still runs. Try again when it is done.")
		return
	case n == 0:
		app_note(app, "There is nothing to select.")
		return
	case n > carets_max:
		app_note(app, fmt.tprintf("There are %s, and there can be no more than %s carets. Replace All can change all of them.", count_noun(n, "match", "matches"), count_text(carets_max)))
		return
	}
	all := make([]Caret, n, context.temp_allocator)
	if len(all) != n {
		doc.no_memory = true
		return
	}
	main := doc.find.current
	if main < 0 || main >= n {main = find_first_from(doc, min(doc.cursor, doc.anchor)) % n}
	for &c, i in all {
		at, k, ok := find_match(doc, i)
		if !ok || base.pt_faulted(&doc.pt) {return}
		c = {cursor = base.whole_land(&doc.pt, at + k), anchor = base.whole_floor(&doc.pt, at), nr = i32(i)}
	}
	all[main].nr = i32(n)
	carets_put(doc, all)
	focus_region_set(app, doc, .Editor)
}

// --- the mouse ------------------------------------------------------------------------------

// A press of the left button in the text at `pos`. With Alt it adds a caret, or takes away the
// one that is there; when the pointer moves on with the button down, the press becomes a column
// selection (block_drag_update), and that ends the carets. Any other press leaves one caret.
carets_press :: proc(app: ^App, doc: ^Document, pos: int, clicks: int, shift, alt: bool) {
	several := alt && !shift && carets_view(doc) == .Ok
	if !several {carets_end(doc)}
	switch {
	case clicks == 2 && several:
		// The first click of the two has put a caret there, or taken it away.
		if lo, hi, ok := word_range_at(doc, pos); ok {carets_added_note(app, carets_add(doc, hi, lo))}
	case clicks == 2:
		doc_select_word_at(doc, pos)
	case clicks == 3:
		carets_end(doc)
		doc_select_line_at(doc, pos)
	case several:
		if block_active(doc) {block_clear(doc)}
		if !carets_remove_at(doc, pos) {carets_added_note(app, carets_add(doc, pos, pos))}
	case:
		doc.cursor = pos
		doc.goal = {} // a click ends the column that Up and Down keep
		if !shift {doc.anchor = pos}
	}
}

// --- drawing ----------------------------------------------------------------------------------

// The carets and the selections of all but the main caret, which has its own code. One walk over
// the rows on the screen, whose places in the text only go up, as the carets do. The numbers are
// those of row_caret_point and doc_range_rects; caretstest holds them against each other.
carets_quads :: proc(doc: ^Document, t: ^plat.Text, px, char_w: f32, rows: int, selections: bool) -> []plat.Quad {
	if !carets_on(doc) {return nil}
	list := doc.more.list[:]
	out := make([dynamic]plat.Quad, 0, 64, context.temp_allocator)
	lh := line_height(px)
	i := -1
	it := visible_begin(doc, t, rows)
	for {
		row, start, end, vis_end, line_end, wrapped, ok := visible_next(&it)
		if !ok {break}
		if i < 0 {i = carets_from(list, start)}
		rhs := 0 if wrapped else H_SCROLL
		y := row_rect_y(px, row)
		cells: Row_Cells
		ind := f32(0)
		x_of :: proc(doc: ^Document, t: ^plat.Text, cells: ^Row_Cells, ind: ^f32, char_w: f32, rhs, start, vis_end, off: int) -> f32 {
			if !cells.on {
				cells^ = row_cells_begin(doc, start, vis_end)
				ind^ = f32(row_indent_cells(doc, t, start, doc.view_cols)) * char_w
			}
			return col_x(char_w, min(row_cells_at(cells, t, off), VISIBLE_COLS), rhs) + ind^
		}
		for ; i < len(list); i += 1 {
			lo, hi := caret_span(list[i])
			if selections {
				if !row_has_start(doc, lo, end, vis_end) {break}
				if lo < hi && hi > start {
					x0 := x_of(doc, t, &cells, &ind, char_w, rhs, start, vis_end, max(start, lo))
					x1 := x_of(doc, t, &cells, &ind, char_w, rhs, start, vis_end, min(vis_end, hi))
					if hi > vis_end && doc_row_ends_at_break(doc, vis_end) {x1 += char_w * SEL_BREAK_HINT}
					append(&out, plat.Quad{pos = {x0, y}, size = {max(x1 - x0, 2), lh}, color = g_theme[.Selection_Doc]})
				}
				if hi > end {break} // it goes on in the next row
			} else {
				at := list[i].cursor
				if at > vis_end || !line_end && at >= vis_end {break}
				if at < start {continue}
				append(&out, plat.Quad{pos = {x_of(doc, t, &cells, &ind, char_w, rhs, start, vis_end, at), y}, size = {sx(2), lh}, color = g_theme[.Caret]})
			}
		}
	}
	return out[:]
}

// The first caret whose span ends at or after `off`.
carets_from :: proc(list: []Caret, off: int) -> int {
	lo, hi := 0, len(list)
	for lo < hi {
		mid := (lo + hi) / 2
		if max(list[mid].cursor, list[mid].anchor) < off {lo = mid + 1} else {hi = mid}
	}
	return lo
}

carets_draw :: proc(rc: ^Render_Ctx, doc: ^Document, rows: int, selections: bool, left := f32(0), right := max(f32)) {
	quads := carets_quads(doc, rc.text, rc.px, rc.char_w, rows, selections)
	n := 0
	for q in quads {
		if q.pos.x < left || q.pos.x >= right {continue} // the text is moved sideways past it
		quads[n] = q
		n += 1
	}
	quads_draw_all(rc.gfx, rc.quads, quads[:n])
}

// The row's text on the selections of the other carets, as doc_draw has it on the main one.
carets_row_text :: proc(doc: ^Document, spans: []plat.Text_Span, start, end: int, fg: [4]f32) -> []plat.Text_Span {
	if !carets_on(doc) {return spans}
	list := doc.more.list[:]
	out := spans
	for c in list[carets_from(list, start):] {
		lo, hi := caret_span(c)
		if lo >= end {break}
		if a, b := max(lo, start) - start, min(hi, end) - start; b > a {out = highlight_selected(out, a, b, fg)}
	}
	return out
}
