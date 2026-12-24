#+build-project-name !product
// Layer: program -- THE STORE GUARD and its test, `storeguardtest`.
//
// A headless mode or a driven window never uses the folders of the person at this
// machine, whatever its environment says or fails to say. store_folder (session.odin)
// asks store_test_refused, the answer for such a folder is "no store", and the mode
// fails at its shared exit (mode_done).
package main

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	// The real folders: roaming, local, and one place for this file's own test. On the
	// heap, not the context's allocator, so that a test that refuses memory cannot
	// leave the guard without them.
	@(private = "file")
	g_real_folders: [3]string
	g_real_folder_hits: int

	// First of all in every test process, before a mode can allocate or save.
	store_test_guard :: proc() {
		for dir, i in ([2]string{plat.folder_roaming_appdata(), plat.folder_local_appdata()}) {
			if dir == "" {
				// Without the names there is nothing to compare with: run nothing.
				fmt.println("FAIL the user's own folders are not known, so no test may run")
				os.exit(2)
			}
			g_real_folders[i] = strings.concatenate({dir, "\\Newtpad"}, runtime.default_allocator())
		}
	}

	// No mode answered: this is a real window, opened by hand from a debug build. A
	// driven one keeps the guard.
	store_test_guard_off :: proc() {
		if len(os.args) > 1 && os.args[1] == "drive" {return}
		g_real_folders = {}
	}

	// `dir` is one of the real folders, or inside one. Either slash; allocates nothing.
	store_test_refused :: proc(dir: string) -> bool {
		same :: proc(a, b: string) -> bool {
			for i in 0 ..< len(a) {
				x, y := a[i], b[i]
				if x == '/' {x = '\\'}
				if x >= 'A' && x <= 'Z' {x += 32}
				if y >= 'A' && y <= 'Z' {y += 32}
				if x != y {return false}
			}
			return true
		}
		for r in g_real_folders {
			if r == "" || len(dir) < len(r) || !same(dir[:len(r)], r) {continue}
			if len(dir) > len(r) && dir[len(r)] != '\\' && dir[len(r)] != '/' {continue}
			g_real_folder_hits += 1
			return true
		}
		return false
	}

	@(private = "file")
	sg_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	// An allocator that refuses request `at` (and every later one when `on`).
	@(private = "file")
	Sg_Refuse :: struct {
		under: mem.Allocator,
		n, at: int,
		on:    bool,
	}

	@(private = "file")
	sg_refuse_proc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
		r := (^Sg_Refuse)(data)
		#partial switch mode {
		case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
			r.n += 1
			if r.n == r.at || (r.on && r.n > r.at) {return nil, .Out_Of_Memory}
		}
		return r.under.procedure(r.under.data, mode, size, alignment, old, old_size, loc)
	}

	store_guard_test :: proc() -> int {
		bad := 0
		scratch := strings.clone(os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator))
		// Everything a broken lookup could fall back to points into the scratch folder
		// first, so that this test harms nothing also when the code under it is wrong.
		fake := fmt.aprintf("%s\\guard-fake", scratch)
		plat.dir_create(fake)
		old_app := strings.clone(os.get_env("APPDATA", context.temp_allocator))
		old_local := strings.clone(os.get_env("LOCALAPPDATA", context.temp_allocator))
		os.set_env("APPDATA", fake)
		os.set_env("LOCALAPPDATA", fake)
		fallback := fmt.aprintf("%s\\Newtpad", fake)
		defer {
			os.set_env("APPDATA", old_app)
			os.set_env("LOCALAPPDATA", old_local)
			os.set_env("NEWTPAD_SESSION_DIR", scratch)
			os.remove_all(fake)
		}

		fmt.println("-- not set, set, and not readable are three answers --")
		NAME :: "NEWTPAD_GUARD_TEST"
		os.unset_env(NAME)
		_, s := plat.env_read(NAME)
		sg_chk(&bad, s == .Not_Set, fmt.tprintf("a variable that is not there: %v", s))
		os.set_env(NAME, "C:\\d\u00e9j\u00e0 \u4e2d\\x y")
		v, s2 := plat.env_read(NAME)
		sg_chk(&bad, s2 == .Set && v == "C:\\d\u00e9j\u00e0 \u4e2d\\x y", fmt.tprintf("its text comes back whole: %v %q", s2, v))
		{
			no := Sg_Refuse{under = context.allocator, at = 1}
			_, s3 := plat.env_read(NAME, {sg_refuse_proc, &no})
			sg_chk(&bad, s3 == .Failed, fmt.tprintf("no memory for the copy: %v", s3))
		}
		os.set_env(NAME, strings.repeat("x", 5000, context.temp_allocator))
		_, s4 := plat.env_read(NAME)
		sg_chk(&bad, s4 == .Failed, fmt.tprintf("longer than any folder: %v", s4))
		os.unset_env(NAME)

		fmt.println("-- a process with its own folder never uses the default one --")
		{
			a := new(App)
			d := new(Document)
			doc_from_content_into(d, transmute([]u8)strings.clone("the first text\nmore\n"), "", base.Encoding.UTF8)
			app_activate(a, app_add(a, d))
			a.settings.restore_session = true
			sg_chk(&bad, session_save(a), "a save with memory works")
			others, asked := 0, 0
			for on in ([2]bool{false, true}) {
				for at := 1; at < 400; at += 1 {
					heap, temp := context.allocator, context.temp_allocator
					r := Sg_Refuse{under = temp, at = at, on = on}
					root, spool: string
					rok, sok: bool
					{
						context.temp_allocator = {sg_refuse_proc, &r}
						root, rok = session_root()
						spool, sok = spool_dir()
						if rok && root != scratch {others += 1}
						if sok && !strings.has_prefix(spool, scratch) {others += 1}
					}
					context.allocator, context.temp_allocator = heap, temp
					if r.n < at {break}
					asked = max(asked, at)
				}
			}
			ex, _ := plat.path_exists(fallback)
			sg_chk(&bad, asked >= 3 && others == 0 && !ex, fmt.tprintf("each of %d requests for memory refused in turn: the own folder or none (%d others, the default one made %v)", asked, others, ex))
			app_destroy(a)
			free(a)
		}

		fmt.println("-- the guard --")
		roam, local := plat.folder_roaming_appdata(), plat.folder_local_appdata()
		for c in ([?]struct {
				dir:  string,
				want: bool,
			} {
				{fmt.tprintf("%s\\Newtpad", roam), true},
				{fmt.tprintf("%s\\NEWTPAD\\backups", roam), true},
				{fmt.tprintf("%s/Newtpad/spool", local), true},
				{fmt.tprintf("%s\\Newtpad\\spool", local), true},
				{fmt.tprintf("%s\\NewtpadScratch", roam), false},
				{roam, false},
				{scratch, false},
				{"", false},
			}) {
			got := store_test_refused(c.dir)
			sg_chk(&bad, got == c.want, fmt.tprintf("%q refused %v", c.dir, got))
		}
		// The whole way, with the fake folder in the place of the real one.
		os.unset_env("NEWTPAD_SESSION_DIR")
		g_real_folders[2] = fallback
		before := g_real_folder_hits
		_, rok := session_root()
		_, sok := spool_dir()
		made, _ := plat.path_exists(fallback)
		sg_chk(&bad, !rok && !sok && !made && g_real_folder_hits == before + 2, fmt.tprintf("a mode with no folder of its own gets none (root %v, spool %v, made %v, %d noted)", rok, sok, made, g_real_folder_hits - before))
		g_real_folders[2] = ""
		os.set_env("NEWTPAD_SESSION_DIR", scratch)
		g_real_folder_hits = 0 // asked for above, on purpose
		return bad
	}
}
