#+build-project-name !product
// Layer: program -- installtest, the built-in installer.
//
// THE RULE: nothing outside a temp folder and a FAKE registry root changes. The
// root is HKCU\Software\NewtpadTest\<pid> (plat.reg_test_root): every registry
// write and delete the installer makes goes under it, and a test build refuses
// them all when it is not set. The install folder, the Start menu folder, the
// data folder and %TEMP% are folders under %TEMP%. Before and after, the REAL
// keys and files the installer would touch are read (never written) and
// compared: the Applications\newtpad.exe tree, every OpenWithList\newtpad.exe,
// the Apps entry and Inno's, the user environment, the real Start menu shortcut
// and the real installed exe.
package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	it_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	// Everything real the installer could touch, read only.
	@(private = "file")
	it_real_state :: proc() -> string {
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, plat.reg_snapshot_real(INSTALL_APP_KEY))
		strings.write_string(&b, plat.reg_snapshot_real(INSTALL_UNINSTALL_KEY))
		strings.write_string(&b, plat.reg_snapshot_real(INSTALL_INNO_KEY))
		strings.write_string(&b, plat.reg_snapshot_real(INSTALL_ENV_KEY))
		for ext in text_exts_list() {strings.write_string(&b, plat.reg_snapshot_real(fmt.tprintf(`%s\%s\OpenWithList`, INSTALL_CLASSES, ext)))}
		progs := plat.folder_start_menu_programs()
		local := plat.folder_local_appdata()
		for f in ([]string{fmt.tprintf("%s\\Newtpad.lnk", progs), fmt.tprintf("%s\\Newtpad\\newtpad.exe", local)}) {
			st := plat.file_stamp(f)
			fmt.sbprintf(&b, "%s %v\n", f, st)
		}
		return strings.to_string(b)
	}

	// The fake root, as text, with the root's own name taken off every line.
	@(private = "file")
	it_fake_root :: proc() -> string {
		s := plat.reg_snapshot_real(plat.reg_test_root)
		out, _ := strings.replace_all(s, plat.reg_test_root, "", context.temp_allocator)
		return out
	}

	@(private = "file")
	it_pure_cases :: proc(bad: ^int) {
		fmt.println("-- PATH and the offer (pure) --")
		Pc :: struct {
			cur, dir, want: string,
			changed:        bool,
		}
		adds := []Pc {
			{`C:\Windows;C:\Tools`, `C:\U\Newtpad`, `C:\Windows;C:\Tools;C:\U\Newtpad`, true},
			{``, `C:\U\Newtpad`, `C:\U\Newtpad`, true},
			{`C:\Windows;`, `C:\U\Newtpad`, `C:\Windows;C:\U\Newtpad`, true},
			{`C:\Windows;c:\u\newtpad\`, `C:\U\Newtpad`, `C:\Windows;c:\u\newtpad\`, false}, // there already, another spelling
		}
		for c in adds {
			got, ch := install_path_add(c.cur, c.dir)
			it_chk(bad, got == c.want && ch == c.changed, fmt.tprintf("add %q to %q -> %q (%v)", c.dir, c.cur, got, ch))
		}
		rems := []Pc {
			{`C:\Windows;C:\U\Newtpad;C:\Tools`, `C:\U\Newtpad`, `C:\Windows;C:\Tools`, true},
			{`C:\Windows;C:\U\NEWTPAD\`, `C:\U\Newtpad`, `C:\Windows`, true},
			{`C:\Windows;C:\U\Newtpad2`, `C:\U\Newtpad`, `C:\Windows;C:\U\Newtpad2`, false}, // a prefix is not the entry
		}
		for c in rems {
			got, ch := install_path_remove(c.cur, c.dir)
			it_chk(bad, got == c.want && ch == c.changed, fmt.tprintf("remove %q from %q -> %q (%v)", c.dir, c.cur, got, ch))
		}
		it_chk(bad, install_offer_due(false, false, "", "0.138.0"), "not installed: offer")
		it_chk(bad, !install_offer_due(true, false, "", "0.138.0"), "running from the install folder: no offer")
		it_chk(bad, !install_offer_due(false, true, "", "0.138.0"), "the user said don't ask again: no offer")
		it_chk(bad, install_offer_due(false, false, "0.137.0", "0.138.0"), "an older install: offer (an upgrade in place)")
		it_chk(bad, install_offer_due(false, false, "0.138.0", "0.138.0"), "the same version: offer (a repair in place)")
		it_chk(bad, !install_offer_due(false, false, "0.139.0", "0.138.0"), "a newer install: no offer (never a downgrade)")
		it_chk(bad, install_would_downgrade("0.139.0", "0.138.0") && !install_would_downgrade("0.138.0", "0.138.0") && !install_would_downgrade("", "0.138.0") && !install_would_downgrade("junk", "0.138.0"), "Install by hand refuses only a newer installed version")
	}

	// The fake root's Environment key as text (its values, hex for the raw types).
	@(private = "file")
	it_env_dump :: proc() -> string {
		return plat.reg_snapshot_real(fmt.tprintf(`%s\%s`, plat.reg_test_root, INSTALL_ENV_KEY))
	}

	install_test_run :: proc() -> int {
		bad := 0
		base.log_init(.Warn)
		it_pure_cases(&bad)

		fmt.println("-- the guard: no test root, no install --")
		{
			_, pok := install_paths()
			it_chk(&bad, !pok, "install_paths refuses in a test build until the test sets its own")
			it_chk(&bad, !plat.install_allowed() && !plat.reg_set_sz(`Software\NewtpadGuardProbe`, "x", "y") && !plat.reg_create_key(`Software\NewtpadGuardProbe`), "with no test root every registry write refuses")
			it_chk(&bad, plat.reg_snapshot_real(`Software\NewtpadGuardProbe`) == "", "and nothing was written to the real HKCU")
			it_chk(&bad, !install_offerable(), "About shows no Install row in a test build")
		}

		before := strings.clone(it_real_state())
		defer delete(before)

		scratch, state := plat.env_read("NEWTPAD_SESSION_DIR")
		if state != .Set {
			it_chk(&bad, false, "a scratch folder of its own")
			return bad
		}
		root := fmt.aprintf("%s\\newtpad-installtest-%d", scratch, plat.process_id())
		defer delete(root)
		for d in ([]string{"", "\\Local", "\\Programs", "\\Roaming", "\\Roaming\\Newtpad", "\\Temp"}) {plat.dir_create(fmt.tprintf("%s%s", root, d))}
		p := Install_Paths {
			dir        = fmt.aprintf("%s\\Local\\Newtpad", root),
			exe        = fmt.aprintf("%s\\Local\\Newtpad\\newtpad.exe", root),
			start_menu = fmt.aprintf("%s\\Programs\\Newtpad.lnk", root),
			data       = fmt.aprintf("%s\\Roaming\\Newtpad", root),
			trash      = fmt.aprintf("%s\\Temp", root),
		}
		plat.file_write_atomic(fmt.tprintf("%s\\settings.txt", p.data), transmute([]u8)string("newtpad-settings 1\n"))
		plat.reg_test_root = fmt.aprintf(`Software\NewtpadTest\%d`, plat.process_id())
		g_install_test_on, g_install_test_paths = true, p
		defer {
			g_install_test_on = false
			plat.reg_test_root_delete()
			plat.reg_test_root = ""
			plat.file_delete(fmt.tprintf("%s\\Temp\\newtpad-uninstall-%d.exe", root, plat.process_id()))
			plat.file_delete(p.exe)
			plat.exe_cleanup_beside(p.exe)
			plat.dir_remove(p.dir)
			plat.file_delete(p.start_menu)
			plat.file_delete(fmt.tprintf("%s\\settings.txt", p.data))
			for d in ([]string{"\\Roaming\\Newtpad", "\\Roaming", "\\Programs", "\\Local", "\\Temp", ""}) {plat.dir_remove(fmt.tprintf("%s%s", root, d))}
		}
		// What the user's machine already has: a PATH (expandable), an Inno install
		// of this same folder, and another program in .txt's Open with list.
		ORIG_PATH :: `%SystemRoot%;C:\Tools`
		plat.reg_set_sz(INSTALL_ENV_KEY, "Path", ORIG_PATH, true)
		plat.reg_set_sz(INSTALL_INNO_KEY, "InstallLocation", p.dir)
		plat.reg_set_sz(INSTALL_INNO_KEY, "DisplayName", "Newtpad")
		plat.reg_create_key(fmt.tprintf(`%s\.txt\OpenWithList\other.exe`, INSTALL_CLASSES))

		self_bytes, sok := plat.file_read_all(plat.exe_path(), context.allocator)
		defer delete(self_bytes)
		it_chk(&bad, sok, "read this exe (the bytes the install copies)")

		fmt.println("-- install --")
		b0 := plat.install_broadcasts
		ok, why, warn := install_apply(p, self_bytes, NEWTPAD_VERSION)
		it_chk(&bad, ok && warn == "", fmt.tprintf("install_apply: ok (%q, warn %q)", why, warn))
		got, _ := plat.file_read_all(p.exe, context.temp_allocator)
		it_chk(&bad, string(got) == string(self_bytes), "the exe in the install folder is this exe, byte for byte")
		q := fmt.tprintf("\"%s\"", p.exe)
		v, _, _ := plat.reg_get_sz(INSTALL_APP_KEY + `\shell\open\command`, "")
		it_chk(&bad, v == fmt.tprintf("%s \"%%1\"", q), fmt.tprintf("open command: %s", v))
		v, _, _ = plat.reg_get_sz(INSTALL_APP_KEY + `\DefaultIcon`, "")
		it_chk(&bad, v == fmt.tprintf("%s,0", q), fmt.tprintf("icon: %s", v))
		v, _, _ = plat.reg_get_sz(INSTALL_APP_KEY, "FriendlyAppName")
		it_chk(&bad, v == "Newtpad", "FriendlyAppName")
		all_types, all_owl := true, true
		for ext in text_exts_list() {
			if _, _, has := plat.reg_get_sz(INSTALL_APP_KEY + `\SupportedTypes`, ext); !has {all_types = false}
			if !plat.reg_key_exists(fmt.tprintf(`%s\%s\OpenWithList\newtpad.exe`, INSTALL_CLASSES, ext)) {all_owl = false}
		}
		it_chk(&bad, all_types && all_owl, fmt.tprintf("every one of the %d extensions of text_exts.txt: SupportedTypes and OpenWithList", len(text_exts_list())))
		v, _, _ = plat.reg_get_sz(INSTALL_UNINSTALL_KEY, "UninstallString")
		it_chk(&bad, v == fmt.tprintf("%s --uninstall", q), fmt.tprintf("Apps entry runs: %s", v))
		v, _, _ = plat.reg_get_sz(INSTALL_UNINSTALL_KEY, "DisplayVersion")
		it_chk(&bad, v == NEWTPAD_VERSION, fmt.tprintf("Apps entry version: %s", v))
		v, _, _ = plat.reg_get_sz(INSTALL_UNINSTALL_KEY, "InstallLocation")
		it_chk(&bad, v == p.dir, "Apps entry location")
		env_var, expand, _ := plat.reg_get_sz(INSTALL_ENV_KEY, "Path")
		it_chk(&bad, env_var == strings.concatenate({ORIG_PATH, ";", p.dir}, context.temp_allocator) && expand, fmt.tprintf("PATH appended, still expandable: %q (%v)", env_var, expand))
		it_chk(&bad, !plat.reg_key_exists(INSTALL_INNO_KEY), "Inno's Apps entry for this folder is taken over (gone)")
		it_chk(&bad, plat.reg_key_exists(fmt.tprintf(`%s\.txt\OpenWithList\other.exe`, INSTALL_CLASSES)), "another program's Open with entry is left alone")
		lt := plat.shortcut_target(p.start_menu)
		it_chk(&bad, plat.path_same_file(lt, p.exe), fmt.tprintf("the Start menu shortcut starts the installed exe: %q", lt))
		it_chk(&bad, plat.install_broadcasts == b0 + 1, "the shell would be told once (counted, not sent, in a test)")

		fmt.println("-- install again: upgraded in place --")
		ok, why, _ = install_apply(p, self_bytes, NEWTPAD_VERSION)
		env_var, _, _ = plat.reg_get_sz(INSTALL_ENV_KEY, "Path")
		env_lower := strings.to_lower(env_var, context.temp_allocator)
		dir_lower := strings.to_lower(p.dir, context.temp_allocator)
		it_chk(&bad, ok && strings.count(env_lower, dir_lower) == 1, fmt.tprintf("a second install: ok, PATH holds the folder once (%q)", env_var))
		names, _ := plat.dir_entries(p.dir, context.temp_allocator)
		it_chk(&bad, len(names) == 2, fmt.tprintf("the folder holds the exe and the old one renamed aside, nothing else (%v)", names))
		plat.exe_cleanup_beside(p.exe)

		fmt.println("-- uninstall, keeping the data --")
		ok, why = install_remove(p, "", false)
		it_chk(&bad, ok, fmt.tprintf("install_remove: ok (%q)", why))
		env_var, expand, _ = plat.reg_get_sz(INSTALL_ENV_KEY, "Path")
		it_chk(&bad, env_var == ORIG_PATH && expand, fmt.tprintf("PATH is what it was: %q", env_var))
		it_chk(&bad, plat.reg_key_exists(fmt.tprintf(`%s\.txt\OpenWithList\other.exe`, INSTALL_CLASSES)), "the other program's .txt entry is still there")
		it_chk(&bad, !plat.reg_key_exists(fmt.tprintf(`%s\.log`, INSTALL_CLASSES)), "an extension key the install made, now empty, is gone")
		e1, _ := plat.path_exists(p.dir)
		e2, _ := plat.path_exists(p.start_menu)
		e3, _ := plat.path_exists(fmt.tprintf("%s\\settings.txt", p.data))
		it_chk(&bad, !e1 && !e2 && e3, fmt.tprintf("the install folder and the shortcut are gone; the data is kept (%v %v %v)", e1, e2, e3))
		// One plan, both directions: take away what the "machine" had before, and
		// nothing may be left but empty parent keys.
		plat.reg_delete_value(INSTALL_ENV_KEY, "Path")
		plat.reg_delete_tree(fmt.tprintf(`%s\.txt`, INSTALL_CLASSES))
		fake := it_fake_root()
		it_chk(&bad, !strings.contains(fake, "=") && !strings.contains(strings.to_lower(fake, context.temp_allocator), "newtpad"), fmt.tprintf("install then uninstall leaves no value and no Newtpad key:\n%s", fake))

		fmt.println("-- uninstall from the installed exe itself --")
		ok, why, _ = install_apply(p, self_bytes, NEWTPAD_VERSION)
		ok2, why2 := install_remove(p, p.exe, false)
		moved := fmt.tprintf("%s\\Temp\\newtpad-uninstall-%d.exe", root, plat.process_id())
		e1, _ = plat.path_exists(p.dir)
		e2, _ = plat.path_exists(moved)
		it_chk(&bad, ok && ok2 && !e1 && e2, fmt.tprintf("the running exe is moved to %%TEMP%% and the folder goes (%q %q)", why, why2))

		fmt.println("-- uninstall, asked to delete the data --")
		install_apply(p, self_bytes, NEWTPAD_VERSION)
		b1 := plat.install_broadcasts
		ok, why = install_remove(p, "", true)
		e3, _ = plat.path_exists(fmt.tprintf("%s\\settings.txt", p.data))
		it_chk(&bad, !ok && strings.contains(why, "settings were not deleted") && e3 && plat.install_broadcasts >= b1 + 1, fmt.tprintf("the data goes to the Recycle Bin -- which a test build refuses and counts, so the data is still here (%q)", why))

		fmt.println("-- a PATH that cannot be read as text is never rewritten (red-team REVISE 1) --")
		{
			RAW :: `C:\a;C:\b`
			multi := make([dynamic]u8, 0, 64, context.temp_allocator)
			for c in RAW {append(&multi, u8(c), 0)}
			append(&multi, 0, 0, 0, 0) // REG_MULTI_SZ: the string's NUL, then the list's
			REG_BINARY :: 3
			REG_MULTI_SZ :: 7
			for kind in ([]struct {
					name: string,
					typ:  u32,
				}{{"REG_MULTI_SZ", REG_MULTI_SZ}, {"REG_BINARY", REG_BINARY}}) {
				plat.reg_set_raw_for_test(INSTALL_ENV_KEY, "Path", kind.typ, multi[:])
				before_env := strings.clone(it_env_dump(), context.temp_allocator)
				_, _, rr := plat.reg_read_sz(INSTALL_ENV_KEY, "Path")
				it_chk(&bad, rr == .Failed, fmt.tprintf("%s: the read says Failed, not Missing or empty (%v)", kind.name, rr))
				iok, iwhy, iwarn := install_apply(p, self_bytes, NEWTPAD_VERSION)
				it_chk(&bad, iok && iwarn == INSTALL_PATH_UNREAD, fmt.tprintf("%s: install_apply installs and reports the PATH (%q, warn %q)", kind.name, iwhy, iwarn))
				it_chk(&bad, it_env_dump() == before_env, fmt.tprintf("%s: the value is unchanged after the install:\n%s", kind.name, it_env_dump()))
				rok, rwhy := install_remove(p, "", false)
				it_chk(&bad, !rok && rwhy == INSTALL_PATH_UNREAD && it_env_dump() == before_env, fmt.tprintf("%s: the uninstall leaves it too, and says so (%q)", kind.name, rwhy))
			}
			plat.reg_delete_value(INSTALL_ENV_KEY, "Path")
			// No PATH at all is not a failure: it is made.
			iok, _, iwarn := install_apply(p, self_bytes, NEWTPAD_VERSION)
			nv, _, _ := plat.reg_get_sz(INSTALL_ENV_KEY, "Path")
			it_chk(&bad, iok && iwarn == "" && nv == p.dir, fmt.tprintf("no PATH value: one is made with the folder (%q)", nv))
			install_remove(p, "", false)
		}

		fmt.println("-- the uninstall changes nothing when the exe cannot be removed --")
		{
			install_apply(p, self_bytes, NEWTPAD_VERSION)
			h := plat.file_hold_no_delete_for_test(p.exe)
			rok, rwhy := install_remove(p, "", false)
			plat.handle_close_for_test(h)
			it_chk(&bad, h != nil && !rok && plat.reg_key_exists(INSTALL_UNINSTALL_KEY) && plat.reg_key_exists(INSTALL_APP_KEY), fmt.tprintf("exe held open: refused, the Apps entry and the associations are still there (%q)", rwhy))
			install_remove(p, "", false)
		}

		fmt.println("-- Install runs on the worker, and its answer is a notice --")
		{
			app: App
			menu_init(&app.menu)
			app.settings = settings_default()
			install_run(&app)
			it_chk(&bad, app.update.th != nil && app.update.job == .Install, "install_run starts the update worker with the Install job (the UI thread does not install)")
			for update_running(&app.update) {time.sleep(5 * time.Millisecond)}
			update_poll(&app, nil)
			e, _ := plat.path_exists(p.exe)
			it_chk(&bad, e && app.notice_id == .Install_Done && app.notice_kind == .Success, fmt.tprintf("the worker installed it and the notice says so: %q", app.notice))
			// A newer installed version (the exe itself, not the Apps entry): refused
			// before any work.
			newer := if_exe_with_version({999, 0, 0})
			plat.file_write_atomic(p.exe, newer)
			delete(newer)
			install_run(&app)
			it_chk(&bad, app.update.th == nil && app.notice_kind == .Error && strings.contains(app.notice, "newer"), fmt.tprintf("a newer install: refused, no worker (%q)", app.notice))
			app_destroy(&app)
			install_remove(p, "", false)
		}

		after := it_real_state()
		it_chk(&bad, after == before, "NOTHING outside the test root changed: the real associations, Apps entries, environment, Start menu shortcut and installed exe read the same before and after")
		if after != before {fmt.printfln("before:\n%s\nafter:\n%s", before, after)}
		return bad
	}
}
