#+build-project-name !product
// Layer: program -- `storeclaimtest`: two live processes never write the same session store.
//
// THE SEAM FOR TWO LOGON SESSIONS. The single-instance mutex is per Windows
// logon session (`Local\`), so two sessions of one account each have a
// "primary". Here each CHILD process (`storeclaimchild`) calls
// session_take_store(primary = true, detach = false) directly: exactly what
// main.odin does in a process that won its own session's mutex. The store
// lock under test is the real one, on a real file, held by a real process
// (this one, or a child), so liveness is the handle's and never a pid's.
// tools\drive\storeclaimtest.py covers the same through main.odin, with two
// driver namespaces (each its own mutex) on one store.
//
// Every case runs on its own scratch root (asserted not under %APPDATA%).
package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	// The child's verdicts, as exit codes.
	SC_MAIN :: 10 // took the main store
	SC_OTHER :: 11 // another live process has it: a window store, and the D8 note
	SC_WINDOW :: 12 // could not take it for another reason: a window store, no note
	SC_REMOTE :: 13 // another computer's Newtpad has it: a window store, the other-computer note

	// `storeclaimchild [hold_ms]`: take a store as main.odin does, save one
	// dirty tab into it, hold it for hold_ms, and exit with the verdict.
	store_claim_child :: proc() -> u32 {
		// `storeclaimchild adopt`: adopt the dead window stores as a start does;
		// the exit code is how many.
		// `storeclaimchild window <fails>`: a window store, with that many lock
		// failures injected; the exit code names the store taken (30 + which
		// name, 39 for none).
		if os.args[2] == "window" && len(os.args) > 3 {
			g_window_lock_fail, _ = strconv.parse_int(os.args[3])
			session_take_store(false, true)
			session_sweep_own_tmp(false) // as main.odin does next
			if !session_owns_window_store() {
				d, _ := session_dir()
				root, _ := session_root()
				return 39 if d == root else 38 // 38: a store this process does not hold
			}
			d, _ := session_dir()
			if plat.lock_try(fmt.tprintf("%s\\lock", d)) {return 38} // its lock must be held
			base_name := d[strings.last_index_byte(d, '\\') + 1:]
			stem := fmt.tprintf("%d", plat.process_id())
			if base_name == stem {return 31}
			if strings.has_prefix(base_name, fmt.tprintf("%s-", stem)) {
				k, _ := strconv.parse_int(base_name[len(stem) + 1:])
				return u32(30 + k)
			}
			return 37
		}
		if os.args[2] == "adopt" {
			a: App
			app_new_scratch(&a)
			n := session_adopt_orphans(&a)
			app_destroy(&a)
			return u32(n)
		}
		hold := 0
		if len(os.args) > 2 {hold, _ = strconv.parse_int(os.args[2])}
		main_store, other := session_take_store(true, false)
		a: App
		app_new_scratch(&a)
		doc_insert_text(a.docs[0], transmute([]u8)fmt.tprintf("text of child %d\n", plat.process_id()))
		session_save(&a, false)
		if hold > 0 {time.sleep(time.Duration(hold) * time.Millisecond)}
		session_release_window_store()
		session_release_main_store()
		app_destroy(&a)
		if other && session_other_computer {return SC_REMOTE}
		return SC_MAIN if main_store else (SC_OTHER if other else SC_WINDOW)
	}

	@(private = "file")
	sc_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	sc_scratch: string
	@(private = "file")
	sc_seq: int

	@(private = "file")
	sc_root :: proc(bad: ^int, name: string) -> (string, bool) {
		sc_seq += 1
		dir := fmt.aprintf("%s\\sc-%d-%s", sc_scratch, sc_seq, name)
		plat.dir_create(dir)
		appdata := strings.to_lower(os.get_env("APPDATA", context.temp_allocator), context.temp_allocator)
		if appdata != "" && strings.has_prefix(strings.to_lower(dir, context.temp_allocator), appdata) {
			sc_chk(bad, false, fmt.tprintf("root %q is under %%APPDATA%%: refusing", dir))
			return "", false
		}
		os.set_env("NEWTPAD_SESSION_DIR", dir)
		return dir, true
	}

	@(private = "file")
	sc_child :: proc(hold_ms: int) -> rawptr {
		return plat.process_start_for_test(plat.exe_path(), {"storeclaimchild", fmt.tprintf("%d", hold_ms)})
	}

	@(private = "file")
	sc_wait :: proc(h: rawptr) -> u32 {
		code, _ := plat.process_wait_code_for_test(h, 20_000)
		return code
	}

	@(private = "file")
	sc_windows :: proc(root: string) -> int {
		names, _ := plat.dir_entries(fmt.tprintf("%s\\windows", root), context.temp_allocator)
		return len(names)
	}

	// A dead window's store, as a crash leaves it: session.txt naming one
	// untitled tab whose text is in backup-0, and a lock file nobody holds.
	@(private = "file")
	sc_orphan :: proc(root, name, text: string) -> string {
		d := fmt.tprintf("%s\\windows\\%s", root, name)
		plat.dir_create(fmt.tprintf("%s\\windows", root)) // one level per call
		plat.dir_create(d)
		plat.dir_create(fmt.tprintf("%s\\backups", d))
		plat.file_write_atomic(fmt.tprintf("%s\\backups\\backup-0", d), transmute([]u8)text)
		plat.file_write_atomic(fmt.tprintf("%s\\session.txt", d), transmute([]u8)string("newtpad-session 6\nactive 0\n0 0 0 0 0 0 0 0 0 0 0 0 - 0 \n"))
		plat.file_write_atomic(fmt.tprintf("%s\\lock", d), nil)
		return d
	}

	@(private = "file")
	sc_tabs_with :: proc(a: ^App, text: string) -> int {
		n := 0
		for d in a.docs {if string(base_collect_sc(d)) == text {n += 1}}
		return n
	}

	@(private = "file")
	base_collect_sc :: proc(d: ^Document) -> []u8 {
		return base.pt_collect(&d.pt)
	}

	store_claim_test :: proc() -> int {
		bad := 0
		tmp := os.get_env("TEMP", context.temp_allocator)
		sc_scratch = fmt.aprintf("%s\\newtpad-storeclaim-%d", tmp, plat.process_id())
		plat.dir_create(sc_scratch)
		defer os.remove_all(sc_scratch)
		saved_env := os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator)
		defer os.set_env("NEWTPAD_SESSION_DIR", saved_env)

		fmt.println("-- S1: a second session's process gets a window store, in either order --")
		if root, ok := sc_root(&bad, "order"); ok {
			// This process is the first session's owner.
			mok, _ := session_claim_main_store()
			sc_chk(&bad, mok, "precondition: this process took the main store")
			c := sc_wait(sc_child(0))
			sc_chk(&bad, c == SC_OTHER, fmt.tprintf("a second primary, while it is held: a window store and the note (verdict %d)", c))
			sc_chk(&bad, sc_windows(root) == 1, fmt.tprintf("...whose text is in a window store of its own (%d stores)", sc_windows(root)))
			rs, _ := plat.path_exists(fmt.tprintf("%s\\session.txt", root))
			sc_chk(&bad, !rs, "...and it wrote nothing into the main store")
			plat.main_lock_release()
			// The other order: the child holds the main store while this process
			// asks for it.
			h := sc_child(3000)
			time.sleep(1000 * time.Millisecond)
			mok2, busy := session_claim_main_store()
			sc_chk(&bad, !mok2 && busy, fmt.tprintf("this process, while a child owns it: refused as busy (%v, %v)", mok2, busy))
			c2 := sc_wait(h)
			sc_chk(&bad, c2 == SC_MAIN, fmt.tprintf("the child took the main store (verdict %d)", c2))
			mok3, _ := session_claim_main_store()
			sc_chk(&bad, mok3, "after it exits, the lock file it left is free: liveness is the handle, not the file")
			plat.main_lock_release()
		}

		fmt.println("-- S2: a third and a fourth process at once: one owner --")
		if _, ok := sc_root(&bad, "four"); ok {
			hs: [4]rawptr
			for i in 0 ..< 4 {hs[i] = sc_child(1500)}
			mains, others := 0, 0
			for i in 0 ..< 4 {
				switch sc_wait(hs[i]) {
				case SC_MAIN:
					mains += 1
				case SC_OTHER:
					others += 1
				}
			}
			sc_chk(&bad, mains == 1 && others == 3, fmt.tprintf("four at once: one main store, three window stores (%d, %d)", mains, others))
		}

		fmt.println("-- S3: a lock that cannot be taken for another reason --")
		if root, ok := sc_root(&bad, "readonly"); ok {
			lp := fmt.tprintf("%s\\lock", root)
			plat.file_write_atomic(lp, nil)
			plat.file_readonly_for_test(lp, true)
			c := sc_wait(sc_child(0))
			plat.file_readonly_for_test(lp, false)
			rs, _ := plat.path_exists(fmt.tprintf("%s\\session.txt", root))
			sc_chk(&bad, c == SC_WINDOW && !rs && sc_windows(root) == 1, fmt.tprintf("a read-only lock file: a window store, no note, nothing written to session.txt (verdict %d, session.txt %v)", c, rs))
		}

		fmt.println("-- S4: adoption decides liveness by the lock, never by the pid --")
		if root, ok := sc_root(&bad, "live"); ok {
			// A store named after a LIVE pid (this one) whose lock nobody holds.
			sc_orphan(root, fmt.tprintf("%d", plat.process_id()), "orphan under a live pid\n")
			// And a store a live child holds (it is a second session's window).
			mok, _ := session_claim_main_store()
			h := sc_child(4000)
			time.sleep(1200 * time.Millisecond)
			a: App
			app_new_scratch(&a)
			n := session_adopt_orphans(&a)
			sc_chk(&bad, mok && n == 1 && sc_tabs_with(&a, "orphan under a live pid\n") == 1, fmt.tprintf("the dead store is adopted though its pid lives; the held one is not (%d adopted)", n))
			before := sc_windows(root)
			session_save(&a)
			sc_chk(&bad, before == 2 && sc_windows(root) == 1, fmt.tprintf("after the save only the live child's store is there (%d stores, then %d)", before, sc_windows(root)))
			app_destroy(&a)
			sc_wait(h)
			plat.main_lock_release()
		}

		fmt.println("-- S5: a second adopter at the worst moment: after the first lets go --")
		if root, ok := sc_root(&bad, "race"); ok {
			// session_adopt_orphans itself, with a second adopter (a child process,
			// so its own lock handle) run in the gap between the first one's
			// lock_drop and its removal of the store: the store must be empty by
			// then, or the second adopts the same tabs again.
			sc_orphan(root, "race", "race text\n")
			second: u32 = 999
			S5 :: struct {
				second: ^u32,
			}
			@(static) s5: S5
			s5.second = &second
			g_adopt_dropped_hook = proc(dir: string) {
				s5.second^ = sc_wait(plat.process_start_for_test(plat.exe_path(), {"storeclaimchild", "adopt"}))
			}
			a: App
			app_new_scratch(&a)
			n := session_adopt_orphans(&a)
			session_save(&a)
			g_adopt_dropped_hook = nil
			sc_chk(&bad, n == 1 && second == 0, fmt.tprintf("the first adopts it; the second, in the gap, finds nothing (%d, %d)", n, second))
			sc_chk(&bad, sc_tabs_with(&a, "race text\n") == 1, "...and the text is in one tab")
			app_destroy(&a)
		}

		fmt.println("-- S7: a window store whose lock cannot be taken --")
		if _, ok := sc_root(&bad, "nolock"); ok {
			for c in ([][2]int{{0, 31}, {2, 31}, {3, 32}, {9, 39}}) {
				v := sc_wait(plat.process_start_for_test(plat.exe_path(), {"storeclaimchild", "window", fmt.tprintf("%d", c[0])}))
				sc_chk(&bad, v == u32(c[1]), fmt.tprintf("%d failed tries: %s (verdict %d, want %d)", c[0], "no store at all, never one it does not hold" if c[1] == 39 else fmt.tprintf("the store under name %d, its lock held", c[1] - 30), v, c[1]))
			}
			sc_chk(&bad, strings.contains(#load("main.odin", string), "if !owns_store {notice_error(&app, NO_STORE_NOTE, .No_Store)}"), "...and a window with no store says so (main.odin)")
		}

		fmt.println("-- S6: the D8 note --")
		sc_chk(&bad, OTHER_SESSION_NOTE == "Newtpad is also open in another Windows session of your account. This window keeps its own tabs; they are not lost when you close it.", "the words are the owner's (D8)")
		return bad
	}
}
