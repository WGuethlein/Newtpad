// Layer: program -- a session.txt that is damaged, and what a start does about it.
//
// A power cut or a disk that fails can leave the file as zeros, cut it in the middle, or give
// it another text. Another program can hold it so that it cannot be read. THE RULES:
//
//   - ONE READER (session_txt_parse) decides which lines are whole. A line that is cut, that
//     holds a control character, or whose numbers are none is no line at all: the end of a path
//     that is missing would put a person's text under the name of another file.
//   - A CHECK SUM says which lines are what Newtpad wrote (session_sum_line). A line in doubt is no
//     line either: its text comes back as Recovered, and never under a file's name.
//   - Every backup that no whole line names comes back as a Recovered tab in the SAME start.
//   - NOTHING IS DELETED ON THE WORD OF A DAMAGED FILE: no sweep in that run
//     (Store_State.no_sweep), and what it says about other stores does not count (store_marks).
//   - The damaged file is copied beside itself before anything replaces it, SESSION_ASIDE_MAX of
//     them at most.
//   - One card says it, and it stays until it is closed.
package main

import fmt "src:say"
import filepath "src:pathname"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"
import plat "src:platform"

// In the order of how little is known.
Session_Damage :: enum u8 {
	None,
	Part, // some of its lines could be read
	Whole, // it is no session file, or empty
	Held, // it is there and cannot be read
}

Session_Tab_Line :: struct {
	l:    Session_Line,
	form: bool, // session_line_decode
}

// What session.txt says. Temp-allocated.
Session_Txt :: struct {
	exists: bool,
	read:   bool, // `tabs` is what it names, whatever is missing
	damage: Session_Damage,
	proven: bool, // its check sum is there, and right
	active: int, // a line's number in `tabs`
	lines:  []string, // the whole lines that are no tabs, and those that are
	tabs:   [dynamic]Session_Tab_Line,
}

// The format that session_txt_make writes.
SESSION_FORMAT :: 6

@(private = "file")
SESSION_HEAD :: "newtpad-session"

// --- the check sum ------------------------------------------------------------------------
//
//   newtpad-session 6
//   active 0
//   checked
//   <a line for each tab>
//   seq 134...
//   sum <the sum of each tab's line, in hex, with commas; or -> <the sum of every byte before it>
//
// A file that says `checked` has the last line, or it was cut. So a file of an older build, which
// has neither, is no damaged one. Every build takes a line of fewer than six words for no tab and
// goes on (read in v0.142.2 and each one after it), so all of them read this file.
//
// When the whole sum is wrong, the sums of the lines say which ones are still right.
SESSION_CHECKED :: "checked"

@(private = "file")
SESSION_SUM :: "sum "

@(private = "file")
session_sum :: proc(s: string) -> u32 {
	h := fnv1a(FNV_OFFSET, transmute([]u8)s)
	return u32(h ~ (h >> 32))
}

// The last line, for what is in `sb`. `lines` in any order: a sum belongs to its bytes.
@(optimization_mode = "favor_size")
session_sum_line :: proc(sb: ^strings.Builder, lines: []Session_Out) {
	strings.write_string(sb, SESSION_SUM)
	for l, i in lines {fmt.sbprintf(sb, "%s%08x", "," if i > 0 else "", session_sum(strings.trim_suffix(l.text, "\n")))}
	if len(lines) == 0 {strings.write_byte(sb, '-')}
	strings.write_byte(sb, ' ')
	fmt.sbprintf(sb, "%08x\n", session_sum(strings.to_string(sb^)))
}

// The last line read back. `sums`: of the lines. `there`: it is such a line. `right`: the file is
// what was written.
@(private = "file")
session_sum_read :: proc(data, last: string) -> (sums: map[u32]bool, there, right: bool) {
	if !strings.has_prefix(last, SESSION_SUM) || session_line_marred(last) {return}
	f := strings.split(last, " ", context.temp_allocator)
	if len(f) != 3 {return}
	all, ok := strconv.parse_u64(f[2], 16)
	if !ok || len(f[2]) != 8 {return}
	sums = make(map[u32]bool, context.temp_allocator)
	list := f[1]
	for x in strings.split_iterator(&list, ",") {if v, vok := strconv.parse_u64(x, 16); vok && len(x) == 8 {sums[u32(v)] = true}}
	return sums, true, u32(all) == session_sum(data[:len(data) - 1 - len(f[2])])
}

