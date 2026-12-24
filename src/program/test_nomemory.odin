#+build-project-name !product
// Layer: program -- `nomemorytest`: an edit happens completely, or not at all, when
// Windows gives no memory.
//
// Every operation runs again and again with one of its requests for memory refused: the
// first, then the second, up to as many as it makes; once with only that request refused,
// and once with that one and every later one. After each:
//
//   - the text is the old text or the new text, byte for byte, never something else;
//   - with the old text, the caret, the history, the marks and the saved state are as
//     before, and the tab says that there was no memory;
//   - the program goes on: undo to the oldest state, redo to the newest, type, save, and
//     the file holds the text.
//
// MEMORY IS REFUSED ONLY INSIDE THE PROCEDURE UNDER TEST. Never around a start, a save of
// the session or a look-up in the environment: those decide which folder is used, and a
// look-up that fails must not be tried where a real folder could be the answer.
// storeguardtest and windowclosetest have those cases, against folders of their own.
package main

import "base:intrinsics"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	nm_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	Nm_Refuse :: struct {
		backing: mem.Allocator,
		counter: ^Nm_Counter,
	}
	// Whose requests count.
	@(private = "file")
	Nm_From :: enum {
		All,
		Above_Platform, // the platform layer reads and writes files, and has its own answer
		// The document and the text only. An open also looks for the store of file types;
		// Replace also runs the search, which is not covered here.
		Text,
	}
	@(private = "file")
	Nm_Counter :: struct {
		at, n: int, // the request to refuse (0: none), and how many there were
		on:    bool, // ...and every later one
		from: Nm_From,
		text: bool, // a refused request was for the bytes of a save: it has fixed buffers instead
	}
	// Static: an array made while they are in use keeps them.
	@(private = "file")
	nm_heap, nm_temp: Nm_Refuse
	@(private = "file")
	nm_c: Nm_Counter
	@(private = "file")
	nm_trace: bool // NEWTPAD_NM_TRACE: say where each refused request came from

	@(private = "file")
	nm_refuse_proc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
		r := (^Nm_Refuse)(data)
		#partial switch mode {
		case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
			skip := false
			f := loc.file_path
			switch r.counter.from {
			case .All:
			case .Above_Platform:
				skip = strings.contains(f, "/platform/")
			case .Text:
				skip = !strings.contains(f, "/src/base/") && !strings.has_suffix(f, "/doc.odin") && !strings.has_suffix(f, "/save.odin") && loc.procedure != "find_replace_all_ex" && loc.procedure != "find_subst_one"
			}
			if size > 0 && !skip {
				r.counter.n += 1
				if r.counter.at > 0 && (r.counter.n == r.counter.at || (r.counter.on && r.counter.n > r.counter.at)) {
					if loc.procedure == "save_bufs_make" {r.counter.text = true}
					if nm_trace {fmt.eprintfln("    request %d refused: %d bytes at %v", r.counter.n, size, loc)}
					return nil, .Out_Of_Memory
				}
			}
		}
		return r.backing.procedure(r.backing.data, mode, size, alignment, old, old_size, loc)
	}

	@(private = "file")
	nm_text :: proc(d: ^Document) -> string {return string(base.pt_collect(&d.pt))}

	@(private = "file")
	Nm_World :: struct {
		a: ^App,
		d: ^Document,
		p: string,
		r: bool, // what the operation returned, where that says something
		text: bool, // Nm_Counter.text
		m: int, // a replace of one match: where the match is
	}

	// What must not move when an edit is refused.
	@(private = "file")
	Nm_Marks :: struct {
		cursor, anchor, undo, redo, hist, lines: int,
		state, saved:                            u64,
		modified, block:                         bool,
		eol:                                     base.Line_Ending,
		kind:                                    Edit_Kind,
		count, carets:                           int,
		marks:                                   [4]int,
		fold, top, list:                         int,
		place:                                   Filter_Return,
	}
	@(private = "file")
	nm_marks :: proc(d: ^Document) -> (m: Nm_Marks) {
		m = {d.cursor, d.anchor, len(d.undo), len(d.redo), d.hist_bytes, doc_line_count(d), d.state_id, d.saved_id, d.modified, block_active(d), d.eol, d.state_kind, d.state_count, carets_count(d), {}, d.md_fold_flips[0] if d.md_fold_epoch == d.offset_epoch else -1, d.top, d.filter_top, d.filter_return}
		copy(m.marks[:], d.bookmarks[:])
		return
	}

	@(private = "file")
	nm_t: plat.Text
	@(private = "file")
	nm_dir: string

	@(private = "file")
	Nm_Op :: struct {
		name:  string,
		text:  string, // the file; "" for NM_TEXT
		ext:   string,
		setup: proc(w: ^Nm_World),
		run:   proc(w: ^Nm_World),
		// The text after a success; when nil, whatever the operation makes with nothing
		// refused. `same`: it does not change the text at all.
		same:  bool,
	}

	@(private = "file")
	NM_TEXT :: "the first line\n\tsecond, longer line  \nthird\nthird\n\nfifth line of the text\nlast"

	@(private = "file")
	nm_at :: proc(d: ^Document, cursor: int, anchor := -1) {d.cursor, d.anchor = cursor, cursor if anchor < 0 else anchor}

	@(private = "file")
	nm_world :: proc(op: ^Nm_Op) -> (w: Nm_World) {
		w.p = fmt.aprintf("%s\\f.%s", nm_dir, op.ext if op.ext != "" else "txt")
		_ = os.write_entire_file(w.p, transmute([]u8)(op.text if op.text != "" else string(NM_TEXT)))
		w.a = new(App)
		w.a.settings.restore_session = true
		app_new_scratch(w.a)
		app_open_path(w.a, w.p)
		w.d = app_active(w.a)
		for !doc_index_done(w.d) {time.sleep(50 * time.Microsecond)}
		// A history on both sides, a mark, and the caret in the middle.
		doc_bookmark_toggle_at(w.d, 0)
		nm_at(w.d, 5)
		if op.setup != nil {op.setup(&w)}
		return
	}

	@(private = "file")
	nm_free :: proc(w: ^Nm_World) {
		app_destroy(w.a)
		free(w.a)
		os.remove(w.p)
		delete(w.p)
		free_all(context.temp_allocator)
	}

	// Run it with request `at` refused. Returns how many there were.
	@(private = "file")
	nm_run :: proc(w: ^Nm_World, op: ^Nm_Op, at: int, on: bool) -> (asked: int) {
		nm_heap = {context.allocator, &nm_c}
		nm_temp = {context.temp_allocator, &nm_c}
		{
			context.allocator = {nm_refuse_proc, &nm_heap}
			context.temp_allocator = {nm_refuse_proc, &nm_temp}
			nm_c = {at = at, on = on, from = .Text if strings.has_prefix(op.name, "Replace") else .All}
			op.run(w)
			asked, w.text = nm_c.n, nm_c.text
			nm_c = {}
		}
		return
	}

	@(private = "file")
	nm_history_setup :: proc(w: ^Nm_World) {
		// Three states behind, two ahead, and lines of another program between them.
		doc_insert_text(w.d, transmute([]u8)string("AAA"))
		doc_save(w.d, w.p)
		f, _ := os.open(w.p, os.O_WRONLY | os.O_APPEND)
		os.write(f, transmute([]u8)string("\nSERVICE\n"))
		os.close(f)
		doc_take_disk_report(w.d, plat.file_stamp(w.p), &nm_t)
		nm_at(w.d, 0)
		doc_insert_text(w.d, transmute([]u8)string("BBB\n"))
		doc_insert_text(w.d, transmute([]u8)string("CCC\n"))
		doc_undo(w.d)
	}

	@(private = "file")
	nm_find_setup :: proc(w: ^Nm_World, query, replace: string, regex: bool) {
		d := w.d
		append(&d.find.query, query)
		append(&d.find.replace, replace)
		d.find.regex = regex
		nm_at(d, 0)
		find_open(d, true, true)
		find_wait(d)
	}

	@(private = "file")
	nm_ops :: proc() -> []Nm_Op {
		ops := make([dynamic]Nm_Op)
		add :: proc(ops: ^[dynamic]Nm_Op, name: string, setup, run: proc(w: ^Nm_World), text := "", ext := "", same := false) {
			append(ops, Nm_Op{name, text, ext, setup, run, same})
		}
		add(&ops, "a typed character", nil, proc(w: ^Nm_World) {doc_insert_rune(w.d, 'x')})
		add(&ops, "a character that goes on with a run", proc(w: ^Nm_World) {doc_insert_rune(w.d, 'x')}, proc(w: ^Nm_World) {doc_insert_rune(w.d, 'y')})
		add(&ops, "a character over a selection", proc(w: ^Nm_World) {nm_at(w.d, 5, 40)}, proc(w: ^Nm_World) {doc_insert_rune(w.d, 'x')})
		add(&ops, "a character after an undo, over a redo list", nm_history_setup, proc(w: ^Nm_World) {doc_insert_rune(w.d, 'x')})
		add(&ops, "Enter", nil, proc(w: ^Nm_World) {doc_insert_newline(w.d)})
		add(&ops, "Backspace", nil, proc(w: ^Nm_World) {doc_backspace(w.d)})
		add(&ops, "Backspace in a run", proc(w: ^Nm_World) {doc_backspace(w.d)}, proc(w: ^Nm_World) {doc_backspace(w.d)})
		add(&ops, "Backspace on a selection", proc(w: ^Nm_World) {nm_at(w.d, 5, 40)}, proc(w: ^Nm_World) {doc_backspace(w.d)})
		add(&ops, "Delete", nil, proc(w: ^Nm_World) {doc_delete_fwd(w.d)})
		add(&ops, "Ctrl+Backspace", nil, proc(w: ^Nm_World) {doc_delete_word_back(w.d)})
		add(&ops, "Ctrl+Delete", nil, proc(w: ^Nm_World) {doc_delete_word_fwd(w.d)})
		add(&ops, "a paste", proc(w: ^Nm_World) {
			nm_at(w.d, 5, 40)
			plat.clipboard_set_text(nil, "pasted\r\ntext\r\n")
		}, proc(w: ^Nm_World) {nm_command(w, .Paste)})
		add(&ops, "a paste of 90 KB", proc(w: ^Nm_World) {
			plat.clipboard_set_text(nil, strings.repeat("pasted text\r\n", 7000, context.temp_allocator))
		}, proc(w: ^Nm_World) {nm_command(w, .Paste)})
		add(&ops, "Cut", proc(w: ^Nm_World) {nm_at(w.d, 5, 40)}, proc(w: ^Nm_World) {nm_command(w, .Cut)})
		add(&ops, "Duplicate Line", nil, proc(w: ^Nm_World) {doc_duplicate_lines(w.d)})
		add(&ops, "Duplicate Line over a redo list", nm_history_setup, proc(w: ^Nm_World) {doc_duplicate_lines(w.d)})
		add(&ops, "typing down a column over a redo list", proc(w: ^Nm_World) {
			nm_history_setup(w)
			block_set_from_points(w.d, &nm_t, 0, 1, 51, 3)
		}, proc(w: ^Nm_World) {w.r = block_replace(w.d, &nm_t, transmute([]u8)string("x"))})
		add(&ops, "Line endings over a redo list", nm_history_setup, proc(w: ^Nm_World) {doc_set_line_ending(w.d, .CRLF)})
		add(&ops, "Delete Line", nil, proc(w: ^Nm_World) {doc_delete_lines(w.d)})
		add(&ops, "Join Lines", proc(w: ^Nm_World) {nm_at(w.d, 45, 5)}, proc(w: ^Nm_World) {doc_join_lines(w.d)})
		add(&ops, "Toggle Line Comment", proc(w: ^Nm_World) {nm_at(w.d, 45, 5)}, proc(w: ^Nm_World) {doc_toggle_line_comment(w.d)}, ext = "py")
		add(&ops, "Upper Case", proc(w: ^Nm_World) {nm_at(w.d, 45, 5)}, proc(w: ^Nm_World) {doc_change_case(w.d, .Upper)})
		add(&ops, "Trim Trailing Whitespace", nil, proc(w: ^Nm_World) {doc_trim_trailing(w.d)})
		add(&ops, "Sort Lines", nil, proc(w: ^Nm_World) {doc_sort_lines(w.d, .Ascending)})
		add(&ops, "Remove Duplicate Lines", nil, proc(w: ^Nm_World) {doc_sort_lines(w.d, .Dedupe)})
		add(&ops, "Move Line Down", nil, proc(w: ^Nm_World) {doc_move_lines(w.d, 1)})
		add(&ops, "Move Line Up", proc(w: ^Nm_World) {nm_at(w.d, 60)}, proc(w: ^Nm_World) {doc_move_lines(w.d, -1)})
		add(&ops, "Reflow", nil, proc(w: ^Nm_World) {doc_reflow(w.d, &nm_t, 12)})
		add(&ops, "Unwrap", proc(w: ^Nm_World) {nm_at(w.d, 55)}, proc(w: ^Nm_World) {doc_reflow(w.d, &nm_t, 0)})
		add(&ops, "typing down a column", proc(w: ^Nm_World) {block_set_from_points(w.d, &nm_t, 0, 1, 51, 3)}, proc(w: ^Nm_World) {w.r = block_replace(w.d, &nm_t, transmute([]u8)string("x"))})
		add(&ops, "a second key down a column", proc(w: ^Nm_World) {
			block_set_from_points(w.d, &nm_t, 0, 1, 51, 3)
			block_replace(w.d, &nm_t, transmute([]u8)string("x"))
		}, proc(w: ^Nm_World) {w.r = block_replace(w.d, &nm_t, transmute([]u8)string("y"))})
		add(&ops, "typing past the end of short lines", proc(w: ^Nm_World) {block_set_from_points(w.d, &nm_t, 0, 11, 51, 11)}, proc(w: ^Nm_World) {w.r = block_replace(w.d, &nm_t, transmute([]u8)string("x"))})
		add(&ops, "Cut of a column", proc(w: ^Nm_World) {block_set_from_points(w.d, &nm_t, 0, 1, 51, 3)}, proc(w: ^Nm_World) {w.r = block_cut_delete(w.d, &nm_t)})
		three :: proc(d: ^Document) {
			doc_select_range(d, 5, 5)
			carets_add(d, 20, 16)
			carets_add(d, 41, 41)
		}
		add(&ops, "a letter at three carets", proc(w: ^Nm_World) {three(w.d)}, proc(w: ^Nm_World) {carets_type(w.d, &nm_t, 'x')})
		add(&ops, "a letter at three carets that goes on with a run", proc(w: ^Nm_World) {
			three(w.d)
			carets_type(w.d, &nm_t, 'x')
		}, proc(w: ^Nm_World) {carets_type(w.d, &nm_t, 'y')})
		add(&ops, "a letter at three carets over a redo list", proc(w: ^Nm_World) {
			nm_history_setup(w)
			three(w.d)
		}, proc(w: ^Nm_World) {carets_type(w.d, &nm_t, 'x')})
		add(&ops, "Backspace at three carets", proc(w: ^Nm_World) {three(w.d)}, proc(w: ^Nm_World) {nm_command(w, .Backspace)})
		add(&ops, "Cut at three carets", proc(w: ^Nm_World) {three(w.d)}, proc(w: ^Nm_World) {nm_command(w, .Cut)})
		add(&ops, "a paste of three lines at three carets", proc(w: ^Nm_World) {
			three(w.d)
			plat.clipboard_set_text(nil, "one\r\ntwo\r\nthree")
		}, proc(w: ^Nm_World) {nm_command(w, .Paste)})
		add(&ops, "a paste of what three carets gave", proc(w: ^Nm_World) {
			doc_select_range(w.d, 2, 9) // two lines
			carets_add(w.d, 20, 16)
			carets_add(w.d, 41, 41)
			nm_command(w, .Cut)
		}, proc(w: ^Nm_World) {nm_command(w, .Paste)})
		add(&ops, "a paste down a column that is longer than some lines", proc(w: ^Nm_World) {
			block_set_from_points(w.d, &nm_t, 0, 11, 51, 11)
			rows := count_newlines(w.d, 0, 51) + 1
			plat.clipboard_set_text(nil, strings.repeat("row\r\n", rows, context.temp_allocator))
		}, proc(w: ^Nm_World) {nm_command(w, .Paste)})
		add(&ops, "Duplicate Line at three carets", proc(w: ^Nm_World) {three(w.d)}, proc(w: ^Nm_World) {nm_command(w, .Duplicate_Line)})
		add(&ops, "Delete Line at three carets", proc(w: ^Nm_World) {three(w.d)}, proc(w: ^Nm_World) {nm_command(w, .Delete_Line)})
		add(&ops, "Join Lines at three carets", proc(w: ^Nm_World) {three(w.d)}, proc(w: ^Nm_World) {nm_command(w, .Join_Lines)})
		add(&ops, "Move Line Down at three carets", proc(w: ^Nm_World) {three(w.d)}, proc(w: ^Nm_World) {nm_command(w, .Move_Line_Down)})
		add(&ops, "Toggle Line Comment at three carets", proc(w: ^Nm_World) {three(w.d)}, proc(w: ^Nm_World) {nm_command(w, .Toggle_Line_Comment)}, ext = "py")
		add(&ops, "Trim Trailing Whitespace at three carets", proc(w: ^Nm_World) {three(w.d)}, proc(w: ^Nm_World) {nm_command(w, .Trim_Trailing_Whitespace)})
		add(&ops, "Upper Case at three carets", proc(w: ^Nm_World) {three(w.d)}, proc(w: ^Nm_World) {nm_command(w, .Upper_Case)})
		add(&ops, "Undo that brings three carets back", proc(w: ^Nm_World) {
			three(w.d)
			carets_type(w.d, &nm_t, 'x')
			carets_end(w.d)
		}, proc(w: ^Nm_World) {doc_undo(w.d)})
		add(&ops, "Line endings: CRLF", nil, proc(w: ^Nm_World) {doc_set_line_ending(w.d, .CRLF)})
		add(&ops, "Format Document, JSON", nil, proc(w: ^Nm_World) {nm_command(w, .Format_Document)}, text = "{\"a\":[1,2,{\"b\":null}],\r\n\"c\":\"d\"}", ext = "json")
		add(&ops, "Format Document, CSS", nil, proc(w: ^Nm_World) {nm_command(w, .Format_Document)}, text = "/* c */ a{color:red;b:c}\nd{e:f}", ext = "css")
		add(&ops, "Format Document, XML", nil, proc(w: ^Nm_World) {nm_command(w, .Format_Document)}, text = "<a><b c=\"d\">t</b><!-- e --><f/></a>", ext = "xml")
		// A place in the text that a replace moves, beside the caret and the marks: a fold and
		// the list's saved place.
		places :: proc(d: ^Document) {
			d.md_fold_epoch = d.offset_epoch
			d.md_fold_flips[0] = 41
			d.filter_return = {valid = true, key = 5, top_line = 40, anchor = 44, caret = 50, cur = 44}
		}
		add(&ops, "Replace All", proc(w: ^Nm_World) {nm_find_setup(w, "i", "[i]", false);places(w.d)}, proc(w: ^Nm_World) {find_replace_all(w.d)})
		add(&ops, "Replace All with a regex", proc(w: ^Nm_World) {nm_find_setup(w, "(l)i", "<$1>", true);places(w.d)}, proc(w: ^Nm_World) {find_replace_all(w.d)})
		add(&ops, "Replace of one match", proc(w: ^Nm_World) {
			nm_find_setup(w, "(l)i", "<$1>", true)
			w.d.find.current = 0
		}, proc(w: ^Nm_World) {find_replace_current(w.d)})
		// In the filter the text's own caret is where the person left it, and stays there.
		add(&ops, "Replace All in the filter", proc(w: ^Nm_World) {
			nm_find_setup(w, "i", "[i]", false)
			w.d.filter = true
			nm_at(w.d, 60)
			places(w.d)
		}, proc(w: ^Nm_World) {find_replace_all(w.d)})
		add(&ops, "Replace of one match in the filter", proc(w: ^Nm_World) {
			nm_find_setup(w, "(l)i", "<$1>", true)
			w.d.filter = true
			w.d.find.current = 0
			w.m = find_matches_all(w.d)[0]
			nm_at(w.d, 60)
		}, proc(w: ^Nm_World) {find_replace_current(w.d)})
		add(&ops, "a grid cell", proc(w: ^Nm_World) {
			d := w.d
			d.table = true
			d.table_delim = ','
			table_edit_start(d, 1, 1, 6, 7, "2")
			clear(&d.table_edit_buf)
			append(&d.table_edit_buf, "a, \"quoted\" value")
		}, proc(w: ^Nm_World) {table_edit_commit(w.d)}, text = "a,b\n1,2\n3,4\n", ext = "csv")
		add(&ops, "a task box", nil, proc(w: ^Nm_World) {nm_command(w, .Md_Toggle_Task)}, text = "- [ ] a task\n", ext = "md")
		add(&ops, "Undo", nm_history_setup, proc(w: ^Nm_World) {doc_undo(w.d)})
		add(&ops, "Undo past lines of another program", proc(w: ^Nm_World) {
			nm_history_setup(w)
			doc_undo(w.d)
		}, proc(w: ^Nm_World) {doc_undo(w.d)})
		add(&ops, "Redo", nm_history_setup, proc(w: ^Nm_World) {doc_redo(w.d)})
		add(&ops, "a jump in the history", nm_history_setup, proc(w: ^Nm_World) {doc_history_goto(w.d, 0)})
		add(&ops, "a save", proc(w: ^Nm_World) {doc_insert_rune(w.d, 'x')}, proc(w: ^Nm_World) {w.r = doc_save(w.d, w.p)}, same = true)
		add(&ops, "a save as UTF-16", proc(w: ^Nm_World) {
			doc_insert_text(w.d, transmute([]u8)strings.repeat("caf\u00e9 \u4e2d\u6587 \U0001F600\n", 4000, context.temp_allocator))
			doc_set_encoding(w.d, .UTF16LE)
		}, proc(w: ^Nm_World) {w.r = doc_save(w.d, w.p)}, same = true)
		add(&ops, "a save as UTF-16 with no mark", proc(w: ^Nm_World) {
			doc_set_encoding(w.d, .UTF16LE)
			w.d.had_bom = false
		}, proc(w: ^Nm_World) {w.r = doc_save(w.d, w.p)}, same = true)
		add(&ops, "a line another program appended", proc(w: ^Nm_World) {
			doc_insert_rune(w.d, 'x')
			doc_save(w.d, w.p)
			f, _ := os.open(w.p, os.O_WRONLY | os.O_APPEND)
			os.write(f, transmute([]u8)string("\nSERVICE\n"))
			os.close(f)
		}, proc(w: ^Nm_World) {doc_absorb_append(w.d, plat.file_stamp(w.p))})
		return ops[:]
	}

	@(private = "file")
	nm_command :: proc(w: ^Nm_World, c: Command_Id) {
		win: plat.Window
		command_dispatch(c, {}, w.a, &win, &nm_t, 20)
	}

	@(private = "file")
	nm_op_test :: proc(bad: ^int, op: ^Nm_Op) {
		// What it makes when nothing is refused, and how many requests that takes.
		want: string
		asked := 0
		{
			w := nm_world(op)
			asked = nm_run(&w, op, 0, false)
			want = strings.clone(nm_text(w.d))
			nm_free(&w)
		}
		defer delete(want)
		refused, done, wrong := 0, 0, 0
		first := ""
		fail :: proc(wrong: ^int, first: ^string, why: string) {
			wrong^ += 1
			if first^ == "" {first^ = strings.clone(why)}
		}
		defer delete(first)
		for on in ([]bool{false, true}) do for at := 1; at < 4000; at += 1 {
			w := nm_world(op)
			d := w.d
			old := nm_text(d)
			before := nm_marks(d)
			n := nm_run(&w, op, at, on)
			got := nm_text(d)
			tag := fmt.tprintf("request %d%s refused", at, " and every later one" if on else "")
			if op.same {want_same := old == got;if !want_same {fail(&wrong, &first, fmt.tprintf("%s: the text changed to %q", tag, got[:min(len(got), 60)]))}}
			switch {
			case op.same:
				done += 1
				if !on && w.text && !w.r {fail(&wrong, &first, fmt.tprintf("%s: a buffer for the text, and the save did not work", tag))}
				if d.had_bom && strings.has_suffix(op.name, "no mark") {fail(&wrong, &first, fmt.tprintf("%s: the file gets a mark that it did not have", tag))}
				if !w.r && !d.modified {fail(&wrong, &first, fmt.tprintf("%s: not saved, and marked clean", tag))}
				if w.r {
					b, _ := plat.file_read_all(w.p, context.temp_allocator)
					e, _ := base.encode_from_utf8(transmute([]u8)got, d.enc, d.had_bom, context.temp_allocator)
					if string(b) != string(e) {fail(&wrong, &first, fmt.tprintf("%s: \"saved\", and the file holds %d bytes of %d", tag, len(b), len(e)))}
				} else {refused += 1}
			case got == want && want != old:
				done += 1
			case got == old:
				refused += 1
				after := nm_marks(d)
				in_filter := strings.has_suffix(op.name, "in the filter")
				if in_filter && w.m > 0 {
					find_wait(d)
					if m, _, ok := find_current_match(d); !ok || m != w.m {fail(&wrong, &first, fmt.tprintf("%s: the match is not the next one any more (%d)", tag, d.find.current))}
				}
				if strings.has_prefix(op.name, "Replace") && !strings.has_prefix(op.name, "Replace All") && !in_filter {after.cursor, after.anchor = before.cursor, before.anchor} // the search selects a match again
				if !strings.has_prefix(op.name, "Replace All") {after.fold, after.top, after.list, after.place = before.fold, before.top, before.list, before.place}
				if after != before {fail(&wrong, &first, fmt.tprintf("%s: the text stayed, and the rest did not: %v, before %v", tag, after, before))}
				quiet := strings.has_prefix(op.name, "a line another") || (on && (strings.has_prefix(op.name, "Cut") || strings.has_prefix(op.name, "Format"))) // no memory for their own notes either
				if !d.no_memory && w.a.notice == "" && !quiet && want != old {fail(&wrong, &first, fmt.tprintf("%s: nothing is said", tag))}
			case:
				fail(&wrong, &first, fmt.tprintf("%s: the text is %q (%d bytes)", tag, got[:min(len(got), 60)], len(got)))
			}
			// The program goes on.
			if d.table_editing {table_edit_cancel(d)}
			d.table = false
			here, all := doc_history_current(d), doc_history_len(d)
			doc_history_goto(d, 0)
			oldest := nm_text(d)
			doc_history_goto(d, all - 1)
			doc_history_goto(d, here)
			back := nm_text(d)
			// An undo past lines of another program puts them back: that text is right too.
			if back != got && !strings.contains(string(got), "SERVICE") && !strings.contains(back, "SERVICE") {fail(&wrong, &first, fmt.tprintf("%s: undo and redo give %q", tag, back[:min(len(back), 60)]))}
			nm_at(d, 0)
			doc_insert_rune(d, 'Z')
			if err := doc_save_err(d, w.p); err != .None {fail(&wrong, &first, fmt.tprintf("%s: a save after it fails: %v", tag, err))}
			b, _ := plat.file_read_all(w.p, context.temp_allocator)
			now := nm_text(d)
			e, _ := base.encode_from_utf8(transmute([]u8)now, d.enc, d.had_bom, context.temp_allocator)
			if string(b) != string(e) || !strings.has_prefix(now, "Z") {fail(&wrong, &first, fmt.tprintf("%s: a save after it writes %d bytes of %d", tag, len(b), len(e)))}
			delete(old)
			delete(got)
			delete(oldest)
			delete(back)
			delete(now)
			nm_free(&w)
			if n < at {break} // nothing was refused: every request had its turn
		}
		nm_chk(bad, wrong == 0 && (refused > 0 || asked == 0), fmt.tprintf("%s: %d requests; %d times refused whole, %d times done whole, %d wrong%s%s", op.name, asked, refused, done, wrong, " -- " if first != "" else "", first))
	}

	// A search with one of its requests refused, or with that one and every later one: it finds
	// everything, or it says that it is short, and the next one is right.
	@(private = "file")
	nm_search_test :: proc(bad: ^int) {
		Case :: struct {
			q:                  string,
			regex, sens, count: bool,
			n:                  int, // lines of the text: 20,000 take a worker
		}
		LINE :: "the First line, second-line 12 of \u00e9t\u00e9\n"
		cases := []Case {
			{"line", false, true, false, 40},
			{"FIRST", false, false, false, 20_000},
			{`(l)i\w+|[^a-f\W]{2,5}t|É`, true, false, false, 40},
			{`[a-ÿ]+e`, true, false, false, 20_000},
			{`l.ne`, true, true, true, 20_000},
		}
		for c in cases {
			d := new(Document)
			src := strings.repeat(LINE, c.n)
			doc_from_content_into(d, transmute([]u8)src, "", .UTF8)
			append(&d.find.query, c.q)
			d.find.regex, d.find.case_sens = c.regex, c.sens
			search :: proc(d: ^Document, count: bool) {
				if count {find_count_start(d, 1, d.find.query[:], d.find.regex, d.find.case_sens, false)} else {find_open(d, false, true)}
			}
			result :: proc(d: ^Document, count: bool) -> (n: int, short, over: bool) {
				for _ in 0 ..< 20_000 {
					done: bool
					if count {
						n, done = find_count_read(d)
						short = intrinsics.atomic_load(&d.fcount.s.truncated)
					} else {
						find_merge(d)
						n, done = find_total(d), find_settled(d)
						short = d.find.truncated || d.find.bad
					}
					if done {return n, short, true}
					time.sleep(time.Millisecond)
				}
				return
			}
			search(d, c.count)
			want, _, _ := result(d, c.count)
			asked, said, wrong := 0, 0, 0
			for on in ([]bool{false, true}) do for at := 1; at < 4000; at += 1 {
				nm_heap = {context.allocator, &nm_c}
				nm_temp = {context.temp_allocator, &nm_c}
				{
					context.allocator = {nm_refuse_proc, &nm_heap}
					context.temp_allocator = {nm_refuse_proc, &nm_temp}
					nm_c = {at = at, on = on}
					search(d, c.count)
					asked = nm_c.n
					nm_c = {}
				}
				n, short, over := result(d, c.count)
				if short {said += 1}
				if !over || n != want && !short {wrong += 1}
				if words := find_status_info(d); !c.count && short && (words == "No matches" || words == FIND_SEARCHING) {wrong += 1}
				search(d, c.count)
				n, short, over = result(d, c.count)
				if !over || short || n != want {wrong += 1}
				free_all(context.temp_allocator)
				if asked < at {break}
			}
			nm_chk(bad, want > 0 && said > 0 && wrong == 0, fmt.tprintf("a search for %q in %d lines%s: %d matches, %d requests; %d times it said that it is short, %d wrong", c.q, c.n, ", counted" if c.count else "", want, asked, said, wrong))
			doc_close(d)
			free(d)
		}
		// The room for the library's tree is enough, whatever the text of the pattern.
		pattern_tree_most = 0
		for s in ([]string{"a", "ab", "|", "a|", "(a)", "(?:a)", `\W`, `[\W]`, `[\D\S\W]`, "[a]", "[ab]", "a{2}", "a*", "^", "[^a-z]", "(a|b)", "[a]b|", "x[a-b]?"}) {
			for k in ([]int{1, 2, 3, 9, 33, 180, 4000}) {
				if strings.contains(s, "(a") && k > 9 {continue}
				q := strings.repeat(s, k, context.temp_allocator)
				_, _ = pattern_compile(transmute([]u8)q, false, context.temp_allocator)
			}
			free_all(context.temp_allocator)
		}
		nm_chk(bad, pattern_tree_most > 0 && pattern_tree_most <= PATTERN_TREE_BYTES / 2, fmt.tprintf("the library takes %d bytes at most for each byte of a pattern, and has %d", pattern_tree_most, PATTERN_TREE_BYTES))
		// Empty choices in a row.
		for q in ([]string{"|", "||", "a|", "a||", "(|)", "(||b)", "a||b"}) {
			_, f := pattern_compile(transmute([]u8)q, true, context.temp_allocator)
			nm_chk(bad, f.kind == .None, fmt.tprintf("%q compiles (%v)", q, f.kind))
		}
		for q in ([]string{"", "a", "(", "a|(?:"}) {
			long := strings.concatenate({q, strings.repeat("|", 20_000, context.temp_allocator), ")" if strings.contains(q, "(") else ""}, context.temp_allocator)
			_, f := pattern_compile(transmute([]u8)long, true, context.temp_allocator)
			nm_chk(bad, f.kind == .None, fmt.tprintf("%q and 20,000 | compile (%v)", q, f.kind))
		}
	}

	// A file opens whole, or not at all: an empty or a short tab would be saved over it.
	@(private = "file")
	nm_open_test :: proc(bad: ^int, name, body: string, text: string, source := false) {
		p := fmt.tprintf("%s\\open.txt", nm_dir)
		_ = os.write_entire_file(p, transmute([]u8)body)
		if source {doc_source_threshold = 1}
		defer doc_source_threshold = plat.FILE_SOURCE_THRESHOLD
		whole, not, wrong := 0, 0, 0
		first := ""
		for on in ([]bool{false, true}) do for at := 1; at < 4000; at += 1 {
			d := new(Document)
			nm_heap, nm_temp = {context.allocator, &nm_c}, {context.temp_allocator, &nm_c}
			ok: bool
			n: int
			{
				context.allocator, context.temp_allocator = {nm_refuse_proc, &nm_heap}, {nm_refuse_proc, &nm_temp}
				nm_c = {at = at, on = on, from = .Text}
				ok = doc_open_into(d, p)
				n = nm_c.n
				nm_c = {}
			}
			if ok {
				got := string(base.pt_collect(&d.pt, context.temp_allocator))
				if got != text || d.modified {
					wrong += 1
					if first == "" {first = fmt.tprintf(" -- request %d refused (%v): opened as %d bytes, want %d", at, on, len(got), len(text))}
				} else {whole += 1}
				doc_close(d)
			} else {not += 1}
			free(d)
			if n < at {break}
		}
		nm_chk(bad, wrong == 0 && whole > 0 && not > 0, fmt.tprintf("open %s: %d times whole, %d times not opened, %d wrong%s", name, whole, not, wrong, first))
		os.remove(p)
	}

	// A tab that goes to another window is written whole, or the tab stays where it is.
	@(private = "file")
	nm_handover_test :: proc(bad: ^int) {
		to := fmt.aprintf("%s\\handover", nm_dir)
		defer delete(to)
		d := new(Document)
		doc_from_content_into(d, slice.clone(transmute([]u8)string(NM_TEXT)), "", .UTF8)
		whole, not, wrong := 0, 0, 0
		first := ""
		for on in ([]bool{false, true}) do for at := 1; at < 200; at += 1 {
			os.remove(to)
			nm_heap, nm_temp = {context.allocator, &nm_c}, {context.temp_allocator, &nm_c}
			ok: bool
			n: int
			{
				context.allocator, context.temp_allocator = {nm_refuse_proc, &nm_heap}, {nm_refuse_proc, &nm_temp}
				nm_c = {at = at, on = on, from = .Above_Platform}
				ok = handover_write(d, to)
				n = nm_c.n
				nm_c = {}
			}
			h, there := handover_read(to, context.temp_allocator)
			// Not written, and the file is there: it could not be read back, and with every request
			// refused its path cannot be made either to delete it. The tab stays, so nothing is lost.
			whole_there := there && string(h.content) == NM_TEXT
			if ok != whole_there && !(on && !ok) {
				wrong += 1
				if first == "" {first = fmt.tprintf(" -- request %d refused (%v): returned %v, the file holds %d bytes", at, on, ok, len(h.content))}
			}
			if ok {whole += 1} else {not += 1}
			if n < at {break}
		}
		nm_chk(bad, wrong == 0 && whole > 0 && not > 0, fmt.tprintf("a tab for another window: %d times whole, %d times not written, %d wrong%s", whole, not, wrong, first))
		doc_close(d)
		free(d)
	}

	// A tab built from kept text has all of it, or is not built.
	@(private = "file")
	nm_restore_test :: proc(bad: ^int) {
		whole, not, wrong := 0, 0, 0
		first := ""
		for on in ([]bool{false, true}) do for at := 1; at < 200; at += 1 {
			d := new(Document)
			content := slice.clone(transmute([]u8)string(NM_TEXT))
			nm_heap, nm_temp = {context.allocator, &nm_c}, {context.temp_allocator, &nm_c}
			ok: bool
			n: int
			{
				context.allocator, context.temp_allocator = {nm_refuse_proc, &nm_heap}, {nm_refuse_proc, &nm_temp}
				nm_c = {at = at, on = on, from = .Text}
				ok = doc_from_content_into(d, content, "C:\\kept\\notes.txt", .UTF8)
				n = nm_c.n
				nm_c = {}
			}
			if ok {
				got := string(base.pt_collect(&d.pt, context.temp_allocator))
				if got == NM_TEXT && d.path == "C:\\kept\\notes.txt" {whole += 1} else {
					wrong += 1
					if first == "" {first = fmt.tprintf(" -- request %d refused (%v): %d bytes of %d, path %q", at, on, len(got), len(NM_TEXT), d.path)}
				}
				doc_close(d)
			} else {
				not += 1
				if string(content) != NM_TEXT || d.modified {wrong += 1}
				delete(content) // still the caller's
			}
			free(d)
			if n < at {break}
		}
		nm_chk(bad, wrong == 0 && whole > 0 && not > 0, fmt.tprintf("a tab from kept text: %d times whole, %d times not built, %d wrong%s", whole, not, wrong, first))
	}

	// ...and the text of a torn-off tab that could not be built is a file in the Recovered
	// folder. (With all the memory there is: this looks a folder up.)
	@(private = "file")
	nm_to_recovered_test :: proc(bad: ^int) {
		h := Handover{path = "C:\\kept\\torn.txt", content = transmute([]u8)string(NM_TEXT), modified = true}
		ok := handover_to_recovered(&h)
		found := 0
		if dir, dok := recovered_dir(); dok {
			names, _ := plat.dir_entries(dir, context.temp_allocator)
			for n in names {
				p := fmt.tprintf("%s\\%s", dir, n)
				if b, _ := plat.file_read_all(p, context.temp_allocator); string(b) == NM_TEXT && strings.contains(n, "torn") {
					found += 1
					os.remove(p)
				}
			}
		}
		nm_chk(bad, ok && found == 1, fmt.tprintf("a torn-off tab that could not be built: its text is in the Recovered folder (%v, %d file)", ok, found))
	}

	no_memory_test :: proc() -> int {
		bad := 0
		// BEFORE ANYTHING IS REFUSED: every environment value is read, and what a lookup
		// could fall back to points into the scratch folder of this mode.
		only := os.get_env("NEWTPAD_NM_ONLY", context.allocator)
		nm_trace = os.get_env("NEWTPAD_NM_TRACE", context.temp_allocator) != ""
		own := os.get_env("NEWTPAD_SESSION_DIR", context.allocator)
		if own == "" {return 1} // require_scratch_session has said why
		fake := fmt.aprintf("%s\\nomemory-default", own)
		plat.dir_create(fake)
		old_app, old_local := os.get_env("APPDATA", context.allocator), os.get_env("LOCALAPPDATA", context.allocator)
		os.set_env("APPDATA", fake)
		os.set_env("LOCALAPPDATA", fake)
		defer {
			os.set_env("APPDATA", old_app)
			os.set_env("LOCALAPPDATA", old_local)
			os.remove_all(fake)
		}
		fmt.println("nomemorytest: each request for memory of each operation refused in turn")
		nm_dir = fmt.aprintf("%s\\newtpad-nomemory-%d", os.get_env("TEMP", context.temp_allocator), plat.process_id())
		plat.dir_create(nm_dir)
		defer os.remove_all(nm_dir)
		if !plat.text_load_faces(&nm_t) {
			nm_chk(&bad, false, "no fonts: cannot lay out a column")
			return bad
		}
		plat.atomic_flush_skip = true
		defer plat.atomic_flush_skip = false
		ops := nm_ops()
		if only == "" {
			nm_open_test(&bad, "a UTF-8 file", NM_TEXT, NM_TEXT)
			nm_open_test(&bad, "a large UTF-8 file", NM_TEXT, NM_TEXT, true)
			nm_open_test(&bad, "a Windows-1252 file", "caf\xE9 na\xEFve, d\xE9j\xE0 vu", "caf\u00e9 na\u00efve, d\u00e9j\u00e0 vu")
			nm_open_test(&bad, "a UTF-16 file", "\xFF\xFEa\x00\xE9\x00\x2D\x4E", "a\u00e9\u4e2d")
			nm_handover_test(&bad)
			nm_restore_test(&bad)
			nm_to_recovered_test(&bad)
		}
		if only == "" || only == "search" {nm_search_test(&bad)}
		for &op in ops {
			if only != "" && !strings.contains(op.name, only) {continue}
			nm_op_test(&bad, &op)
		}
		made, _ := plat.path_exists(fmt.tprintf("%s\\Newtpad", fake))
		nm_chk(&bad, !made && g_real_folder_hits == 0, fmt.tprintf("no operation went to the default folder (made %v) or asked for the real one (%d times)", made, g_real_folder_hits))
		return bad
	}
}
