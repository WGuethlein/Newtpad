#+build-project-name !product
// Layer: program -- `newtpad installfaketest`: the installer, the uninstaller and
// the start's refresh of the Apps entry, against a registry in memory
// (platform/reg_fake.odin) and folders under the scratch store.
//
// THE RULE: the real registry is never written, and cannot be: no test root is
// set, so every write that is not the fake's refuses (the first case proves it).
// installtest runs the same installer against HKCU\Software\NewtpadTest; this
// mode needs nothing on the PC.
package main

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	if_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	if_exists :: proc(p: string) -> bool {
		e, _ := plat.path_exists(p)
		return e
	}

	// A fresh fake registry and fresh folders for one case. The paths are heap.
	If_Env :: struct {
		root: string,
		p:    Install_Paths,
		reg:  plat.Reg_Fake,
	}

	@(private = "file")
	g_if_seq: int

	if_env_begin :: proc(name: string) -> ^If_Env {
		g_if_seq += 1
		e := new(If_Env)
		scratch, state := plat.env_read("NEWTPAD_SESSION_DIR")
		if state != .Set {
			fmt.println("FAIL no scratch folder of its own, so this test may not run")
			os.exit(2)
		}
		e.root = fmt.aprintf("%s\\if-%d-%s", scratch, g_if_seq, name)
		plat.dir_create(e.root)
		for d in ([]string{"Local", "Local\\Temp", "Programs", "Roaming", "Roaming\\Newtpad", "Temp"}) {plat.dir_create(fmt.tprintf("%s\\%s", e.root, d))}
		e.p = Install_Paths {
			dir        = fmt.aprintf("%s\\Local\\Newtpad", e.root),
			exe        = fmt.aprintf("%s\\Local\\Newtpad\\newtpad.exe", e.root),
			start_menu = fmt.aprintf("%s\\Programs\\Newtpad.lnk", e.root),
			data       = fmt.aprintf("%s\\Roaming\\Newtpad", e.root),
			trash      = fmt.aprintf("%s\\Temp", e.root),
		}
		plat.g_reg_fake = &e.reg
		g_install_test_on, g_install_test_paths = true, e.p
		return e
	}

	if_env_end :: proc(e: ^If_Env) {
		plat.g_reg_fake = nil
		g_install_test_on = false
		g_update_test_target = ""
		os.remove_all(e.root)
	}

	// This exe's bytes with another version in its VERSIONINFO.
	if_exe_with_version :: proc(v: [3]int, allocator := context.allocator) -> []u8 {
		b, _ := plat.file_read_all(plat.exe_path(), allocator)
		SIG := [4]u8{0xBD, 0x04, 0xEF, 0xFE} // VS_FIXEDFILEINFO's signature
		for i in 0 ..< len(b) - 24 {
			if b[i] != SIG[0] || b[i + 1] != SIG[1] || b[i + 2] != SIG[2] || b[i + 3] != SIG[3] {continue}
			// dwStrucVersion is 1.0, so this is the resource and not a constant.
			if b[i + 4] != 0 || b[i + 5] != 0 || b[i + 6] != 1 || b[i + 7] != 0 {continue}
			w := [4]int{v[1], v[0], 0, v[2]} // MS = minor, major; LS = build, patch
			for x, k in w {
				b[i + 8 + 2 * k] = u8(x)
				b[i + 9 + 2 * k] = u8(x >> 8)
			}
		}
		return b
	}

	if_reg :: proc(key, name: string) -> string {
		v, _, r := plat.reg_read_sz(key, name)
		return v if r == .Ok else fmt.tprintf("<%v>", r)
	}

	@(private = "file")
	if_app :: proc(app: ^App) {
		menu_init(&app.menu)
		app_new_scratch(app)
		app.settings = settings_default()
	}

	@(private = "file")
	if_wait :: proc(app: ^App) -> bool {
		deadline := time.tick_add(time.tick_now(), 15 * time.Second)
		for update_running(&app.update) {
			if time.tick_diff(deadline, time.tick_now()) > 0 {return false}
			time.sleep(2 * time.Millisecond)
		}
		update_poll(app, nil)
		return true
	}

	// One start of the installed exe: what main does for the primary, whole.
	@(private = "file")
	if_start :: proc(exe: string, now: i64, auto := false) -> (started: bool) {
		g_update_test_target = exe
		app: App
		if_app(&app)
		app.settings.update_auto = auto // no check unless asked for: this is about the entry
		update_start_work(&app, now)
		started = app.update.th != nil
		if_wait(&app)
		app_destroy(&app)
		return
	}

	@(private = "file")
	if_guard_case :: proc(bad: ^int) {
		fmt.println("-- no fake, no test root: a test build writes nothing --")
		if_chk(bad, plat.reg_test_root == "" && plat.g_reg_fake == nil, "this mode sets no test root")
		if_chk(bad, !plat.install_allowed() && !plat.reg_set_sz(`Software\NewtpadGuardProbe`, "x", "y") && !plat.reg_create_key(`Software\NewtpadGuardProbe`) && !plat.reg_delete_tree(`Software\NewtpadGuardProbe`), "every registry write refuses")
	}

	// The in-app update replaced only the exe: the next start writes the entry.
	@(private = "file")
	if_entry_case :: proc(bad: ^int, self: []u8) {
		fmt.println("-- after an in-app update: the start writes the Apps entry again --")
		e := if_env_begin("entry")
		defer if_env_end(e)
		plat.reg_set_sz(INSTALL_ENV_KEY, "Path", `C:\Tools`, true)
		ok, why, _ := install_apply(e.p, self, "0.1.0")
		if_chk(bad, ok && if_reg(INSTALL_UNINSTALL_KEY, "DisplayVersion") == "0.1.0", fmt.tprintf("an install of 0.1.0 (%q)", why))
		// What that older version did not have, and what the user took away since.
		plat.reg_delete_tree(fmt.tprintf(`%s\.log\OpenWithList\newtpad.exe`, INSTALL_CLASSES))
		plat.reg_set_dword(INSTALL_UNINSTALL_KEY, "EstimatedSize", 1)
		plat.reg_set_sz(INSTALL_ENV_KEY, "Path", `C:\Tools`, true)
		plat.file_delete(e.p.start_menu)
		clear(&e.reg.order)

		started := if_start(e.p.exe, 1_800_000_000)
		if_chk(bad, started && if_reg(INSTALL_UNINSTALL_KEY, "DisplayVersion") == NEWTPAD_VERSION, fmt.tprintf("the first start: Installed apps shows %s (it says %s)", NEWTPAD_VERSION, if_reg(INSTALL_UNINSTALL_KEY, "DisplayVersion")))
		size := e.reg.values[strings.to_lower(strings.concatenate({INSTALL_UNINSTALL_KEY, "\x00", "EstimatedSize"}, context.temp_allocator), context.temp_allocator)].dword
		if_chk(bad, size == u32((len(self) + 1023) / 1024), fmt.tprintf("and the size is the exe's (%d KB)", size))
		if_chk(bad, plat.reg_key_exists(fmt.tprintf(`%s\.log\OpenWithList\newtpad.exe`, INSTALL_CLASSES)), "and a file type the new version added is registered")
		last := e.reg.order[len(e.reg.order) - 1] if len(e.reg.order) > 0 else ""
		if_chk(bad, strings.has_suffix(last, "displayversion"), "the version is written last, so a refresh that was cut short is done again")
		if_chk(bad, if_reg(INSTALL_ENV_KEY, "Path") == `C:\Tools` && !if_exists(e.p.start_menu), "PATH and the Start menu shortcut, which the user removed, stay removed")

		n := e.reg.writes
		started = if_start(e.p.exe, 1_800_000_100)
		if_chk(bad, !started && e.reg.writes == n, fmt.tprintf("the next start: the version is right, no worker and no write (%d)", e.reg.writes - n))
	}

	@(private = "file")
	if_entry_edges :: proc(bad: ^int, self: []u8) {
		fmt.println("-- the entry is left alone when it is not ours to write --")
		{
			e := if_env_begin("portable")
			defer if_env_end(e)
			install_apply(e.p, self, "0.1.0")
			other := fmt.tprintf("%s\\Temp\\newtpad.exe", e.root)
			plat.file_write_atomic(other, self)
			n := e.reg.writes
			started := if_start(other, 1_800_000_000)
			if_chk(bad, !started && e.reg.writes == n && if_reg(INSTALL_UNINSTALL_KEY, "DisplayVersion") == "0.1.0", "a copy that is not the installed one writes nothing")
		}
		{
			e := if_env_begin("noentry")
			defer if_env_end(e)
			plat.dir_create(e.p.dir)
			plat.file_write_atomic(e.p.exe, self)
			started := if_start(e.p.exe, 1_800_000_000)
			if_chk(bad, !started && e.reg.writes == 0, "no Apps entry (a copy put there by hand): none is made")
		}
		{
			e := if_env_begin("refused")
			defer if_env_end(e)
			install_apply(e.p, self, "0.1.0")
			e.reg.refuse = strings.to_lower(INSTALL_APP_KEY)
			if_start(e.p.exe, 1_800_000_000)
			if_chk(bad, if_reg(INSTALL_UNINSTALL_KEY, "DisplayVersion") == "0.1.0", "Windows refuses a value: the old version stays, so the next start tries again")
			e.reg.refuse = ""
			if_start(e.p.exe, 1_800_000_000)
			if_chk(bad, if_reg(INSTALL_UNINSTALL_KEY, "DisplayVersion") == NEWTPAD_VERSION, "and the next start does")
		}
	}

	// The downgrade check asks the installed exe, not the registry.
	@(private = "file")
	if_downgrade_case :: proc(bad: ^int, self: []u8) {
		fmt.println("-- installing over a newer version: the exe itself says what it is --")
		Row :: struct {
			exe:     [3]int, // the installed exe's version; zero: no exe there
			reg:     string, // DisplayVersion; "": no entry
			refused: bool,
			why:     string,
		}
		rows := []Row {
			{{999, 1, 2}, "0.1.0", true, "the exe is newer, the entry stale"},
			{{999, 1, 2}, "", true, "the exe is newer, no entry"},
			{{0, 1, 0}, "999.0.0", false, "the exe is older, the entry says newer"},
			{{}, "999.0.0", false, "no exe there, an entry left behind"},
		}
		for r in rows {
			e := if_env_begin("downgrade")
			defer if_env_end(e)
			plat.dir_create(e.p.dir)
			if r.exe != {} {
				b := if_exe_with_version(r.exe)
				plat.file_write_atomic(e.p.exe, b)
				delete(b)
			}
			if r.reg != "" {plat.reg_set_sz(INSTALL_UNINSTALL_KEY, "DisplayVersion", r.reg)}
			n := e.reg.writes
			app: App
			if_app(&app)
			install_run(&app)
			got := app.update.th == nil && app.notice_kind == .Error
			note := strings.clone(app.notice, context.temp_allocator)
			if_wait(&app)
			if r.refused {
				if_chk(bad, got && strings.contains(note, "999.1.2") && e.reg.writes == n, fmt.tprintf("%s: refused, nothing written (%q)", r.why, note))
			} else {
				if_chk(bad, !got && if_reg(INSTALL_UNINSTALL_KEY, "DisplayVersion") == NEWTPAD_VERSION, fmt.tprintf("%s: installs (%q)", r.why, app.notice))
			}
			app_destroy(&app)
		}
	}

	// --- the uninstall ----------------------------------------------------------------

	@(private = "file")
	if_put :: proc(path: string, text := "x") {plat.file_write_atomic(path, transmute([]u8)text)}

	// A folder on another drive than the scratch store: beside this exe, when that
	// is one. "" when there is no second drive here.
	@(private = "file")
	if_other_drive :: proc(scratch: string) -> string {
		exe := plat.exe_path()
		if len(exe) < 3 || exe[1] != ':' || (exe[0] | 32) == (scratch[0] | 32) {return ""}
		dir := fmt.tprintf("%s\\if-trash-%d", exe[:strings.last_index_byte(exe, '\\')], plat.process_id())
		plat.dir_create(dir)
		return dir
	}

	// The uninstall runs from the installed exe itself, which cannot be deleted
	// while it runs: it is moved out of the way.
	@(private = "file")
	if_uninstall_drive :: proc(bad: ^int, self: []u8) {
		fmt.println("-- uninstall from the installed exe: a place to move it on its own drive --")
		moved := fmt.tprintf("newtpad-uninstall-%d.exe", plat.process_id())
		Case :: struct {
			why:   string,
			trash: enum {Same_Drive, Other_Drive, Missing, No_Temp},
			at:    string, // where the exe goes, below the case's root
		}
		for c in ([]Case{{"%TEMP% on the same drive", .Same_Drive, "Temp"}, {"%TEMP% on another drive", .Other_Drive, "Local\\Temp"}, {"%TEMP% names a folder that is not there", .Missing, "Local\\Temp"}, {"no folder for temporary files at all", .No_Temp, "Local"}}) {
			e := if_env_begin("trash")
			defer if_env_end(e)
			switch c.trash {
			case .Same_Drive:
			case .Other_Drive:
				o := if_other_drive(e.root)
				if o == "" {
					fmt.printfln("  skip %s: this PC has no second drive", c.why)
					continue
				}
				e.p.trash = o
			case .Missing, .No_Temp:
				e.p.trash = fmt.tprintf("%s\\no-such-folder", e.root)
				if c.trash == .No_Temp {plat.dir_remove(fmt.tprintf("%s\\Local\\Temp", e.root))}
			}
			g_install_test_paths = e.p
			install_apply(e.p, self, NEWTPAD_VERSION)
			ok, why := install_remove(e.p, e.p.exe, false)
			at := fmt.tprintf("%s\\%s\\%s", e.root, c.at, moved)
			if_chk(bad, ok && !if_exists(e.p.dir) && if_reg(INSTALL_UNINSTALL_KEY, "DisplayName") == "<Missing>", fmt.tprintf("%s: Newtpad is removed (%q)", c.why, why))
			if_chk(bad, if_exists(at), fmt.tprintf("%s: the running exe is now in %s", c.why, c.at))
			// The next start of any Newtpad deletes it, and nothing that only looks
			// like it.
			near := at[:strings.last_index_byte(at, '\\')]
			if_put(fmt.tprintf("%s\\newtpad-uninstall-notes.exe", near))
			if_put(fmt.tprintf("%s\\newtpad-uninstall-12.txt", near))
			g_update_test_target = plat.exe_path()
			update_cleanup()
			install_sweep_frame()
			install_sweep_frame() // after the first frame, on a thread of its own
			for _ in 0 ..< 200 {
				if !if_exists(at) {break}
				time.sleep(10 * time.Millisecond)
			}
			if_chk(bad, !if_exists(at) && if_exists(fmt.tprintf("%s\\newtpad-uninstall-notes.exe", near)) && if_exists(fmt.tprintf("%s\\newtpad-uninstall-12.txt", near)), fmt.tprintf("%s: the next start deletes it, and only it", c.why))
			if c.trash == .Other_Drive {
				os.remove(fmt.tprintf("%s\\%s", e.p.trash, moved))
				plat.dir_remove(e.p.trash)
			}
		}
	}

	// The copies of large files (%LOCALAPPDATA%\Newtpad\spool), inside the install
	// folder.
	@(private = "file")
	if_uninstall_spool :: proc(bad: ^int, self: []u8) {
		fmt.println("-- the folder for copies of large files goes too --")
		Case :: struct {
			why:   string,
			files: []string,
			gone:  bool,
		}
		for c in ([]Case{{"empty", {}, true}, {"with a copy that a power cut left", {"spool-12-1-abc.tmp"}, true}, {"with a file that is not Newtpad's", {"spool-12-1-abc.tmp", "my notes.txt"}, false}}) {
			e := if_env_begin("spool")
			defer if_env_end(e)
			install_apply(e.p, self, NEWTPAD_VERSION)
			sp := fmt.tprintf("%s\\spool", e.p.dir)
			plat.dir_create(sp)
			for f in c.files {if_put(fmt.tprintf("%s\\%s", sp, f))}
			ok, why := install_remove(e.p, "", false)
			if c.gone {
				if_chk(bad, ok && !if_exists(e.p.dir), fmt.tprintf("a spool folder %s: it and the install folder are gone (%q)", c.why, why))
			} else {
				if_chk(bad, ok && if_exists(fmt.tprintf("%s\\my notes.txt", sp)) && !if_exists(fmt.tprintf("%s\\spool-12-1-abc.tmp", sp)), fmt.tprintf("a spool folder %s: that file stays (%q)", c.why, why))
				d := uninstall_done_text(e.p)
				if_chk(bad, strings.contains(d, e.p.dir), fmt.tprintf("and the last message names the folder that is still there (%q)", d))
			}
		}
	}

	// The spool folder is a junction to a folder of the user's: only the link goes.
	@(private = "file")
	if_uninstall_linked :: proc(bad: ^int, self: []u8) {
		fmt.println("-- a spool folder that is a link: what is behind it stays --")
		e := if_env_begin("linked")
		defer if_env_end(e)
		install_apply(e.p, self, NEWTPAD_VERSION)
		theirs := fmt.tprintf("%s\\their folder", e.root)
		plat.dir_create(theirs)
		file := fmt.tprintf("%s\\spool-12-1-abc.tmp", theirs)
		if_put(file)
		sp := fmt.tprintf("%s\\spool", e.p.dir)
		made := test_junction(sp, theirs)
		if_chk(bad, made && if_exists(fmt.tprintf("%s\\spool-12-1-abc.tmp", sp)), "a junction as the spool folder")
		ok, why := install_remove(e.p, "", false)
		if_chk(bad, ok && if_exists(file) && !if_exists(e.p.dir), fmt.tprintf("the file behind the link is there, and the install folder is gone (%q)", why))
		if if_exists(sp) {plat.dir_remove(sp)} // never a recursive delete through it
	}

	// The exe is marked read-only.
	@(private = "file")
	if_uninstall_readonly :: proc(bad: ^int, self: []u8) {
		e := if_env_begin("readonly")
		defer if_env_end(e)
		install_apply(e.p, self, NEWTPAD_VERSION)
		left := fmt.tprintf("%s.old-4294967292", e.p.exe)
		if_put(left)
		for p in ([]string{e.p.exe, left}) {plat.file_readonly_for_test(p, true)}
		ok, why := install_remove(e.p, "", false)
		if_chk(bad, ok && !if_exists(e.p.dir), fmt.tprintf("a read-only exe, and a read-only one that an update left: both are gone (%q)", why))
	}

	// The words: everything the answer decides about, the license key first.
	@(private = "file")
	if_uninstall_words :: proc(bad: ^int) {
		fmt.println("-- the uninstall says what it deletes and what it leaves --")
		e := if_env_begin("words")
		defer if_env_end(e)
		if_put(fmt.tprintf("%s\\settings.txt", e.p.data))
		q := uninstall_question()
		if_chk(bad, strings.contains(q, "Your files stay"), fmt.tprintf("the first question: %q", q))
		d := uninstall_data_question(e.p)
		if_chk(bad, !strings.contains(d, "license key"), "no key in the folder: the question does not name one")
		if_put(fmt.tprintf("%s\\license.txt", e.p.data))
		d = uninstall_data_question(e.p)
		fmt.println(d)
		k, f, t := strings.index(d, "license key"), strings.index(d, e.p.data), strings.index(d, "the text of tabs you did not save")
		if_chk(bad, k >= 0 && f >= 0 && t > k, "the license key and the folder are named, the key before everything else in it")
		for w in ([]string{"recovered", "settings", "shortcuts", "color rules", "themes", "language", "recent", "logs", "crash reports", "Recycle Bin", "If you choose No"}) {
			if_chk(bad, strings.contains(d, w), fmt.tprintf("the question names: %s", w))
		}
		done := uninstall_done_text(e.p)
		if_chk(bad, strings.contains(done, e.p.data) && strings.contains(done, "license key"), fmt.tprintf("kept: the last message says where it is (%q)", done))
		// Yes: that folder, whole, and no other, goes to the Recycle Bin (a test build
		// records the request and refuses it). No: it is not asked for.
		plat.recycle_asked = ""
		install_remove(e.p, "", false)
		if_chk(bad, plat.recycle_asked == "", "No: nothing is sent to the Recycle Bin")
		install_remove(e.p, "", true)
		if_chk(bad, plat.recycle_asked == e.p.data, fmt.tprintf("Yes: the folder the question named (%q)", plat.recycle_asked))
		os.remove_all(e.p.data)
		done = uninstall_done_text(e.p)
		if_chk(bad, done == "Newtpad was removed.", fmt.tprintf("deleted: nothing more to say (%q)", done))
	}

	// --- the whole uninstall, with the answers given --------------------------------

	@(private = "file")
	g_if_un: struct {
		open:    bool,
		answers: [2]bool,
		asked:   [dynamic]string,
		no_is_default: [dynamic]bool,
		told:    [dynamic]string,
	}

	@(private = "file")
	IF_WORLD := Uninstall_World {
		open = proc() -> bool {return g_if_un.open},
		yes_no = proc(title, text: string, default_no := false) -> bool {
			append(&g_if_un.asked, strings.clone(text, context.temp_allocator))
			append(&g_if_un.no_is_default, default_no)
			return g_if_un.answers[min(len(g_if_un.asked), 2) - 1]
		},
		tell = proc(title, text: string) {append(&g_if_un.told, strings.clone(text, context.temp_allocator))},
	}

	// Every file below `dir`, with its size: what a test compares before and after.
	@(private = "file")
	if_tree :: proc(dir: string, b: ^strings.Builder) {
		names, _ := plat.dir_entries(dir, context.temp_allocator)
		for n in names {
			f := fmt.tprintf("%s\\%s", dir, n)
			if _, is_dir := plat.path_exists(f); is_dir {
				fmt.sbprintfln(b, "%s\\", f)
				if_tree(f, b)
			} else {
				fmt.sbprintfln(b, "%s %d", f, plat.file_stamp(f).size)
			}
		}
	}

	@(private = "file")
	if_state :: proc(e: ^If_Env) -> string {
		b := strings.builder_make(context.temp_allocator)
		if_tree(e.root, &b)
		strings.write_string(&b, plat.reg_fake_dump())
		return strings.to_string(b)
	}

	@(private = "file")
	if_uninstall_whole :: proc(bad: ^int, self: []u8) {
		fmt.println("-- the whole uninstall: each answer, and what it changes --")
		Case :: struct {
			why:     string,
			open:    bool,
			other:   bool, // started from another copy than the installed one
			answers: [2]bool,
			recycle: bool,
			asked:   int,
			code:    int,
			removed, data_asked: bool,
			told:    string, // how the last message begins; "" for none
		}
		for c in ([]Case {
				{why = "another copy", other = true, answers = {true, true}, code = 1, told = "This copy of Newtpad is not the installed one. Nothing was removed."},
				{why = "a Newtpad window is open", open = true, answers = {true, true}, code = 1, told = "Close every Newtpad window first, then remove it again."},
				{why = "No to the first question", answers = {false, true}, asked = 1},
				{why = "Yes, and No to the data", answers = {true, false}, asked = 2, removed = true, told = "Newtpad was removed.\n\nYour settings"},
				{why = "Yes, and Yes to the data", answers = {true, true}, recycle = true, asked = 2, removed = true, data_asked = true, told = "Newtpad was removed."},
				{why = "Yes to the data, and Windows does not delete it", answers = {true, true}, asked = 2, code = 1, removed = true, data_asked = true, told = "Newtpad was not removed completely: your settings were not deleted."},
			}) {
			e := if_env_begin("whole")
			defer if_env_end(e)
			install_apply(e.p, self, NEWTPAD_VERSION)
			if_put(fmt.tprintf("%s\\settings.txt", e.p.data))
			plat.recycle_asked, plat.recycle_answer = "", c.recycle
			clear(&g_if_un.asked);clear(&g_if_un.no_is_default);clear(&g_if_un.told)
			g_if_un.open, g_if_un.answers = c.open, c.answers
			before := if_state(e)
			running := e.p.exe
			if c.other {
				running = fmt.tprintf("%s\\copy.exe", e.root)
				if_put(running)
				before = if_state(e)
			}
			code := uninstall_run(running, IF_WORLD)
			told := g_if_un.told[0] if len(g_if_un.told) > 0 else ""
			if_chk(bad, code == c.code && len(g_if_un.asked) == c.asked && len(g_if_un.told) == (1 if c.told != "" else 0) && strings.has_prefix(told, c.told), fmt.tprintf("%s: exit %d, %d question(s), then %q", c.why, code, len(g_if_un.asked), told))
			if !c.removed {
				if_chk(bad, if_state(e) == before && before != "", fmt.tprintf("%s: not one file or registry value changed", c.why))
			} else {
				if_chk(bad, !if_exists(e.p.exe) && if_reg(INSTALL_UNINSTALL_KEY, "DisplayName") == "<Missing>", fmt.tprintf("%s: the program and its entry are gone", c.why))
				if_chk(bad, g_if_un.no_is_default[1] && strings.contains(g_if_un.asked[1], e.p.data), fmt.tprintf("%s: the question about the data names the folder, and No is its default", c.why))
			}
			if_chk(bad, plat.recycle_asked == (e.p.data if c.data_asked else "") && if_exists(e.p.data), fmt.tprintf("%s: the data folder was sent to the Recycle Bin: %q", c.why, plat.recycle_asked))
			plat.recycle_answer = false
		}
	}

	// The install folder can hold files of the user's own, also beside names like ours.
	@(private = "file")
	if_uninstall_files :: proc(bad: ^int, self: []u8) {
		fmt.println("-- the uninstall deletes Newtpad's own files, by their exact names --")
		e := if_env_begin("files")
		defer if_env_end(e)
		install_apply(e.p, self, NEWTPAD_VERSION)
		ours := []string{"newtpad.exe.previous", "newtpad.exe.old-4294967292", "newtpad.exe.old-4294967292-2", "newtpad.exe.new-4294967292", "newtpad.exe.new", "newtpad.exe.bad", "LICENSE.txt"}
		theirs := []string{"newtpad.exe.config", "newtpad.exe.txt", "newtpad.exe.previous.txt", "newtpad.exe.old-notes", "newtpad.exe.old-12-1", "newtpad.exe - Shortcut.lnk", "newtpad.ini", "my notes.txt"}
		for n in ours {if_put(fmt.tprintf("%s\\%s", e.p.dir, n))}
		for n in theirs {if_put(fmt.tprintf("%s\\%s", e.p.dir, n))}
		ok, why := install_remove(e.p, "", false)
		if_chk(bad, ok, fmt.tprintf("removed (%q)", why))
		for n in ours {if_chk(bad, !if_exists(fmt.tprintf("%s\\%s", e.p.dir, n)), fmt.tprintf("%s: deleted", n))}
		for n in theirs {if_chk(bad, if_exists(fmt.tprintf("%s\\%s", e.p.dir, n)), fmt.tprintf("%s: stays", n))}
	}

	// Which folders: each from its own lookup. One that Windows does not name, or
	// that there is no memory for, is never answered with another one.
	@(private = "file")
	if_folders :: proc(bad: ^int, self: []u8) {
		fmt.println("-- the folders: each by its own name, or none --")
		L, S, R, T :: `C:\Users\a\AppData\Local`, `C:\Users\a\Start Menu\Programs`, `C:\Users\a\AppData\Roaming`, `D:\Temp`
		want := Install_Paths{L + `\Newtpad`, L + `\Newtpad\newtpad.exe`, S + `\Newtpad.lnk`, R + `\Newtpad`, T}
		p, ok := install_paths_from(L, S, R, T)
		if_chk(bad, ok && p == want, fmt.tprintf("all known: %v", p))
		for miss in 0 ..< 3 {
			q, k := install_paths_from("" if miss == 0 else L, "" if miss == 1 else S, "" if miss == 2 else R, T)
			if_chk(bad, !k && q == {}, fmt.tprintf("lookup %d fails: no answer at all (%v)", miss, k))
		}
		p, ok = install_paths_from(L, S, R, "")
		if_chk(bad, ok && p.trash == "" && p.dir == want.dir, fmt.tprintf("no folder for temporary files: none is named in its place (%q)", p.trash))
		wrong, most := 0, 0
		for at in 1 ..< 100 {
			r := If_Refuse{under = context.temp_allocator, at = at}
			{
				context.temp_allocator = {if_refuse_proc, &r}
				p, ok = install_paths_from(L, S, R, T)
			}
			if r.n < at {break}
			most = at
			if ok || p != {} {wrong += 1}
		}
		if_chk(bad, most >= 4 && wrong == 0, fmt.tprintf("each of %d requests for memory refused in turn: no answer, never a cut path (%d wrong)", most, wrong))

		// An uninstall that does not know all of its folders touches nothing.
		for miss in 0 ..< 4 {
			e := if_env_begin("folders")
			defer if_env_end(e)
			install_apply(e.p, self, NEWTPAD_VERSION)
			before := if_state(e)
			q := e.p
			switch miss {
			case 0:
				q.dir = ""
			case 1:
				q.exe = "newtpad.exe"
			case 2:
				q.start_menu = ""
			case 3:
				q.data = `\Newtpad`
			}
			rok, why := install_remove(q, e.p.exe, true)
			aok, awhy, _ := install_apply(q, transmute([]u8)string("another exe"), "9.9.9")
			if_chk(bad, !rok && why != "" && !aok && awhy != "" && if_state(e) == before, fmt.tprintf("folder %d not known: neither removes nor installs, nothing changed (%q, %q)", miss, why, awhy))
		}
		// The guard of a test build: the folders of the person at this PC. Only the
		// question is asked here, never the installer, so that this case harms nothing
		// when the guard is broken. The cases above show that both ask it first.
		e := if_env_begin("guard")
		defer if_env_end(e)
		if_chk(bad, install_may(e.p), "the test's own folders: allowed")
		local, roam, progs, tmp := plat.folder_local_appdata(), plat.folder_roaming_appdata(), plat.folder_start_menu_programs(), os.get_env("TEMP", context.temp_allocator)
		if_chk(bad, local != "" && roam != "" && progs != "" && tmp != "", "the real folders are known here")
		for i in 0 ..< 6 {
			q := e.p
			switch i {
			case 0:
				q.dir, q.exe = fmt.tprintf("%s\\Newtpad", local), fmt.tprintf("%s\\Newtpad\\newtpad.exe", local)
			case 1:
				q.data = fmt.tprintf("%s\\Newtpad", roam)
			case 2:
				q.start_menu = fmt.tprintf("%s\\Newtpad.lnk", progs)
			case 3:
				q.trash = tmp
			case 4:
				q.trash = local
			case 5:
				q.data = fmt.tprintf("%s\\..\\..\\Newtpad", e.root)
			}
			if_chk(bad, !install_may(q), fmt.tprintf("a test may not use %q, %q, %q or %q", q.dir, q.data, q.start_menu, q.trash))
		}
	}

	@(private = "file")
	If_Refuse :: struct {
		under: runtime.Allocator,
		n, at: int,
	}

	@(private = "file")
	if_refuse_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
		r := (^If_Refuse)(data)
		#partial switch mode {
		case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
			r.n += 1
			if r.n >= r.at {return nil, .Out_Of_Memory}
		}
		return r.under.procedure(r.under.data, mode, size, alignment, old, old_size, loc)
	}

	// The clean-up of what an uninstall moved away: each folder once, and not before
	// the first frame.
	@(private = "file")
	if_trash_start :: proc(bad: ^int) {
		fmt.println("-- the clean-up of a moved exe: each folder once, after the first frame --")
		e := if_env_begin("sweep")
		defer if_env_end(e)
		local_temp := fmt.tprintf("%s\\Local\\Temp", e.root)
		local := fmt.tprintf("%s\\Local", e.root)
		for t in ([]string{local_temp, strings.to_upper(local_temp, context.temp_allocator), fmt.tprintf("%s\\", local_temp)}) {
			q := e.p
			q.trash = t
			d := install_trash_dirs(q)
			if_chk(bad, d == {t, "", local}, fmt.tprintf("%%TEMP%% is Windows' own folder (%s): it is there once (%q)", t[len(e.root):], d))
		}
		d := install_trash_dirs(e.p)
		if_chk(bad, d == {e.p.trash, local_temp, local}, "another %TEMP%: three folders")
		q := e.p
		q.trash = ""
		d = install_trash_dirs(q)
		if_chk(bad, d == {"", local_temp, local}, "no %TEMP%: the two others")

		at := fmt.tprintf("%s\\newtpad-uninstall-77.exe", e.p.trash)
		if_put(at)
		g_update_test_target = plat.exe_path()
		app: App
		if_app(&app)
		defer app_destroy(&app)
		update_cleanup()
		if_chk(bad, if_exists(at), "at the start itself nothing is listed")
		update_poll(&app, nil)
		time.sleep(200 * time.Millisecond) // the clean-up has a thread of its own
		if_chk(bad, if_exists(at), "nor before the first frame is drawn")
		update_poll(&app, nil)
		gone := false
		for _ in 0 ..< 200 {
			if !if_exists(at) {gone = true;break}
			time.sleep(10 * time.Millisecond)
		}
		if_chk(bad, gone, "after it, the moved exe is deleted")
		if_put(at)
		for _ in 0 ..< 5 {update_poll(&app, nil)}
		time.sleep(100 * time.Millisecond)
		if_chk(bad, if_exists(at), "once per start")
	}

	install_fake_test :: proc() -> int {
		bad := 0
		self, ok := plat.file_read_all(plat.exe_path(), context.allocator)
		defer delete(self)
		if_chk(&bad, ok, "read this exe (the bytes an install copies)")
		if_guard_case(&bad)
		if_entry_case(&bad, self)
		if_entry_edges(&bad, self)
		if_downgrade_case(&bad, self)
		if_uninstall_drive(&bad, self)
		if_uninstall_spool(&bad, self)
		if_uninstall_words(&bad)
		if_uninstall_whole(&bad, self)
		if_uninstall_files(&bad, self)
		if_uninstall_linked(&bad, self)
		if_uninstall_readonly(&bad, self)
		if_folders(&bad, self)
		if_trash_start(&bad)
		if_chk(&bad, plat.reg_test_root == "", "no test root was set at any point: the real registry was out of reach")
		return bad
	}
}