@(optimization_mode = "favor_size")
session_txt_parse :: proc(data: string) -> (t: Session_Txt) {
	t.exists, t.damage = true, .Whole
	t.tabs.allocator = context.temp_allocator
	all := strings.split_lines(data, context.temp_allocator)
	if len(all) < 2 || !strings.has_prefix(all[0], SESSION_HEAD) {return}
	ver, vok := strconv.parse_int(strings.trim_space(all[0][len(SESSION_HEAD):]), 10)
	if !vok || ver < 1 {return}
	t.read, t.damage = true, .None
	// Every build ends every line with a newline, so what is after the last one was cut.
	cut := all[len(all) - 1] != ""
	if cut {t.damage = .Part}
	all = all[1:len(all) - 1]
	sums: map[u32]bool
	there := false
	if !cut && len(all) > 0 {sums, there, t.proven = session_sum_read(data, all[len(all) - 1])}
	if !t.proven && !cut && (there || slice.contains(all, SESSION_CHECKED)) {
		t.damage = .Part
		// Without the last line there is nothing to ask. What is missing is between here and
		// there, and what is now the last line can be the head of one and the tail of another.
		if !there {all = all[:len(all) - 1]}
		// No older format has a check sum: it is the number in the first line that is wrong.
		ver = max(ver, SESSION_FORMAT)
	}
	if len(all) > 0 && strings.has_prefix(all[0], "active ") {
		t.active, _ = strconv.parse_int(all[0][len("active "):], 10)
		all = all[1:]
	} else {
		t.damage = .Part
	}
	good := make([dynamic]string, 0, len(all), context.temp_allocator)
	t.tabs = make([dynamic]Session_Tab_Line, 0, len(all), context.temp_allocator)
	for line in all {
		if session_line_marred(line) {
			t.damage = .Part
			continue
		}
		if l, form, ok := session_line_decode(line, ver); ok {
			if there && !t.proven && session_sum(line) not_in sums {continue}
			append(&t.tabs, Session_Tab_Line{l, form})
		} else if strings.count(line, " ") >= 5 {
			t.damage = .Part // as long as a tab's line, and none
			continue
		}
		// A shorter one is a word and what belongs to it: `seq`, `order`, `adopted`, or
		// something of a newer build.
		append(&good, line)
	}
	session_same_backup(&t)
	t.lines = good[:]
	return
}

// Two lines that name one backup: no build writes that, so one of the numbers is not what it was,
// and nobody knows which. None of them has the text then: their files open as they are, and the
// text comes back as a Recovered tab, not under the name of another file. The same tab twice is
// one tab.
@(private = "file")
session_same_backup :: proc(t: ^Session_Txt) {
	for i := 0; i < len(t.tabs); i += 1 {
		n := t.tabs[i].l.backup
		if n < 0 {continue}
		others := false
		for j := len(t.tabs) - 1; j > i; j -= 1 {
			if t.tabs[j].l.backup != n {continue}
			t.damage = .Part
			if t.tabs[j].l.path == t.tabs[i].l.path {
				ordered_remove(&t.tabs, j)
			} else {
				t.tabs[j].l.backup = -1
				others = true
			}
		}
		if others {t.tabs[i].l.backup = -1}
	}
}

// No path and no number has a control character in it.
@(private = "file")
session_line_marred :: proc(line: string) -> bool {
	for i in 0 ..< len(line) {if line[i] < 32 {return true}}
	return false
}

// How long a start waits for a session.txt that another program holds.
SESSION_TXT_WAIT_MS :: 1000

