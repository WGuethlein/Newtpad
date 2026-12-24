#+build-project-name !product
// Layer: program -- `newtpad crashboxtest`: what the crash message says about the
// user's work, against what the crash really saved.
//
// Every case is a real fault in a CHILD (this mode again, with
// NEWTPAD_CRASHBOX_KIND set) through the real filter, on its own scratch store.
// The box never shows in a test: its text goes to a file (platform/crash.odin,
// crash_box_dump) and the parent compares it with the journal the child left.
package main

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import "core:unicode/utf16"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	CB_ENV :: "NEWTPAD_CRASHBOX_KIND"
	@(private = "file")
	CB_FILE :: "NEWTPAD_CRASHBOX_FILE"

	@(private = "file")
	cb_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	// --- the child --------------------------------------------------------------

	@(private = "file")
	cb_tab :: proc(app: ^App, path, text: string, modified: bool) -> ^Document {
		d := new(Document)
		d^ = doc_from_content(transmute([]u8)strings.clone(text), strings.clone(path) if path != "" else "", .UTF8)
		d.modified = modified
		app_add(app, d)
		return d
	}

	@(private = "file")
	cb_child :: proc(kind: string) {
		plat.crash_set_silent(true)
		plat.crash_no_error_box_for_test()
		plat.crash_box_dump_for_test(true)
		diag_init()
		context = diag_context()
		app := new(App)
		app.settings = settings_default()
		owns := true
		if strings.has_prefix(kind, "tornoff") {session_use_window_store()}
		switch kind {
		case "all":
			cb_tab(app, `C:\work\notes.txt`, "changed\n", true)
			cb_tab(app, "", "typed\n", true)
			cb_tab(app, `C:\work\clean.txt`, "as on disk\n", false)
		case "tornoff":
			// A window torn off the main one: a store of its own, which only a start
			// with no Newtpad window open brings back.
			cb_tab(app, `C:\work\notes.txt`, "changed\n", true)
		case "tornoffbig":
			cb_tab(app, `C:\work\notes.txt`, "changed\n", true)
			d := new(Document)
			d^ = doc_from_content(make([]u8, BACKUP_MAX + 1), strings.clone(`C:\logs\huge.log`), .UTF8)
			d.modified = true
			app_add(app, d)
		case "tornoffsaved", "tornoffsavedtwo":
			cb_tab(app, `C:\work\notes.txt`, "changed\n", true)
			if kind == "tornoffsavedtwo" {cb_tab(app, `C:\work\two.txt`, "changed\n", true)}
			session_save(app, false)
		case "damagedpath", "damagedlength", "damagedpathstore":
			// The crash damaged the memory that says a tab's name. With a store, the
			// save itself trips over it.
			owns = kind == "damagedpathstore"
			cb_tab(app, `C:\work\notes.txt`, "changed\n", true)
			d := cb_tab(app, `C:\work\second.txt`, "changed\n", true)
			raw := transmute(runtime.Raw_String)d.path
			if kind != "damagedlength" {raw.data = ([^]u8)(uintptr(0x10))}
			raw.len = 40 if kind != "damagedlength" else 1 << 40
			if kind != "damagedpathstore" {d.path = transmute(string)raw}
		case "damagedtab":
			owns = false
			cb_tab(app, `C:\work\notes.txt`, "changed\n", true)
			app.docs[0] = (^Document)(uintptr(0x10))
		case "damagedlist", "damagedcount":
			owns = false
			cb_tab(app, `C:\work\notes.txt`, "changed\n", true)
			raw := (^runtime.Raw_Dynamic_Array)(&app.docs)
			if kind == "damagedlist" {raw.data = rawptr(uintptr(0x10))} else {raw.len = 1 << 40}
		case "helperfault", "journalunread":
			cb_tab(app, `C:\work\notes.txt`, "changed\n", true)
		case "clean":
			cb_tab(app, `C:\work\clean.txt`, "as on disk\n", false)
		case "norestore":
			app.settings.restore_session = false
			cb_tab(app, "", "typed\n", true)
		case "big":
			cb_tab(app, `C:\work\notes.txt`, "changed\n", true)
			d := new(Document)
			d^ = doc_from_content(make([]u8, BACKUP_MAX + 1), strings.clone(`C:\logs\größe 日本.log`), .UTF8)
			d.modified = true
			app_add(app, d)
		case "filesrc", "filesrcsaved":
			// A tab read from the disk in blocks: its text is not all in memory, so
			// the crash save cannot hold it.
			p := os.get_env(CB_FILE, context.temp_allocator)
			if app_open_path(app, p) {
				d := app.docs[len(app.docs) - 1]
				d.cursor, d.anchor = 0, 0
				doc_insert_text(d, transmute([]u8)string("EDIT "))
				if kind == "filesrcsaved" {
					session_save(app, false)
					d.cursor, d.anchor = 0, 0
					doc_insert_text(d, transmute([]u8)string("SECOND "))
				}
			}
		case "nostore":
			owns = false
			cb_tab(app, `C:\work\notes.txt`, "changed\n", true)
			cb_tab(app, "", "typed\n", true)
			cb_tab(app, `C:\work\clean.txt`, "as on disk\n", false)
			cb_tab(app, "", "", true) // typed into and emptied again: nothing to lose
		case "nostoreclean":
			owns = false
			cb_tab(app, `C:\work\clean.txt`, "as on disk\n", false)
		case "many":
			owns = false
			for i in 1 ..= 8 {cb_tab(app, fmt.tprintf(`C:\work\file-%d.txt`, i), "changed\n", true)}
			cb_tab(app, strings.concatenate({`C:\work\`, strings.repeat("x", 200, context.temp_allocator), ".txt"}, context.temp_allocator), "changed\n", true)
		case "journalfailed", "journalfailedsaved":
			cb_tab(app, `C:\work\notes.txt`, "changed\n", true)
			if kind == "journalfailedsaved" {session_save(app, false)}
		}
		if kind != "starting" {diag_bind_app(app, owns, false)}
		if kind == "damagedpathstore" {app.docs[1].path = transmute(string)runtime.Raw_String{([^]u8)(uintptr(0x10)), 40}}
		// The journal's handle is gone: what a disk that says no looks like to the
		// save (emergency_write answers false).
		if strings.has_prefix(kind, "journalfailed") || strings.has_prefix(kind, "tornoffsaved") {emergency_close()}
		// Written, and then it cannot be read back.
		if kind == "journalunread" {plat.crash_journal_path(fmt.tprintf("%s\\no-such-file", os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator)))}
		if kind == "helperfault" {
			plat.crash_on_work_for_test(proc(w: ^plat.Crash_Work) {
				q := cast(^int)(uintptr(8))
				intrinsics.volatile_store(q, 42)
			})
		}
		p := cast(^int)(uintptr(0))
		intrinsics.volatile_store(p, 42)
	}

	// --- the parent --------------------------------------------------------------

	@(private = "file")
	Cb_Run :: struct {
		box:   string, // the second paragraph: what it says about the work
		whole: bool, // the journal is complete
		dir:   string,
		ms:    f64, // how long the child lived
		again: bool, // the helper faulted, and gave the message in a second try
	}

	@(private = "file")
	cb_run :: proc(bad: ^int, scratch, kind: string) -> (r: Cb_Run) {
		r.dir = fmt.tprintf("%s\\cb-%s", scratch, kind)
		plat.dir_create(r.dir)
		os.set_env("NEWTPAD_SESSION_DIR", r.dir)
		os.set_env(CB_ENV, kind)
		t0 := time.tick_now()
		h := plat.process_start_for_test(plat.exe_path(), {"crashboxtest"})
		code, exited := plat.process_wait_code_for_test(h, 40_000)
		r.ms = time.duration_milliseconds(time.tick_since(t0))
		os.unset_env(CB_ENV)
		os.set_env("NEWTPAD_SESSION_DIR", scratch)
		b, ok := plat.file_read_all(fmt.tprintf("%s\\crashes\\box.txt", r.dir), context.temp_allocator)
		if !exited || !cs_is_crash_code(code) || !ok {
			cb_chk(bad, false, fmt.tprintf("%s: the child died of the fault and left the box's text (exited %v, 0x%x, text %v, %.0f ms)", kind, exited, code, ok, r.ms))
			return
		}
		u := make([]u16, len(b) / 2, context.temp_allocator)
		for i in 0 ..< len(u) {u[i] = u16(b[2 * i]) | u16(b[2 * i + 1]) << 8}
		if len(u) > 0 && u[len(u) - 1] == 0xFFFF {
			r.again = true
			u = u[:len(u) - 1]
		}
		out := make([]u8, len(u) * 3 + 1, context.temp_allocator)
		text := string(out[:utf16.decode_to_utf8(out, u)])
		// The work's paragraph lies between the first line and the report's.
		a := strings.index(text, "\n\n")
		z := strings.index(text, "\n\nA crash report was written to:")
		cb_chk(bad, a > 0 && z > a, fmt.tprintf("%s: the box has its three parts", kind))
		if a > 0 && z > a {r.box = text[a + 2:z]}
		r.whole = cs_journal_whole(r.dir)
		return
	}

	@(private = "file")
	CB_ALL :: "Your open tabs and your unsaved changes were saved. They come back the next time you start Newtpad."

	@(private = "file")
	CB_UNKNOWN :: "Newtpad could not check which of your unsaved changes were saved. What was saved comes back the next time you start Newtpad."
	@(private = "file")
	CB_LATER :: "when you close every Newtpad window and start Newtpad again."

	@(private = "file")
	cb_cases :: proc(bad: ^int, scratch: string) {
		line := "0123456789 a large file line, for the file source path of the buffer\n"
		body := make([dynamic]u8, 0, plat.FILE_SOURCE_THRESHOLD + 4096, context.temp_allocator)
		for len(body) < plat.FILE_SOURCE_THRESHOLD + 1024 {append(&body, ..transmute([]u8)line)}
		fp := fmt.tprintf("%s\\server.log", scratch)
		plat.file_write_atomic(fp, body[:])
		os.set_env(CB_FILE, fp)
		defer os.unset_env(CB_FILE)

		Row :: struct {
			kind:  string,
			whole: bool, // the journal the child leaves is complete
			want:  string, // the whole paragraph
		}
		rows := []Row {
			{"all", true, CB_ALL},
			{"clean", true, CB_ALL},
			{"norestore", true, "Your unsaved changes were saved. They come back the next time you start Newtpad."},
			{"big", true, "Your open tabs and your unsaved changes were saved, except the changes in:\n    größe 日本.log (too large to save this way)\nThe rest comes back the next time you start Newtpad."},
			{"filesrc", true, "Your open tabs and your unsaved changes were saved, except the changes in:\n    server.log\nThe rest comes back the next time you start Newtpad."},
			{"filesrcsaved", true, "Your open tabs and your unsaved changes were saved, except the changes in:\n    server.log (its last automatic backup is kept)\nThe rest comes back the next time you start Newtpad."},
			{"nostore", false, "Newtpad could not save the changes in:\n    notes.txt\n    an untitled tab"},
			{"nostoreclean", false, "No tab had unsaved changes."},
			{"many", false, "Newtpad could not save the changes in:\n    file-1.txt\n    file-2.txt\n    file-3.txt\n    file-4.txt\n    file-5.txt\n    and 4 more tabs"},
			{"journalfailed", false, "Newtpad could not save the changes in:\n    notes.txt"},
			{"journalfailedsaved", false, "Newtpad could not save the changes in:\n    notes.txt (its last automatic backup is kept)\nThe automatic backup comes back the next time you start Newtpad."},
			{"starting", false, "Newtpad was still starting, so there were no changes to save."},
			// A window torn off the main one.
			{"tornoff", false, "Your open tabs and your unsaved changes were saved. They come back " + CB_LATER},
			{"tornoffbig", false, "Your open tabs and your unsaved changes were saved, except the changes in:\n    huge.log (too large to save this way)\nThe rest comes back " + CB_LATER},
			{"tornoffsaved", false, "Newtpad could not save the changes in:\n    notes.txt (its last automatic backup is kept)\nThe automatic backup comes back " + CB_LATER},
			{"tornoffsavedtwo", false, "Newtpad could not save the changes in:\n    notes.txt (its last automatic backup is kept)\n    two.txt (its last automatic backup is kept)\nThe automatic backups come back " + CB_LATER},
			// The save worked, and what it wrote cannot be read back: say so, never "all".
			{"journalunread", true, CB_UNKNOWN},
			// The crash damaged the tabs themselves, and no journal says what they are.
			{"damagedpath", false, CB_UNKNOWN},
			{"damagedlength", false, CB_UNKNOWN},
			{"damagedpathstore", false, CB_UNKNOWN},
			{"damagedtab", false, CB_UNKNOWN},
			{"damagedlist", false, CB_UNKNOWN},
			{"damagedcount", false, CB_UNKNOWN},
			// Anything else that goes wrong while the message is made.
			{"helperfault", true, CB_UNKNOWN},
		}
		for row in rows {
			r := cb_run(bad, scratch, row.kind)
			cb_chk(bad, r.whole == row.whole, fmt.tprintf("%s: the journal is complete: %v", row.kind, r.whole))
			cb_chk(bad, r.box == row.want, fmt.tprintf("%s: the box says %q", row.kind, r.box))
			if r.box != row.want {fmt.printfln("       want %q", row.want)}
			// A person waits for this message, and the crash waits 20 s for a helper
			// that hangs.
			// Damaged tabs are read without a fault; the second try is for the rest.
			cb_chk(bad, r.again == (row.kind == "helperfault"), fmt.tprintf("%s: the message took a second try: %v", row.kind, r.again))
			cb_chk(bad, r.ms < 8000, fmt.tprintf("%s: the message was there after %.0f ms", row.kind, r.ms))
			os.remove_all(r.dir)
		}
	}

	// The procedures that make the text run in a crashed process: no heap, no
	// fmt, no log, no lock (the rule the filter's own procedures are held to).
	@(private = "file")
	cb_guard :: proc(bad: ^int) {
		fmt.println("-- the source: nothing on the way to the box needs the heap --")
		BANNED := [?]string{"fmt.", "strings.", "filepath.", "make(", "new(", "append(", "delete(", "context.temp_allocator", "utf8_to_wstring", "base.log_", "mutex_lock", "wide_path", "file_read_all", "session_dir("}
		G :: struct {
			file, src: string,
			procs:     []string,
		}
		CRASH := #load("../platform/crash.odin", string)
		DIAG := #load("diag.odin", string)
		for g in ([]G{{"crash.odin", CRASH, {"crash_box_text", "crash_box_work", "crash_work_text", "crash_lost_add", "mem_peek", "wbuf_utf8", "crash_journal_open", "crash_journal_read", "crash_journal_size"}}, {"diag.odin", DIAG, {"diag_on_fatal", "diag_crash_work", "diag_work_from_journal", "diag_work_from_tabs", "diag_has_unsaved", "diag_file_name"}}}) {
			for p in g.procs {
				b := cs_proc_body(g.src, p)
				hit := ""
				for x in BANNED {if strings.contains(b, x) {hit = x;break}}
				cb_chk(bad, b != "" && hit == "", fmt.tprintf("%s in %s: found, and needs none of it (%q)", p, g.file, hit))
			}
		}
	}

	// --- the graphics device is lost for good ---------------------------------------
	//
	// The other message that says what happened to the user's work (main.odin). A
	// healthy process this time: the real save runs, on a real store, and the words
	// must say what it left on the disk.

	@(private = "file")
	cb_device :: proc(bad: ^int, scratch: string) {
		fmt.println("-- the graphics device is lost for good: the same words, from the real save --")
		Kind :: enum {
			All,
			Clean,
			Too_Large,
			Held,
			Held_New,
			No_Store,
			No_Store_Clean,
			Restore_Off,
			Recovered,
			No_Session,
			No_Session_Clean,
		}
		wants := [Kind]string {
			.All              = CB_ALL,
			.Clean            = CB_ALL,
			.Too_Large        = "Your open tabs and your unsaved changes were saved, except the changes in:\n    huge.log (too large to save this way)\nThe rest comes back the next time you start Newtpad.",
			.Held             = "Your open tabs and your unsaved changes were saved, except the changes in:\n    notes.txt (its last automatic backup is kept)\nThe rest comes back the next time you start Newtpad.",
			.Held_New         = "Your open tabs and your unsaved changes were saved, except the changes in:\n    notes.txt\nThe rest comes back the next time you start Newtpad.",
			.No_Store         = "Newtpad could not save the changes in:\n    notes.txt\n    an untitled tab",
			.No_Store_Clean   = "No tab had unsaved changes.",
			.Restore_Off      = "Newtpad could not save the changes in:\n    notes.txt\n    an untitled tab",
			.Recovered        = "Your unsaved changes were saved. They come back the next time you start Newtpad.",
			.No_Session       = "Newtpad could not save the changes in:\n    notes.txt\n    an untitled tab",
			.No_Session_Clean = "No tab had unsaved changes.",
		}
		was := os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator)
		defer os.set_env("NEWTPAD_SESSION_DIR", was)
		for want, k in wants {
			dir := fmt.tprintf("%s\\dl-%v", scratch, k)
			plat.dir_create(dir)
			os.set_env("NEWTPAD_SESSION_DIR", dir)
			app := new(App)
			menu_init(&app.menu)
			app.settings = settings_default()
			owns := k != .No_Store && k != .No_Store_Clean
			if k != .Clean && k != .No_Store_Clean && k != .No_Session_Clean && k != .Recovered {cb_tab(app, `C:\work\notes.txt`, "changed\n", true)}
			#partial switch k {
			case .All, .No_Store, .Restore_Off, .No_Session:
				cb_tab(app, "", "typed\n", true)
			case .Too_Large:
				d := new(Document)
				d^ = doc_from_content(make([]u8, BACKUP_MAX + 1), strings.clone(`C:\logs\huge.log`), .UTF8)
				d.modified = true
				app_add(app, d)
			case .Recovered:
				// Its text is in the Recovered folder, which every start reopens.
				d := cb_tab(app, "", "typed\n", true)
				d.recovered_file = fmt.aprintf("%s\\recovered.txt", dir)
				plat.file_write_atomic(d.recovered_file, transmute([]u8)string("typed\n"))
				d.recovered_rev = d.revision
				d.recovered_stamp = plat.file_stamp_id(d.recovered_file)
			}
			cb_tab(app, `C:\work\clean.txt`, "as on disk\n", false)
			cb_tab(app, "", "", true) // typed into and emptied again: nothing to lose
			app.settings.restore_session = k != .Restore_Off && k != .Recovered
			held: rawptr
			#partial switch k {
			case .Held:
				// A backup of an older text, then a write that another program stops.
				session_save(app, false)
				d := app.docs[0]
				d.cursor, d.anchor = 0, 0
				doc_insert_text(d, transmute([]u8)string("newer "))
				held = plat.file_hold_no_delete_for_test(fmt.tprintf("%s\\backups\\backup-%d", dir, d.backup_slot - 1))
				cb_chk(bad, held != nil, "Held: the older backup is on disk, and held")
			case .Held_New:
				// Nothing can be written for it at all: a folder stands in the way.
				app.docs[0].backup_slot = 8
				plat.dir_create(fmt.tprintf("%s\\backups", dir))
				plat.dir_create(fmt.tprintf("%s\\backups\\backup-7", dir))
			case .No_Session, .No_Session_Clean:
				plat.dir_create(fmt.tprintf("%s\\session.txt", dir))
			}
			saved := owns && session_save(app, false)
			got := device_lost_text(app, owns, saved)
			plat.handle_close_for_test(held)
			cb_chk(bad, got == want, fmt.tprintf("%v (the save says %v): %q", k, saved, got))
			if got != want {fmt.printfln("       want %q", want)}
			app_destroy(app)
			os.remove_all(dir)
		}
		// A torn-off window: a child, because a process keeps such a store for life.
		dir := fmt.tprintf("%s\\dl-tornoff", scratch)
		plat.dir_create(dir)
		os.set_env("NEWTPAD_SESSION_DIR", dir)
		os.set_env(CB_ENV, CB_DEVICE_CHILD)
		plat.process_wait_for_test(plat.process_start_for_test(plat.exe_path(), {"crashboxtest"}), 40_000)
		os.unset_env(CB_ENV)
		b, _ := plat.file_read_all(fmt.tprintf("%s\\device.txt", dir), context.temp_allocator)
		cb_chk(bad, string(b) == "Your open tabs and your unsaved changes were saved. They come back " + CB_LATER, fmt.tprintf("a torn-off window: %q", string(b)))
		os.remove_all(dir)
	}

	@(private = "file")
	CB_DEVICE_CHILD :: "devicetornoff"

	@(private = "file")
	cb_device_child :: proc() {
		app := new(App)
		app.settings = settings_default()
		if !session_use_window_store() {return}
		cb_tab(app, `C:\work\notes.txt`, "changed\n", true)
		text := device_lost_text(app, true, session_save(app, false))
		plat.file_write_atomic(fmt.tprintf("%s\\device.txt", os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator)), transmute([]u8)text)
	}

	// `link` as a junction to `target` (it needs no elevation). By PowerShell: `cmd
	// /c mklink` cannot take every quoted path.
	test_junction :: proc(link, target: string) -> bool {
		cmd := fmt.tprintf("New-Item -ItemType Junction -Path '%s' -Target '%s' | Out-Null", link, target)
		h := plat.process_start_for_test("C:\\Windows\\System32\\WindowsPowerShell\\v1.0\\powershell.exe", {"-NoProfile", "-NonInteractive", "-Command", cmd})
		plat.process_wait_for_test(h, 30_000)
		e, is_dir := plat.path_exists(link)
		return e && is_dir
	}

	// A start deletes old reports from its crash folder, and nothing else in it.
	@(private = "file")
	cb_old_files :: proc(bad: ^int, scratch: string) {
		fmt.println("-- old reports go at a start; the newest and other files stay --")
		dir := fmt.tprintf("%s\\cb-old", scratch)
		crashes := fmt.tprintf("%s\\crashes", dir)
		plat.dir_create(dir)
		plat.dir_create(crashes)
		name :: proc(days, pid: int, ext: string) -> string {
			t := time.time_add(time.now(), -time.Duration(days) * 24 * time.Hour)
			y, mo, d := time.date(t)
			h, m, s := time.clock(t)
			return fmt.tprintf("crash-%04d%02d%02d-%02d%02d%02d-%d.%s", y, int(mo), d, h, m, s, pid, ext)
		}
		put :: proc(dir, n: string) {plat.file_write_atomic(fmt.tprintf("%s\\%s", dir, n), transmute([]u8)string("x"))}
		has :: proc(dir, n: string) -> bool {
			e, _ := plat.path_exists(fmt.tprintf("%s\\%s", dir, n))
			return e
		}
		// The last two of each: the names of versions before 0.143, which say no date.
		old := []string{name(400, 1, "txt"), name(400, 1, "dmp"), name(31, 2, "txt"), name(31, 2, "dmp"), "crash-839412.txt", "crash-839412.dmp"}
		stay := []string{name(29, 3, "txt"), name(29, 3, "dmp"), name(2, 4, "txt"), "notes.txt", "crash-notes.txt", "other-20200101-000000-1.dmp", "crash-20200101-000000-1.zip", "crash-7.dmp", "crash-951277.txt", "crash-951277.dmp"}
		for n in old {put(crashes, n)}
		for n in stay {put(crashes, n)}
		age :: proc(dir, n: string, days: int) {
			t := time.time_add(time.now(), -time.Duration(days) * 24 * time.Hour)
			os.change_times(fmt.tprintf("%s\\%s", dir, n), t, t)
		}
		for n in ([]string{"crash-839412.txt", "crash-839412.dmp"}) {age(crashes, n, 31)}
		for n in ([]string{"crash-951277.txt", "crash-951277.dmp"}) {age(crashes, n, 29)}
		age(crashes, "crash-7.dmp", 400) // seven milliseconds after a PC starts: not ours
		run :: proc(bad: ^int, dir, scratch: string) {
			os.set_env("NEWTPAD_SESSION_DIR", dir)
			os.set_env(CB_ENV, "starting")
			h := plat.process_start_for_test(plat.exe_path(), {"crashboxtest"})
			code, exited := plat.process_wait_code_for_test(h, 40_000)
			os.unset_env(CB_ENV)
			os.set_env("NEWTPAD_SESSION_DIR", scratch)
			cb_chk(bad, exited && cs_is_crash_code(code), "a start, which then crashes itself")
		}
		run(bad, dir, scratch)
		gone, kept := 0, 0
		for n in old {if !has(crashes, n) {gone += 1}}
		for n in stay {if has(crashes, n) {kept += 1} else {fmt.printfln("       gone: %s", n)}}
		cb_chk(bad, gone == len(old), fmt.tprintf("reports of 400 and 31 days ago are deleted (%d of %d files)", gone, len(old)))
		cb_chk(bad, kept == len(stay), fmt.tprintf("reports of 29 and 2 days ago, and every other file, stay (%d of %d)", kept, len(stay)))
		cb_chk(bad, len(cs_crash_files(dir, ".dmp")) == 5, fmt.tprintf("and the crash just made is there (%d dumps: its own, two of 29 days, others')", len(cs_crash_files(dir, ".dmp"))))
		// Only one report, and an old one: it is the newest, so it stays.
		one := fmt.tprintf("%s\\cb-one", scratch)
		plat.dir_create(one)
		oc := fmt.tprintf("%s\\crashes", one)
		plat.dir_create(oc)
		lone_dmp, lone_txt := name(900, 7, "dmp"), name(900, 7, "txt")
		put(oc, lone_dmp)
		put(oc, lone_txt)
		run(bad, one, scratch)
		cb_chk(bad, has(oc, lone_dmp) && has(oc, lone_txt), "one report of 900 days ago, both files: it is the newest, a start leaves it")
		// A folder with the name of a newer report is no report.
		fold := fmt.tprintf("%s\\cb-fold", scratch)
		fc := fmt.tprintf("%s\\crashes", fold)
		plat.dir_create(fold)
		plat.dir_create(fc)
		newer := name(800, 8, "dmp")
		put(fc, lone_dmp)
		plat.dir_create(fmt.tprintf("%s\\%s", fc, newer))
		run(bad, fold, scratch)
		cb_chk(bad, has(fc, lone_dmp) && has(fc, newer), "a folder named as a newer report: not counted, and the only report stays")
		// The crashes folder is a junction: what is behind it is somebody else's.
		link := fmt.tprintf("%s\\cb-link", scratch)
		other := fmt.tprintf("%s\\cb-other", scratch)
		plat.dir_create(link)
		plat.dir_create(other)
		for n in old {put(other, n)}
		junc := fmt.tprintf("%s\\crashes", link)
		made := test_junction(junc, other)
		cb_chk(bad, made, "a junction as the crashes folder")
		if made {
			run(bad, link, scratch)
			left := 0
			for n in old {if has(other, n) {left += 1}}
			cb_chk(bad, left == len(old), fmt.tprintf("a start deletes nothing behind it (%d of %d files are there)", left, len(old)))
			plat.dir_remove(junc) // the link itself, before anything below removes folders
			e, _ := plat.path_exists(junc)
			cb_chk(bad, !e, "(the junction is gone again)")
		}
	}

	crash_box_test :: proc() -> int {
		if kind := os.get_env(CB_ENV, context.temp_allocator); kind != "" {
			if kind == CB_DEVICE_CHILD {
				cb_device_child()
				return 0
			}
			cb_child(kind)
			return 1 // the fault ends the child before this
		}
		bad := 0
		base.log_init(.Warn)
		scratch := fmt.aprintf("%s\\crashbox", os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator))
		plat.dir_create(scratch)
		defer os.remove_all(scratch)
		fmt.println("-- the box says what the crash saved --")
		cb_cases(&bad, scratch)
		cb_device(&bad, scratch)
		cb_old_files(&bad, scratch)
		cb_guard(&bad)
		return bad
	}
}
