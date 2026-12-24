#+build-project-name !product
// Layer: program -- `crashsavetest`:
// the crash filter saves the user's work in a broken process -- with our own
// log lock held, the sink's lock held, the process heap locked, the temp arena
// wrecked, on a worker thread, and with two threads faulting at once -- and
// the child never hangs.
//
// Every case runs the real fault in a CHILD (`crashtest <kind>`, the arm in
// test_modes.odin) through the real unhandled-exception filter, on its own
// scratch session directory (asserted not under %APPDATA%), with a hard
// timeout that FAILS the case rather than hanging the sweep. The child's error
// mode suppresses Windows' own crash box, and the filter is silent, so nothing
// reaches the screen.
package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import "base:intrinsics"
import "base:runtime"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	cs_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	// --- the child: `crashtest <kind>` -------------------------------------------

	CRASH_TEXT :: "crash-survivor: unsaved text\n"

	@(private = "file")
	cs_null_write :: proc "contextless" () {
		p := cast(^int)(uintptr(0))
		intrinsics.volatile_store(p, 42) // access violation -> the filter
	}

	// The kinds this file adds to `crashtest`. `app` is the child's bound App,
	// already holding the dirty CRASH_TEXT tab. Returns false for a kind it does
	// not know (test_modes.odin runs the old ones); for one it knows, it faults.
	crashtest_kind :: proc(kind: string, app: ^App) -> bool {
		switch kind {
		case "loglock":
			// The faulting thread holds the ring's lock: the old filter's first
			// log call waited for it forever (reproduced, spec).
			base.log_hold_lock_for_test()
			cs_null_write()
		case "diaglock":
			// The faulting thread holds the sink's lock, which diag_on_fatal took.
			diag_hold_lock_for_test()
			cs_null_write()
		case "tempbroken":
			// A fault while this thread's temp arena is wrecked (a crash inside its
			// reset): the save must not touch it. The old save allocated from it,
			// faulted again inside the filter, and died with nothing saved.
			ta := (^runtime.Default_Temp_Allocator)(context.temp_allocator.data)
			ta.arena.curr_block = (^runtime.Memory_Block)(uintptr(0x40))
			cs_null_write()
		case "heaplock":
			// Another thread holds the process heap for 15 s when this one faults
			// (spec: the old save waited on it). The journal needs no heap.
			locked: i32
			holder :: proc(t: ^thread.Thread) {
				g := (^i32)(t.data)
				plat.heap_lock_for_test()
				intrinsics.atomic_store(g, 1)
				time.sleep(15 * time.Second)
				plat.heap_unlock_for_test()
			}
			t := thread.create(holder)
			t.data = &locked
			thread.start(t)
			for intrinsics.atomic_load(&locked) == 0 {intrinsics.cpu_relax()}
			cs_null_write()
		case "heappulse":
			// Another thread holds the heap nearly all the time for 3 s: 20 ms held,
			// 0.1 ms free. The dump code gets through its first allocations, one per
			// gap, and then meets a held heap wherever it is. When it wrote the dump
			// of the live process, it had suspended the holder by then, and the child
			// never ended. `heaplock` met that only sometimes.
			locked: i32
			holder :: proc(t: ^thread.Thread) {
				t0 := time.tick_now()
				for time.tick_since(t0) < 3 * time.Second {
					plat.heap_lock_for_test()
					intrinsics.atomic_store((^i32)(t.data), 1)
					time.sleep(20 * time.Millisecond)
					plat.heap_unlock_for_test()
					gap := time.tick_now()
					for time.tick_since(gap) < 100 * time.Microsecond {intrinsics.cpu_relax()}
				}
			}
			t := thread.create(holder)
			t.data = &locked
			thread.start(t)
			for intrinsics.atomic_load(&locked) == 0 {intrinsics.cpu_relax()}
			cs_null_write()
		case "heapdead":
			// The heap is held for good, as by a main thread that the filter stopped
			// inside an allocation. No dump is possible; the time limit must end it.
			locked: i32
			holder :: proc(t: ^thread.Thread) {
				plat.heap_lock_for_test()
				intrinsics.atomic_store((^i32)(t.data), 1)
				for {time.sleep(time.Hour)}
			}
			t := thread.create(holder)
			t.data = &locked
			thread.start(t)
			for intrinsics.atomic_load(&locked) == 0 {intrinsics.cpu_relax()}
			cs_null_write()
		case "worker":
			// A worker faults while the main thread is editing a tab: the journal
			// must hold one exact state of it (the filter stops the main thread
			// first), or mark it unavailable -- never a torn mix.
			d := new(Document)
			d^ = doc_from_content(nil, "", .UTF8)
			d.modified = true
			app_add(app, d)
			fault :: proc(t: ^thread.Thread) {
				time.sleep(time.Duration(40 + uintptr(t.data) % 40) * time.Millisecond)
				cs_null_write()
			}
			t := thread.create(fault)
			t.data = rawptr(uintptr(plat.process_id()))
			thread.start(t)
			line: [32]u8
			for k := 0;; k += 1 {
				s := fmt.bprintf(line[:], "w%d\n", k)
				base.pt_insert(&d.pt, d.pt.length, transmute([]u8)s)
			}
		case "big":
			// 8 MB in thousands of pieces: the walk's order, byte for byte.
			cs_add_big(app, CS_BIG_SIZE, CS_BIG_PIECES)
			cs_null_write()
		case "filesrc":
			// A file-source tab with an unsaved edit: its text is not in memory,
			// so the journal cannot carry it and says so (the last autosave
			// stands; D4's partial note). Autosaved once, then edited again: the
			// adoption must still name that autosave.
			p := os.get_env("NEWTPAD_CS_FILESRC", context.temp_allocator)
			if app_open_path(app, p) {
				d := app.docs[len(app.docs) - 1]
				d.cursor, d.anchor = 0, 0
				doc_insert_text(d, transmute([]u8)string("EDIT "))
				session_save(app, false)
				d.cursor, d.anchor = 0, 0
				doc_insert_text(d, transmute([]u8)string("SECOND "))
			}
			cs_null_write()
		case "twofault":
			// A second, large tab, so the save takes long enough that a second
			// fault lands inside it; then two threads fault at once.
			cs_add_big(app, 6 << 20, 64)
			go: i32
			worker :: proc(t: ^thread.Thread) {
				g := (^i32)(t.data)
				for intrinsics.atomic_load(g) == 0 {intrinsics.cpu_relax()}
				cs_null_write()
			}
			t1 := thread.create(worker)
			t2 := thread.create(worker)
			t1.data, t2.data = &go, &go
			thread.start(t1)
			thread.start(t2)
			time.sleep(100 * time.Millisecond)
			intrinsics.atomic_store(&go, 1)
			time.sleep(30 * time.Second) // the faults end the process
		}
		return false
	}

	// A dirty tab of `size` bytes built from `pieces` inserts, deterministic, so
	// the parent can rebuild the same text and compare bytes.
	CS_BIG_SIZE :: 8 << 20
	CS_BIG_PIECES :: 4096

	// The document's own piece table gets the inserts, so the crash journal
	// walks a tree of `pieces` pieces.
	cs_add_big :: proc(app: ^App, size, pieces: int) -> ^Document {
		d := new(Document)
		d^ = doc_from_content(nil, "", .UTF8)
		cs_big_fill(&d.pt, size, pieces)
		d.modified = true
		app_add(app, d)
		return d
	}

	cs_big_fill :: proc(pt: ^base.Piece_Table, size, pieces: int) {
		chunk := size / pieces
		line: [64]u8
		seed: u32 = 12345
		for k in 0 ..< pieces {
			buf := make([]u8, chunk, context.temp_allocator)
			for i in 0 ..< chunk {buf[i] = u8('a' + (i + k) % 26)}
			s := fmt.bprintf(line[:], "\n#%d#\n", k)
			copy(buf, s)
			seed = seed * 1103515245 + 12345
			pos := int(seed >> 8) % (pt.length + 1)
			base.pt_insert(pt, pos, buf)
		}
	}

	// The bytes cs_add_big's document holds, built the same way (through a
	// piece table, so a walk-order bug in a writer shows as a byte difference).
	cs_big_text :: proc(size, pieces: int) -> []u8 {
		pt := base.pt_init(nil)
		defer base.pt_destroy(&pt)
		cs_big_fill(&pt, size, pieces)
		return base.pt_collect(&pt)
	}

	// --- the parent ---------------------------------------------------------------

	@(private = "file")
	cs_scratch: string
	@(private = "file")
	cs_seq: int

	// A fresh scratch store for one case, set as NEWTPAD_SESSION_DIR (which the
	// child inherits). Refused under %APPDATA%.
	cs_store :: proc(bad: ^int, name: string) -> (string, bool) {
		cs_seq += 1
		dir := fmt.aprintf("%s\\cs-%d-%s", cs_scratch, cs_seq, name)
		plat.dir_create(dir)
		appdata := strings.to_lower(os.get_env("APPDATA", context.temp_allocator), context.temp_allocator)
		if appdata != "" && strings.has_prefix(strings.to_lower(dir, context.temp_allocator), appdata) {
			cs_chk(bad, false, fmt.tprintf("store %q is under %%APPDATA%%: refusing", dir))
			return "", false
		}
		os.set_env("NEWTPAD_SESSION_DIR", dir)
		return dir, true
	}

	cs_disk :: proc(p: string) -> string {
		b, ok := plat.file_read_all(p, context.temp_allocator)
		return string(b) if ok else "<missing>"
	}

	// The crash files in `store`\crashes with this suffix.
	cs_crash_files :: proc(store, suffix: string) -> [dynamic]string {
		out := make([dynamic]string, 0, 4, context.temp_allocator)
		names, _ := plat.dir_entries(fmt.tprintf("%s\\crashes", store), context.temp_allocator)
		for n in names {if strings.has_suffix(n, suffix) {append(&out, fmt.tprintf("%s\\crashes\\%s", store, n))}}
		return out
	}

	// Run `crashtest kind` in `store`; its exit code, whether it exited inside
	// `ms`, and how long it took.
	cs_run_child :: proc(kind: string, ms: u32) -> (code: u32, exited: bool, took_ms: f64) {
		t0 := time.tick_now()
		h := plat.process_start_for_test(plat.exe_path(), {"crashtest", kind})
		code, exited = plat.process_wait_code_for_test(h, ms)
		return code, exited, time.duration_milliseconds(time.tick_since(t0))
	}

	// A crash code: the access violation, or the trap an optimized build turns
	// a null store into -- never 0, never the killed code.
	cs_is_crash_code :: proc(code: u32) -> bool {
		return code == 0xC0000005 || code == 0xC000001D || code == 0x80000003 || code == 0xC000008C
	}

	// What is wrong with the minidump at `path`, "" when it is useful: it must name
	// the fault, and hold the faulting thread with its registers and the stack they
	// point into, the exe's module, and more than one thread.
	cs_dump_fault :: proc(path: string) -> string {
		b, ok := plat.file_read_all(path, context.temp_allocator)
		if !ok {return "no file"}
		u32_at :: proc(b: []u8, at: int) -> int {
			if at < 0 || at + 4 > len(b) {return 0}
			return int(b[at]) | int(b[at + 1]) << 8 | int(b[at + 2]) << 16 | int(b[at + 3]) << 24
		}
		u64_at :: proc(b: []u8, at: int) -> u64 {return u64(u32_at(b, at)) | u64(u32_at(b, at + 4)) << 32}
		if len(b) < 32 || string(b[:4]) != "MDMP" {return fmt.tprintf("not a minidump (%d bytes)", len(b))}
		threads, modules, exc := 0, 0, 0
		dir := u32_at(b, 12)
		for i in 0 ..< u32_at(b, 8) {
			at := u32_at(b, dir + i * 12 + 8)
			switch u32_at(b, dir + i * 12) {
			case 3:
				threads = at
			case 4:
				modules = at
			case 6:
				exc = at
			}
		}
		if exc == 0 {return "no exception stream"}
		if threads == 0 {return "no thread list"}
		if modules == 0 {return "no module list"}
		tid, code, addr := u32_at(b, exc), u32(u32_at(b, exc + 8)), u64_at(b, exc + 24)
		if !cs_is_crash_code(code) {return fmt.tprintf("exception code 0x%x", code)}
		rsp := u64_at(b, u32_at(b, exc + 164) + 0x98) // CONTEXT.Rsp
		rip := u64_at(b, u32_at(b, exc + 164) + 0xF8)
		if rip != addr {return fmt.tprintf("rip 0x%x is not the fault address 0x%x", rip, addr)}
		if u32_at(b, threads) < 2 {return "fewer than two threads"}
		stack := false
		for i in 0 ..< u32_at(b, threads) {
			t := threads + 4 + i * 48
			if u32_at(b, t) != tid {continue}
			start, size, rva := u64_at(b, t + 24), u32_at(b, t + 32), u32_at(b, t + 36)
			stack = rsp >= start && rsp < start + u64(size) && rva > 0 && rva + size <= len(b)
		}
		if !stack {return "the faulting thread's stack is not there"}
		for i in 0 ..< u32_at(b, modules) {
			m := modules + 4 + i * 108
			if addr >= u64_at(b, m) && addr < u64_at(b, m) + u64(u32_at(b, m + 8)) {return ""}
		}
		return "no module holds the fault address"
	}

	// The one dump in `store`, judged.
	cs_store_dump_fault :: proc(store: string) -> string {
		d := cs_crash_files(store, ".dmp")
		return cs_dump_fault(d[0]) if len(d) == 1 else fmt.tprintf("%d dumps", len(d))
	}

	// The crash journal the child left is whole (the filter wrote it to the end).
	cs_journal_whole :: proc(store: string) -> bool {
		b, ok := plat.file_read_all(fmt.tprintf("%s\\%s", store, EMERG_FILE), context.temp_allocator)
		if !ok {return false}
		_, jok := emergency_parse(b)
		return jok
	}

	// Adopt the store's journal the way the next start does (once; a second
	// call finds nothing to do), then every backup's bytes by number.
	cs_adopt :: proc(store: string) -> (r: Emerg_Adopt, backups: map[int]string) {
		r, _ = emergency_adopt(store)
		backups = make(map[int]string, 8, context.temp_allocator)
		names, _ := plat.dir_entries(fmt.tprintf("%s\\backups", store), context.temp_allocator)
		for n in names {
			if !strings.has_prefix(n, "backup-") {continue}
			v, ok := strconv.parse_int(n[len("backup-"):])
			if ok {backups[v] = cs_disk(fmt.tprintf("%s\\backups\\%s", store, n))}
		}
		return
	}

	// The work the child's dirty CRASH_TEXT tab held, found after the crash:
	// in the journal, adopted into a backup.
	cs_text_saved :: proc(store: string) -> string {
		_, bk := cs_adopt(store)
		for _, t in bk {if t == CRASH_TEXT {return t}}
		return bk[0] if 0 in bk else "<missing>"
	}

	// A child that holds one of our locks at the fault: it exits in bounded time
	// and the work is saved.
	@(private = "file")
	cs_lock_case :: proc(bad: ^int, kind: string) {
		store, ok := cs_store(bad, kind)
		if !ok {return}
		code, exited, took := cs_run_child(kind, 25_000)
		cs_chk(bad, exited && took < 5000, fmt.tprintf("%s: the child exited within 5 s (exited %v after %.0f ms, code 0x%x)", kind, exited, took, code))
		cs_chk(bad, cs_is_crash_code(code), fmt.tprintf("%s: it died of the fault (0x%x)", kind, code))
		cs_chk(bad, cs_journal_whole(store), fmt.tprintf("%s: the crash journal is complete", kind))
		got := cs_text_saved(store)
		cs_chk(bad, got == CRASH_TEXT, fmt.tprintf("%s: the dirty tab's text was saved (%q)", kind, got))
		cs_chk(bad, len(cs_crash_files(store, ".txt")) == 1, fmt.tprintf("%s: one report was written (%d)", kind, len(cs_crash_files(store, ".txt"))))
		fault := cs_store_dump_fault(store)
		cs_chk(bad, fault == "", fmt.tprintf("%s: the dump holds the fault, its stack, the threads and the modules (%q)", kind, fault))
	}

	// The report of a panic or an assert names what it said.
	@(private = "file")
	cs_assert_case :: proc(bad: ^int, kind, want: string) {
		store, ok := cs_store(bad, kind)
		if !ok {return}
		code, exited, took := cs_run_child(kind, 25_000)
		cs_chk(bad, exited && took < 5000 && cs_is_crash_code(code), fmt.tprintf("%s: the child died of the trap within 5 s (exited %v, %.0f ms, 0x%x)", kind, exited, took, code))
		reps := cs_crash_files(store, ".txt")
		rep := cs_disk(reps[0]) if len(reps) == 1 else ""
		if want != "" {
			cs_chk(bad, strings.contains(rep, fmt.tprintf("assertion: %s", want)), fmt.tprintf("%s: the report's header carries %q", kind, want))
		} else {
			cs_chk(bad, strings.contains(rep, "exception: ARRAY_BOUNDS_EXCEEDED (0xc000008c)"), fmt.tprintf("%s: the report names the bounds trap (CRASH-10)", kind))
		}
		cs_chk(bad, cs_text_saved(store) == CRASH_TEXT, fmt.tprintf("%s: the dirty tab's text was saved", kind))
	}

	// The filter's own text, and what its save path may not contain.
	@(private = "file")
	CS_BANNED := [?]string{"fmt.", "strings.", "make(", "new(", "context.temp_allocator", "utf8_to_wstring", "base.log_", "mutex_lock", "CreateFileW", "wide_path"}

	// The body of `name :: proc` in `src`, comments removed.
	cs_proc_body :: proc(src, name: string) -> string {
		at := strings.index(src, fmt.tprintf("\n%s :: proc", name))
		if at < 0 {return ""}
		rest := src[at + 1:]
		end := strings.index(rest, "\n}")
		if end < 0 {return ""}
		body := rest[:end + 2]
		sb := strings.builder_make(context.temp_allocator)
		for line in strings.split_lines_iterator(&body) {
			l := line
			if i := strings.index(l, "//"); i >= 0 {l = l[:i]}
			strings.write_string(&sb, l)
			strings.write_byte(&sb, '\n')
		}
		return strings.to_string(sb)
	}

	@(private = "file")
	CRASH_SRC := #load("../platform/crash.odin", string)
	@(private = "file")
	EMERG_SRC := #load("emergency.odin", string)
	@(private = "file")
	DIAG_SRC := #load("diag.odin", string)
	@(private = "file")
	SESSION_SRC := #load("session.odin", string)

	@(private = "file")
	cs_guard :: proc(bad: ^int, file, src: string, procs: []string) {
		for p in procs {
			body := cs_proc_body(src, p)
			if body == "" {
				cs_chk(bad, false, fmt.tprintf("source guard: %s has a procedure %s", file, p))
				continue
			}
			hit := ""
			for b in CS_BANNED {
				if strings.contains(body, b) {hit = b;break}
			}
			cs_chk(bad, hit == "", fmt.tprintf("source guard: %s in %s uses none of the heap, fmt, the log or a path (%q)", p, file, hit))
		}
	}

	// "w0\nw1\n...w<n-1>\n" for some n >= 0: one state the main thread's
	// loop passed through.
	cs_worker_exact :: proc(t: string) -> bool {
		rest := t
		k := 0
		buf: [32]u8
		for len(rest) > 0 {
			want := fmt.bprintf(buf[:], "w%d\n", k)
			if !strings.has_prefix(rest, want) {return false}
			rest = rest[len(want):]
			k += 1
		}
		return true
	}

	crash_save_test :: proc() -> int {
		bad := 0
		tmp := os.get_env("TEMP", context.temp_allocator)
		cs_scratch = fmt.aprintf("%s\\newtpad-crashsave-%d", tmp, plat.process_id())
		plat.dir_create(cs_scratch)
		defer os.remove_all(cs_scratch)
		saved_env := os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator)
		defer os.set_env("NEWTPAD_SESSION_DIR", saved_env)

		fmt.println("-- C2: the filter does not wait on our own locks --")
		cs_lock_case(&bad, "loglock")
		cs_lock_case(&bad, "diaglock")
		cs_lock_case(&bad, "null")

		fmt.println("-- a crashed process always ends --")
		{
			// Side by side: `heapdead` takes the helper's whole 20 s.
			Case :: struct {
				kind:  string,
				ms:    u32, // it must be gone by then
				dump:  bool, // and leave a useful dump
				store: string,
				h:     rawptr,
				t0:    time.Tick,
			}
			cases := [?]Case{{kind = "heappulse", ms = 30_000, dump = true}, {kind = "heapdead", ms = 30_000}}
			for &c in cases {
				ok: bool
				c.store, ok = cs_store(&bad, c.kind)
				if !ok {continue}
				c.t0 = time.tick_now()
				c.h = plat.process_start_for_test(plat.exe_path(), {"crashtest", c.kind})
			}
			for c in cases {
				if c.h == nil {cs_chk(&bad, false, fmt.tprintf("%s: the child started", c.kind));continue}
				code, exited := plat.process_wait_code_for_test(c.h, c.ms)
				took := time.duration_milliseconds(time.tick_since(c.t0))
				cs_chk(&bad, exited && cs_is_crash_code(code), fmt.tprintf("%s: the child ended by itself (exited %v, seen after %.0f ms, 0x%x)", c.kind, exited, took, code))
				cs_chk(&bad, cs_text_saved(c.store) == CRASH_TEXT, fmt.tprintf("%s: the dirty tab's text was saved", c.kind))
				reps := cs_crash_files(c.store, ".txt")
				rep := cs_disk(reps[0]) if len(reps) == 1 else ""
				if c.dump {
					fault := cs_store_dump_fault(c.store)
					cs_chk(&bad, fault == "" && strings.contains(rep, "\ndump:      written\n"), fmt.tprintf("%s: the dump holds the fault, its stack, the threads and the modules (%q)", c.kind, fault))
				} else {
					// Opening the report needs the heap now and then: it may be missing.
					cs_chk(&bad, rep == "" || strings.contains(rep, "\ndump:      not finished\n"), fmt.tprintf("%s: a report, if there is one, says that the dump is not finished (%d)", c.kind, len(reps)))
				}
			}
		}

		fmt.println("-- CRASH-08: two threads fault at once --")
		{
			store, ok := cs_store(&bad, "twofault")
			if ok {
				code, exited, took := cs_run_child("twofault", 25_000)
				cs_chk(&bad, exited && cs_is_crash_code(code), fmt.tprintf("twofault: the child died of the first fault (exited %v, %.0f ms, 0x%x)", exited, took, code))
				n := len(cs_crash_files(store, ".txt"))
				got := cs_text_saved(store)
				cs_chk(&bad, n == 1 && got == CRASH_TEXT, fmt.tprintf("twofault: one complete save and one report (reports %d, text %q)", n, got if len(got) < 60 else got[:60]))
			}
		}

		fmt.println("-- C2: the journal needs no heap, no temp arena, no main thread --")
		cs_lock_case(&bad, "tempbroken")
		{
			store, ok := cs_store(&bad, "heaplock")
			if ok {
				t0 := time.tick_now()
				h := plat.process_start_for_test(plat.exe_path(), {"crashtest", "heaplock"})
				whole_ms := -1.0
				for time.duration_milliseconds(time.tick_since(t0)) < 3000 {
					if cs_journal_whole(store) {whole_ms = time.duration_milliseconds(time.tick_since(t0));break}
					time.sleep(20 * time.Millisecond)
				}
				code, exited := plat.process_wait_code_for_test(h, 30_000)
				took := time.duration_milliseconds(time.tick_since(t0))
				cs_chk(&bad, whole_ms >= 0, fmt.tprintf("heaplock: the journal was complete within 3 s of the start while the heap stayed locked 15 s (%.0f ms)", whole_ms))
				cs_chk(&bad, exited && cs_is_crash_code(code), fmt.tprintf("heaplock: the child ended in bounded time (exited %v, %.0f ms, 0x%x)", exited, took, code))
				got := cs_text_saved(store)
				cs_chk(&bad, got == CRASH_TEXT, fmt.tprintf("heaplock: the dirty tab's text was recovered (%q)", got))
			}
		}
		{
			// 20 runs; the fault lands at a random point of the main thread's
			// edits. A torn state is a FAIL; an "unavailable" is allowed but rare.
			runs, valid, torn, lost := 20, 0, 0, 0
			for i in 0 ..< runs {
				store, ok := cs_store(&bad, fmt.tprintf("worker%d", i))
				if !ok {break}
				code, exited, _ := cs_run_child("worker", 25_000)
				if !exited || !cs_is_crash_code(code) {
					cs_chk(&bad, false, fmt.tprintf("worker run %d: the child died of the fault (exited %v, 0x%x)", i, exited, code))
					continue
				}
				r, bk := cs_adopt(store)
				has_crash := false
				wtext := ""
				for _, t in bk {
					if t == CRASH_TEXT {has_crash = true} else {wtext = t}
				}
				if !has_crash {lost += 1}
				if r.unavailable > 0 {continue}
				if !cs_worker_exact(wtext) {torn += 1} else if wtext != "" {valid += 1} // an empty text is exact but proves nothing
			}
			cs_chk(&bad, torn == 0 && lost == 0, fmt.tprintf("worker: no run left a torn text or lost the other tab (torn %d, lost %d)", torn, lost))
			cs_chk(&bad, valid >= 16, fmt.tprintf("worker: at least 16 of %d runs carried an exact state of the edited tab (%d)", runs, valid))
		}
		{
			store, ok := cs_store(&bad, "big")
			if ok {
				code, exited, took := cs_run_child("big", 25_000)
				cs_chk(&bad, exited && cs_is_crash_code(code), fmt.tprintf("big: the child died of the fault (exited %v, %.0f ms, 0x%x)", exited, took, code))
				_, bk := cs_adopt(store)
				want := string(cs_big_text(CS_BIG_SIZE, CS_BIG_PIECES))
				found, crash := false, false
				for _, t in bk {
					if t == want {found = true}
					if t == CRASH_TEXT {crash = true}
				}
				cs_chk(&bad, found && crash, fmt.tprintf("big: 8 MB in %d pieces came back byte for byte, with the other tab (%v, %v)", CS_BIG_PIECES, found, crash))
			}
		}
		{
			store, ok := cs_store(&bad, "filesrc")
			if ok {
				fp := fmt.tprintf("%s\\large-source.txt", cs_scratch)
				line := "0123456789 a large file line, for the file source path of the buffer\n"
				body := make([dynamic]u8, 0, plat.FILE_SOURCE_THRESHOLD + 4096, context.temp_allocator)
				for len(body) < plat.FILE_SOURCE_THRESHOLD + 1024 {append(&body, ..transmute([]u8)line)}
				plat.file_write_atomic(fp, body[:])
				os.set_env("NEWTPAD_CS_FILESRC", fp)
				code, exited, took := cs_run_child("filesrc", 25_000)
				os.unset_env("NEWTPAD_CS_FILESRC")
				cs_chk(&bad, exited && cs_is_crash_code(code), fmt.tprintf("filesrc: the child died of the fault (exited %v, %.0f ms, 0x%x)", exited, took, code))
				r, bk := cs_adopt(store)
				crash := false
				for _, t in bk {if t == CRASH_TEXT {crash = true}}
				note := emergency_note(r)
				cs_chk(&bad, crash && r.unavailable == 1, fmt.tprintf("filesrc: the in-memory tab came back; the file-source tab is named unavailable (%v, %d)", crash, r.unavailable))
				cs_chk(&bad, strings.contains(note, "except the newest changes in large-source.txt"), fmt.tprintf("filesrc: the note says what was not recovered: %q", note))
				// The claim itself: the last autosave stays named, so the next
				// start brings the tab back as that text, dirty.
				b: App
				app_new_scratch(&b)
				session_start_restore(&b, true)
				got := "<no tab>"
				dirty := false
				for d in b.docs {
					if d != nil && d.path == fp {
						t := string(base.pt_collect(&d.pt, context.temp_allocator))
						got = "EDIT + the file" if t == fmt.tprintf("EDIT %s", string(body[:])) else fmt.tprintf("%d bytes, %q...", len(t), t[:min(len(t), 16)])
						dirty = d.modified
					}
				}
				app_destroy(&b)
				cs_chk(&bad, got == "EDIT + the file" && dirty, fmt.tprintf("filesrc: the tab comes back as its last autosave, unsaved (%s, modified %v)", got, dirty))
			}
		}

		fmt.println("-- the report of a panic or an assert says what it said --")
		cs_assert_case(&bad, "panic", "panic: crashtest forced panic")
		cs_assert_case(&bad, "assert", "runtime assertion: crashtest forced assert")
		// A bounds check does not go through the assertion hook: Odin's runtime
		// prints it to stderr and traps (base:runtime bounds_check_error). The
		// report names the trap (ARRAY_BOUNDS_EXCEEDED, CRASH-10); the text is in
		// the console, not the report.
		cs_assert_case(&bad, "oob", "")

		fmt.println("-- CRASH-10 --")
		{
			cs_chk(&bad, plat.exception_name(0xC000008C) == "ARRAY_BOUNDS_EXCEEDED", fmt.tprintf("exception_name(0xC000008C) = %s", plat.exception_name(0xC000008C)))
			cs_chk(&bad, plat.exception_name(0xC0000409) == "STACK_BUFFER_OVERRUN" && plat.exception_name(0xC000008E) == "FLT_DIVIDE_BY_ZERO" && plat.exception_name(0xC0000090) == "FLT_INVALID_OPERATION" && plat.exception_name(0xC06D007E) == "DELAYLOAD_MODULE_NOT_FOUND", "the float, overrun and delay-load codes are named")
			store, ok := cs_store(&bad, "names")
			if ok {
				dir := fmt.tprintf("%s\\crashes", store)
				plat.dir_create(dir)
				plat.crash_install(dir, NEWTPAD_VERSION, nil)
				a, aok := plat.crash_open_pair_for_test()
				b, bok := plat.crash_open_pair_for_test()
				a = strings.clone(a, context.temp_allocator)
				reps := cs_crash_files(store, ".txt")
				dmps := cs_crash_files(store, ".dmp")
				cs_chk(&bad, aok && bok && a != b && len(reps) == 2 && len(dmps) == 2, fmt.tprintf("two reports in one second get two names: %q, %q (files %d + %d)", a, b, len(reps), len(dmps)))
				stem := a[strings.last_index_byte(a, '\\') + 1:]
				ok_shape := len(stem) > 23 && strings.has_prefix(stem, "crash-") && stem[14] == '-' && strings.contains(stem, fmt.tprintf("-%d", plat.process_id()))
				cs_chk(&bad, ok_shape, fmt.tprintf("named crash-YYYYMMDD-HHMMSS-<pid> (%q)", stem))
			}
		}

		fmt.println("-- the source guard --")
		cs_guard(&bad, "crash.odin", CRASH_SRC, {"crash_filter", "crash_report_and_tell", "crash_save_fault", "crash_silent", "crash_helper_has_window", "crash_note", "crash_note_int"})
		cs_guard(&bad, "emergency.odin", EMERG_SRC, {"emergency_write", "emerg_keeps", "emerg_record", "emerg_walk", "emerg_put", "emerg_put_val", "emerg_flush", "fnv1a"})
		cs_guard(&bad, "diag.odin", DIAG_SRC, {"diag_on_fatal"})
		cs_guard(&bad, "session.odin", SESSION_SRC, {"session_store_base"})
		return bad
	}
}