// `dir`\session.txt. `wait`: a start; a scanner has it only for a moment.
@(optimization_mode = "favor_size")
session_txt_read :: proc(dir: string, wait := false) -> (t: Session_Txt) {
	sp, _ := filepath.join({dir, "session.txt"}, context.temp_allocator)
	for waited := 0;; waited += 50 {
		if data, ok := plat.file_read_all(sp, context.temp_allocator); ok {return session_txt_parse(string(data))}
		if ex, _ := plat.path_exists(sp); !ex {return {}}
		if !wait || waited >= SESSION_TXT_WAIT_MS {return {exists = true, damage = .Held}}
		time.sleep(50 * time.Millisecond)
	}
}

// --- the damaged file, for a look later ---------------------------------------------------

SESSION_ASIDE_MAX :: 3

// `dir`\session.txt as <root>\session-damaged-<k>.txt, in the place of the oldest when there
// are SESSION_ASIDE_MAX. The file itself stays where it is. One that cannot be read can only
// be moved (`may_move`): then the caller writes the new one at once. False: it is not kept,
// and must not be written over.
@(optimization_mode = "favor_size")
session_put_aside :: proc(dir: string, may_move: bool) -> bool {
	root := session_root() or_return
	src := fmt.tprintf("%s\\session.txt", dir)
	if ex, _ := plat.path_exists(src); !ex {return true}
	data, read := plat.file_read_all(src, context.temp_allocator)
	if read && len(data) == 0 {return true} // there is nothing in it
	free, oldest := "", ""
	oldest_at := max(u64)
	for k in 1 ..= SESSION_ASIDE_MAX {
		p := fmt.tprintf("%s\\session-damaged-%d.txt", root, k)
		if ex, _ := plat.path_exists(p); !ex {
			if free == "" {free = p}
			continue
		}
		if read && kept_is(p, data) {return true} // from a start that ended before its first save
		if st := plat.file_stamp(p); st.mtime < oldest_at {oldest, oldest_at = p, st.mtime}
	}
	dst := free if free != "" else oldest
	if read {return kept_write(dst, data)}
	return may_move && plat.file_rename_over(src, dst)
}

// --- what the person is told --------------------------------------------------------------

// A card has three lines, so this is short. `opened` texts are in Recovered tabs, `more` are in
// the Recovered folder for want of room, and `left` could not be moved yet. `crashed`: the
// window before this one crashed, and nothing was lost by it.
session_damage_text :: proc(damage: Session_Damage, opened, more, left: int, crashed: bool) -> string {
	sb := strings.builder_make(context.temp_allocator)
	head := "The list of your open tabs was damaged."
	#partial switch damage {
	case .Part:
		head = "A part of the list of your open tabs was damaged."
	case .Held:
		head = "The list of your open tabs could not be read."
	}
	if crashed {head = fmt.tprintf("Newtpad closed unexpectedly, and %s%s", strings.to_lower(head[:1], context.temp_allocator), head[1:])}
	strings.write_string(&sb, head)
	switch {
	case opened == 1:
		strings.write_string(&sb, " 1 unsaved text is in a tab named Recovered.")
	case opened > 1:
		fmt.sbprintf(&sb, " %d unsaved texts are in tabs named Recovered.", opened)
	}
	if more > 0 {fmt.sbprintf(&sb, " %d more %s in the Recovered folder.", more, "is" if more == 1 else "are")}
	if left > 0 {
		what := "more" if opened + more > 0 else "unsaved text" if left == 1 else "unsaved texts"
		fmt.sbprintf(&sb, " %d %s could not be opened yet.", left, what)
	}
	strings.write_string(&sb, " Files that were open can be missing. They are not changed.")
	return strings.to_string(sb)
}

session_damage_say :: proc(a: ^App, r: ^Start_Restore, left: int, crashed: bool) {
	acts := make([dynamic]Notice_Action, 0, 2, context.temp_allocator)
	if len(recent_list()) > 0 {append(&acts, Notice_Action{"Open recent", .Open_Recent, ""})}
	if r.more > 0 {append(&acts, Notice_Action{"Open folder", .Open_Recovered_Folder, ""})}
	notice_post(a, session_damage_text(r.damage, r.opened, r.more, left, crashed), .Info, .Session_Damaged, acts[:])
}
