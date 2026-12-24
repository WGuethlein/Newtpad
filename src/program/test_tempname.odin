#+build-project-name !product
// Layer: program -- `tempnametest`: two names Newtpad picks by itself.
//
//   1. the temp file a save writes into: always a new one, never a file that is
//      already there, and gone when the save is over;
//   2. the folder dbghelp reads symbols from: this exe's, never the current one.
//
// The dispatch arm is in test_modes.odin.
package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	tn_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	tn_read :: proc(p: string) -> string {
		b, ok := plat.file_read_all(p, context.temp_allocator)
		return string(b) if ok else "<missing>"
	}

	// The names in `dir`, joined.
	@(private = "file")
	tn_list :: proc(dir: string) -> string {
		names, _ := plat.dir_entries(dir, context.temp_allocator)
		return strings.join(names, " ", context.temp_allocator)
	}

	temp_name_test_run :: proc() -> int {
		bad := 0
		dir := fmt.aprintf("%s\\newtpad-tempnametest-%d", os.get_env("TEMP", context.temp_allocator), time.tick_now()._nsec % 1000000007)
		os.make_directory(dir)
		defer {os.remove(dir);delete(dir)}
		p := fmt.aprintf("%s\\a.txt", dir)
		first := fmt.aprintf("%s.newtpad~", p)
		defer {delete(p);delete(first)}
		bytes :: proc(s: string) -> []u8 {return transmute([]u8)s}

		fmt.println("-- 1. an ordinary save --")
		{
			aw, ok := plat.atomic_write_begin(p)
			name := strings.clone(aw.tmp, context.temp_allocator)
			wrote := ok && plat.atomic_write(&aw, bytes("one"))
			during := tn_list(dir)
			err := plat.atomic_write_commit(&aw)
			tn_chk(&bad, wrote && name == first && during == "a.txt.newtpad~" && err == .None && tn_read(p) == "one" && tn_list(dir) == "a.txt", fmt.tprintf("written through %q (%q), then only the file is there: %q", during, err, tn_list(dir)))
		}

		fmt.println("-- 1. a file already has the name --")
		{
			plat.file_delete(first)
			h, _ := os.open(first, {.Write, .Create, .Trunc})
			os.write(h, bytes("somebody's own text"))
			os.close(h)
			err := plat.file_write_atomic_err(p, bytes("two"))
			tn_chk(&bad, err == .None && tn_read(p) == "two" && tn_read(first) == "somebody's own text" && tn_list(dir) == "a.txt a.txt.newtpad~", fmt.tprintf("the save works (%v, %q) and that file is not touched (%q); in the folder: %q", err, tn_read(p), tn_read(first), tn_list(dir)))
			// A failed save takes away its own temp file and not that one.
			plat.atomic_flush_readonly = true
			err = plat.file_write_atomic_err(p, bytes("three"))
			plat.atomic_flush_readonly = false
			tn_chk(&bad, err == .Flush && tn_read(p) == "two" && tn_read(first) == "somebody's own text" && tn_list(dir) == "a.txt a.txt.newtpad~", fmt.tprintf("a failed save (%v) leaves both as they were: %q", err, tn_list(dir)))
			plat.file_delete(first)
		}

		fmt.println("-- 1. two saves of one file at the same time --")
		{
			a, aok := plat.atomic_write_begin(p)
			b, bok := plat.atomic_write_begin(p)
			c, cok := plat.atomic_write_begin(p)
			na, nb, nc := strings.clone(a.tmp, context.temp_allocator), strings.clone(b.tmp, context.temp_allocator), strings.clone(c.tmp, context.temp_allocator)
			shape :: proc(p, n: string) -> bool {return n[:strings.last_index_byte(p, '\\') + 1] == p[:strings.last_index_byte(p, '\\') + 1] && strings.has_suffix(n, ".newtpad~") && len(n) == len(p) + 9}
			tn_chk(&bad, aok && bok && cok && na == first && nb != na && nc != na && nc != nb && shape(p, nb) && shape(p, nc), fmt.tprintf("each has a file of its own: %q %q %q", na[len(dir) + 1:] if aok else "", nb[len(dir) + 1:] if bok else "", nc[len(dir) + 1:] if cok else ""))
			wrote := aok && bok && cok && plat.atomic_write(&a, bytes("from a")) && plat.atomic_write(&b, bytes("from b")) && plat.atomic_write(&c, bytes("from c"))
			if aok && bok && cok {
				ea := plat.atomic_write_commit(&a)
				eb := plat.atomic_write_commit(&b)
				plat.atomic_write_abort(&c)
				tn_chk(&bad, wrote && ea == .None && eb == .None && tn_read(p) == "from b" && tn_list(dir) == "a.txt", fmt.tprintf("the last to finish wins (%q), and nothing is left: %q", tn_read(p), tn_list(dir)))
			} else {
				tn_chk(&bad, false, "all three could start")
				if aok {plat.atomic_write_abort(&a)}
				if bok {plat.atomic_write_abort(&b)}
				if cok {plat.atomic_write_abort(&c)}
			}
		}

		fmt.println("-- 1. a long name, with a file left over from a crash --")
		{
			// 246 characters and `.newtpad~` are 255, the most a name can have. Letters
			// of two and three bytes are one character each.
			worst := ""
			n_bad := 0
			for unit in ([]string{"n", "é", "日", "😀"}) {
				for total in ([]int{1, 5, 200, 237, 238, 246}) {
					each := 2 if unit == "😀" else 1 // a surrogate pair
					name := strings.repeat(unit, max(total / each, 1), context.temp_allocator)
					q := fmt.tprintf("\\\\?\\%s\\%s", dir, name)
					left := fmt.tprintf("%s.newtpad~", q)
					h, _ := os.open(left, {.Write, .Create, .Trunc})
					os.write(h, bytes("left over"))
					os.close(h)
					e1 := plat.file_write_atomic_err(q, bytes("one"))
					e2 := plat.file_write_atomic_err(q, bytes("two"))
					ok := e1 == .None && e2 == .None && tn_read(q) == "two" && tn_read(left) == "left over"
					names, _ := plat.dir_entries(dir, context.temp_allocator)
					others := 0
					for x in names {if x != name && x != fmt.tprintf("%s.newtpad~", name) && x != "a.txt" {others += 1}}
					if !ok || others != 0 {
						n_bad += 1
						worst = fmt.tprintf("%s x %d: %v %v, %d other files", unit, total, e1, e2, others)
					}
					plat.file_delete(q)
					plat.file_delete(left)
				}
			}
			tn_chk(&bad, n_bad == 0, fmt.tprintf("24 names, up to 246 characters: each is saved twice beside a file left over, and that file stays (%d failed; %s)", n_bad, worst))
		}

		fmt.println("-- 1. a folder has the name --")
		{
			plat.dir_create(first)
			err := plat.file_write_atomic_err(p, bytes("four"))
			code := plat.last_error()
			tn_chk(&bad, err == .Create_Temp && code == 5 && tn_read(p) == "from b", fmt.tprintf("the save fails before anything is written (%v, Windows error %d, %q)", err, code, tn_read(p)))
			plat.dir_remove(first)
		}
		plat.file_delete(p)

		fmt.println("-- 1. the start-up sweep knows a backup's second name --")
		{
			root, rok := session_dir()
			backups := fmt.tprintf("%s\\backups", root)
			plat.dir_create(backups)
			slot := fmt.tprintf("%s\\backup-7", backups)
			a, _ := plat.atomic_write_begin(slot)
			b, bok := plat.atomic_write_begin(slot)
			nb := strings.clone(b.tmp, context.temp_allocator)
			// A crash in the middle: both files stay. Commit under another name frees
			// the handles, so write them again by hand.
			plat.atomic_write_abort(&a)
			plat.atomic_write_abort(&b)
			for n in ([]string{fmt.tprintf("%s.newtpad~", slot), nb}) {
				h, _ := os.open(n, {.Write, .Create, .Trunc})
				os.write(h, bytes("half"))
				os.close(h)
			}
			// Only the temp files count: the store can hold another mode's backup.
			left :: proc(dir: string) -> string {
				out := make([dynamic]string, 0, 4, context.temp_allocator)
				for n in strings.split(tn_list(dir), " ", context.temp_allocator) {if strings.has_suffix(n, "~") {append(&out, n)}}
				return strings.join(out[:], " ", context.temp_allocator)
			}
			before := left(backups)
			session_sweep_tmp()
			tn_chk(&bad, rok && bok && len(strings.split(before, " ", context.temp_allocator)) == 2 && nb != fmt.tprintf("%s.newtpad~", slot) && left(backups) == "", fmt.tprintf("%q before, %q after", before, left(backups)))
		}

		fmt.println("-- 1. ...and session.txt's, and a half copy in the Recovered folder --")
		{
			// A store of its own: an earlier mode of a sweep can have left files in this one.
			home := os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator)
			os.set_env("NEWTPAD_SESSION_DIR", fmt.tprintf("%s\\tempname-store", home))
			defer os.set_env("NEWTPAD_SESSION_DIR", home)
			root, _ := session_dir()
			txt := fmt.tprintf("%s\\session.txt", root)
			plat.file_write_atomic(txt, bytes("newtpad-session 6\nactive 0\n"))
			put :: proc(p: string) {
				h, _ := os.open(p, {.Write, .Create, .Trunc})
				os.write(h, transmute([]u8)string("half"))
				os.close(h)
			}
			a, _ := plat.atomic_write_begin(txt)
			b, bok := plat.atomic_write_begin(txt)
			ours := [2]string{strings.clone(a.tmp, context.temp_allocator), strings.clone(b.tmp, context.temp_allocator)}
			plat.atomic_write_abort(&a)
			plat.atomic_write_abort(&b)
			// Names that are near and are not ours.
			others := [?]string{"session.txt.old", "my-session.txt.newtpad~", "session.txt.x.newtpad~", "session.tx.newtpad~", "session.tx\u00e9.newtpad~"}
			for p in ours {put(p)}
			for n in others {put(fmt.tprintf("%s\\%s", root, n))}
			session_sweep_own_tmp(true)
			left := ""
			for p in ours {if ex, _ := plat.path_exists(p); ex {left = p}}
			kept := 0
			for n in others {if ex, _ := plat.path_exists(fmt.tprintf("%s\\%s", root, n)); ex {kept += 1}}
			ex, _ := plat.path_exists(txt)
			tn_chk(&bad, bok && ours[1] != ours[0] && left == "" && kept == len(others) && ex, fmt.tprintf("%q and %q: left %q; %d of %d other files stay, session.txt too %v", ours[0][len(root) + 1:], ours[1][len(root) + 1:], left, kept, len(others), ex))
			for n in others {plat.file_delete(fmt.tprintf("%s\\%s", root, n))}

			// The copy that a save into a file writes first, and a crash in the middle of it.
			// Only an old one: another window can be writing it now.
			dir, _ := recovered_dir()
			half := fmt.tprintf("%s\\2026-01-02 030405 0-77001 notes.txt.txt", dir)
			c, _ := plat.atomic_write_begin(half)
			d, _ := plat.atomic_write_begin(half)
			tmps := [2]string{strings.clone(c.tmp, context.temp_allocator), strings.clone(d.tmp, context.temp_allocator)}
			plat.atomic_write_abort(&c)
			plat.atomic_write_abort(&d)
			for p in tmps {put(p)}
			put(half)
			put(fmt.tprintf("%s\\a file of the user.txt.newtpad~", dir))
			session_sweep_own_tmp(true)
			young := len(strings.split(tn_list(dir), "~", context.temp_allocator)) - 1
			g_recovered_tmp_age_s = -1
			session_sweep_own_tmp(false) // a window of its own: the folder is not its business
			window := len(strings.split(tn_list(dir), "~", context.temp_allocator)) - 1
			session_sweep_own_tmp(true)
			g_recovered_tmp_age_s = 600
			tn_chk(&bad, young == 3 && window == 3 && tn_list(dir) == "2026-01-02 030405 0-77001 notes.txt.txt a file of the user.txt.newtpad~", fmt.tprintf("half copies: %d while they are new, %d for a window without the main store, then left: %q", young, window, tn_list(dir)))
			for n in ([]string{"2026-01-02 030405 0-77001 notes.txt.txt", "a file of the user.txt.newtpad~"}) {plat.file_delete(fmt.tprintf("%s\\%s", dir, n))}
		}

		fmt.println("-- 2. symbols come from this exe's folder --")
		{
			buf: [1024]u16
			n := plat.crash_sym_dir(buf[:])
			sb := strings.builder_make(context.temp_allocator)
			for c in buf[:n] {strings.write_rune(&sb, rune(c))} // the build's folder is ASCII
			exe := plat.exe_path()
			want := exe[:strings.last_index_byte(exe, '\\') + 1]
			tn_chk(&bad, n > 3 && strings.to_string(sb) == want && buf[n] == 0, fmt.tprintf("%q (want %q)", strings.to_string(sb), want))
			small: [8]u16
			tn_chk(&bad, plat.crash_sym_dir(small[:]) == 0, "a path that does not fit gives none, not a part of one")
			src := #load("../platform/crash.odin", string)
			tn_chk(&bad, strings.count(src, "SymInitializeW(win.GetCurrentProcess(), cast(win.wstring)&dir[0]") == 1 && !strings.contains(src, "win.SymInitialize("), "...and dbghelp is started with it, in the one place")
		}
		return bad
	}
}
