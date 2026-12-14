// Layer: program -- the built-in installer (installer/updater spec §7, HANDOFF
// §6ez). newtpad.exe is its own installer: started from outside the install
// folder it offers to install; `newtpad.exe --uninstall` (the Apps entry) removes
// what the install made.
//
// Per user, no admin, HKCU only. The install folder is install.ps1's and the
// .iss's (%LOCALAPPDATA%\Newtpad), so every existing install is upgraded in place.
//
// ONE PLAN, BOTH DIRECTIONS. install_plan lists every registry key and value;
// install_apply writes it and install_remove deletes the same list. installtest
// checks that install-then-remove leaves the (fake) registry root empty, so a
// value added to one direction only fails a test.
//
// In a test build every registry and file operation here refuses unless the test
// set its own root (plat.reg_test_root, g_install_test_on): no test can reach the
// owner's associations, Apps list, PATH, Start menu or installed exe.
package main

import "core:fmt"
import "core:os"
import "core:strings"
import base "src:base"
import plat "src:platform"

INSTALL_APP_KEY :: `Software\Classes\Applications\newtpad.exe`
INSTALL_CLASSES :: `Software\Classes`
INSTALL_UNINSTALL_KEY :: `Software\Microsoft\Windows\CurrentVersion\Uninstall\Newtpad`
// The .iss's entry (its AppId). Taken over -- deleted -- when it names our folder,
// so an Inno install is not listed twice in Settings > Apps.
INSTALL_INNO_KEY :: `Software\Microsoft\Windows\CurrentVersion\Uninstall\{CB1E9F26-70CC-4798-84BB-53631ED6BBDB}_is1`
INSTALL_ENV_KEY :: `Environment`
INSTALL_PUBLISHER :: "Wyatt Guethlein"
// The uninstall mode's one argument. main() reads it before anything else.
INSTALL_UNINSTALL_ARG :: "--uninstall"
// install.ps1's one argument: install this exe with no window (install_cli_main).
INSTALL_INSTALL_ARG :: "--install"

Install_Paths :: struct {
	dir:        string, // %LOCALAPPDATA%\Newtpad
	exe:        string, // dir\newtpad.exe
	start_menu: string, // ...\Start Menu\Programs\Newtpad.lnk
	data:       string, // %APPDATA%\Newtpad: settings, themes, the session
	trash:      string, // where a running exe is moved to by the uninstall (%TEMP%)
}

when NEWTPAD_TESTS {
	g_install_test_on: bool
	g_install_test_paths: Install_Paths
}

// Where the install goes. ok=false: unknown -- and, in a test build, always,
// unless installtest set its own (temp) paths.
install_paths :: proc() -> (p: Install_Paths, ok: bool) {
	when NEWTPAD_TESTS {
		if !g_install_test_on {return {}, false}
		return g_install_test_paths, true
	}
	local := plat.folder_local_appdata()
	progs := plat.folder_start_menu_programs()
	roam := plat.folder_roaming_appdata()
	tmp := os.get_env("TEMP", context.temp_allocator)
	if local == "" || progs == "" || roam == "" {return {}, false}
	p.dir = fmt.tprintf("%s\\Newtpad", local)
	p.exe = fmt.tprintf("%s\\newtpad.exe", p.dir)
	p.start_menu = fmt.tprintf("%s\\Newtpad.lnk", progs)
	p.data = fmt.tprintf("%s\\Newtpad", roam)
	p.trash = tmp if tmp != "" else local
	return p, true
}

// --- the plan ------------------------------------------------------------------

Reg_Kind :: enum u8 {
	Key, // a bare key (an OpenWithList entry)
	Sz,
	Dword,
}

Reg_Op :: struct {
	key:   string,
	name:  string, // "" = the key's default value
	kind:  Reg_Kind,
	sz:    string,
	dword: u32,
	owner: string, // the key whose whole tree the uninstall deletes for this op
	prune: bool, // after deleting `owner`, delete its parents while empty, up to Software\Classes
}

// Every registry write the install makes, for this exe path and version.
// Temp-allocated. The retired install.ps1 registration and newtpad.iss wrote the same keys.
install_plan :: proc(p: Install_Paths, version: string) -> []Reg_Op {
	ops := make([dynamic]Reg_Op, 0, 96, context.temp_allocator)
	q := fmt.tprintf("\"%s\"", p.exe)
	add :: proc(ops: ^[dynamic]Reg_Op, op: Reg_Op) {append(ops, op)}
	app :: INSTALL_APP_KEY
	add(&ops, {key = app, name = "FriendlyAppName", kind = .Sz, sz = "Newtpad", owner = app})
	add(&ops, {key = app + `\shell\open\command`, kind = .Sz, sz = fmt.tprintf("%s \"%%1\"", q), owner = app})
	add(&ops, {key = app + `\DefaultIcon`, kind = .Sz, sz = fmt.tprintf("%s,0", q), owner = app})
	for ext in text_exts_list() {
		add(&ops, {key = app + `\SupportedTypes`, name = ext, kind = .Sz, sz = "", owner = app})
		owl := fmt.tprintf(`%s\%s\OpenWithList\newtpad.exe`, INSTALL_CLASSES, ext)
		add(&ops, {key = owl, kind = .Key, owner = owl, prune = true})
	}
	un :: INSTALL_UNINSTALL_KEY
	size_kb: u32 = 0
	if b, ok := plat.file_read_all(p.exe, context.temp_allocator); ok {size_kb = u32((len(b) + 1023) / 1024)}
	add(&ops, {key = un, name = "DisplayName", kind = .Sz, sz = "Newtpad", owner = un})
	add(&ops, {key = un, name = "DisplayVersion", kind = .Sz, sz = version, owner = un})
	add(&ops, {key = un, name = "Publisher", kind = .Sz, sz = INSTALL_PUBLISHER, owner = un})
	add(&ops, {key = un, name = "DisplayIcon", kind = .Sz, sz = fmt.tprintf("%s,0", q), owner = un})
	add(&ops, {key = un, name = "InstallLocation", kind = .Sz, sz = p.dir, owner = un})
	add(&ops, {key = un, name = "UninstallString", kind = .Sz, sz = fmt.tprintf("%s %s", q, INSTALL_UNINSTALL_ARG), owner = un})
	add(&ops, {key = un, name = "NoModify", kind = .Dword, dword = 1, owner = un})
	add(&ops, {key = un, name = "NoRepair", kind = .Dword, dword = 1, owner = un})
	add(&ops, {key = un, name = "EstimatedSize", kind = .Dword, dword = size_kb, owner = un})
	return ops[:]
}

// --- PATH (pure) -----------------------------------------------------------------

@(private = "file")
path_entry_same :: proc(a, b: string) -> bool {
	return strings.equal_fold(strings.trim_right(strings.trim_space(a), `\`), strings.trim_right(strings.trim_space(b), `\`))
}

// `cur` with `dir` appended, unless it is there already (case-insensitive,
// trailing `\` ignored). Empty entries are kept as they were.
install_path_add :: proc(cur, dir: string) -> (out: string, changed: bool) {
	for e in strings.split(cur, ";", context.temp_allocator) {
		if path_entry_same(e, dir) {return cur, false}
	}
	t := strings.trim_right(cur, ";")
	if t == "" {return dir, true}
	return strings.concatenate({t, ";", dir}, context.temp_allocator), true
}

// `cur` without any entry equal to `dir`.
install_path_remove :: proc(cur, dir: string) -> (out: string, changed: bool) {
	kept := make([dynamic]string, 0, 16, context.temp_allocator)
	for e in strings.split(cur, ";", context.temp_allocator) {
		if path_entry_same(e, dir) {
			changed = true
			continue
		}
		append(&kept, e)
	}
	if !changed {return cur, false}
	return strings.join(kept[:], ";", context.temp_allocator), true
}

// --- install / remove ----------------------------------------------------------

// Why the PATH was left alone (a literal for the notice).
INSTALL_PATH_UNREAD :: "your PATH was not changed, because Windows could not read it as text"

// Install `self_bytes` (this exe's own bytes) at p.exe and register it. Returns
// ok, or a plain reason (a literal: this runs on the worker). `warn` is a part
// that was skipped while the rest succeeded (the PATH). Safe to run over an
// existing install: the same folder, the same keys, overwritten; a running
// installed copy is renamed aside.
install_apply :: proc(p: Install_Paths, self_bytes: []u8, version: string) -> (ok: bool, why: string, warn: string) {
	if !plat.install_allowed() {return false, "this build may not install", ""}
	plat.dir_create(p.dir) // "already exists" is fine
	if r := plat.exe_replace(p.exe, self_bytes); r != .Ok {
		base.log_warn("install: exe_replace %s -> %v", p.exe, r)
		if plat.replace_result_kept_old(r) {return false, "Newtpad could not be copied to its folder, and the copy that was there could not be put back. The old copy is kept in the same folder", ""}
		return false, "Newtpad could not be copied to its folder", ""
	}
	for op in install_plan(p, version) {
		w: bool
		switch op.kind {
		case .Key:
			w = plat.reg_create_key(op.key)
		case .Sz:
			w = plat.reg_set_sz(op.key, op.name, op.sz)
		case .Dword:
			w = plat.reg_set_dword(op.key, op.name, op.dword)
		}
		if !w {
			base.log_warn("install: could not write %s [%s]", op.key, op.name)
			return false, "Windows refused a registry entry", ""
		}
	}
	// The user PATH, its type kept (REG_EXPAND_SZ stays expandable). Written
	// only from a value that was READ, or that does not exist: a value that
	// exists and could not be read (another type, a race, bad text) is left
	// exactly as it is, and the user is told (red-team REVISE 1).
	cur, expand, res := plat.reg_read_sz(INSTALL_ENV_KEY, "Path")
	switch res {
	case .Ok, .Missing:
		if next, changed := install_path_add(cur, p.dir); changed {
			if !plat.reg_set_sz(INSTALL_ENV_KEY, "Path", next, expand) {return false, "Windows refused the PATH entry", ""}
		}
	case .Failed:
		base.log_warn("install: the user PATH could not be read; it was not changed")
		warn = INSTALL_PATH_UNREAD
	}
	// An Inno Setup install of this same folder: its Apps entry is ours now.
	if loc, _, has := plat.reg_get_sz(INSTALL_INNO_KEY, "InstallLocation"); has && plat.path_same_file(loc, p.dir) {
		plat.reg_delete_tree(INSTALL_INNO_KEY)
	}
	if !plat.shortcut_create(p.start_menu, p.exe, p.dir, "Newtpad") {
		base.log_warn("install: no Start menu shortcut at %s", p.start_menu)
		return false, "the Start menu shortcut could not be made", warn
	}
	plat.install_notify_shell()
	base.log_info("install: Newtpad %s installed at %s", version, p.exe)
	return true, "", warn
}

// Remove everything install_apply made. `running` is this process's exe: if it
// is the installed one it is moved to p.trash (it cannot be deleted while it
// runs). `delete_data`: also send p.data to the Recycle Bin. Never a recursive
// delete of the install folder: only the files Newtpad put there.
//
// The exe goes FIRST (red-team recommendation 8): if it cannot be moved or
// deleted, nothing else is touched and the install still works. The moved exe
// in %TEMP% is not deleted here (it is this process); Windows' temp clean-up
// removes it, and so does the next start of any Newtpad (update_cleanup).
install_remove :: proc(p: Install_Paths, running: string, delete_data: bool) -> (ok: bool, why: string) {
	if !plat.install_allowed() {return false, "this build may not uninstall"}
	if running != "" && plat.path_same_file(running, p.exe) {
		dest := fmt.tprintf("%s\\newtpad-uninstall-%d.exe", p.trash, plat.process_id())
		plat.file_delete(dest)
		if !plat.file_move(p.exe, dest) {return false, "Newtpad's file could not be removed, so nothing was changed"}
	} else if e, _ := plat.path_exists(p.exe); e && !plat.file_delete(p.exe) {
		return false, "Newtpad's file could not be removed, so nothing was changed"
	}
	ok = true
	owners := make(map[string]bool, 64, context.temp_allocator)
	for op in install_plan(p, NEWTPAD_VERSION) {
		if op.owner in owners {continue}
		owners[op.owner] = true
		if !plat.reg_delete_tree(op.owner) {
			ok, why = false, "Windows refused to remove a registry entry"
			continue
		}
		if op.prune {
			// Software\Classes\.ext\OpenWithList, then Software\Classes\.ext, while
			// empty. A key with anything else in it stays.
			k := op.owner
			for {
				cut := strings.last_index_byte(k, '\\')
				if cut < 0 {break}
				k = k[:cut]
				if k == INSTALL_CLASSES || !plat.reg_delete_if_empty(k) {break}
			}
		}
	}
	// PATH: only from a value that was read (as at install).
	cur, expand, res := plat.reg_read_sz(INSTALL_ENV_KEY, "Path")
	switch res {
	case .Ok:
		if next, changed := install_path_remove(cur, p.dir); changed {
			if !plat.reg_set_sz(INSTALL_ENV_KEY, "Path", next, expand) {ok, why = false, "Windows refused to change PATH"}
		}
	case .Missing:
	case .Failed:
		ok, why = false, INSTALL_PATH_UNREAD
	}
	plat.file_delete(p.start_menu)
	plat.exe_cleanup_beside(p.exe) // nothing: the exe is gone, and the cleanup never runs without one
	for f in ([]string{"newtpad.exe.previous", "LICENSE.txt", "unins000.exe", "unins000.dat"}) {plat.file_delete(fmt.tprintf("%s\\%s", p.dir, f))}
	// Files an update left beside the exe: .old-*, .new, .bad.
	if names, dok := plat.dir_entries(p.dir, context.temp_allocator); dok {
		for n in names {
			l := strings.to_lower(n, context.temp_allocator)
			if strings.has_prefix(l, "newtpad.exe.old-") || l == "newtpad.exe.new" || l == "newtpad.exe.bad" {plat.file_delete(fmt.tprintf("%s\\%s", p.dir, n))}
		}
	}
	plat.dir_remove(p.dir) // only when empty: a folder with the user's own files stays
	if delete_data {
		if e, _ := plat.path_exists(p.data); e && !plat.folder_recycle(p.data) {ok, why = false, "your settings were not deleted"}
	}
	plat.install_notify_shell()
	return
}

// --- the offer (main thread) ------------------------------------------------------

// Should Newtpad offer to install at start? Pure (installtest drives it).
// `installed` is the Apps entry's DisplayVersion ("" when there is none).
install_offer_due :: proc(from_install_dir, declined: bool, installed, running: string) -> bool {
	if from_install_dir || declined {return false}
	if installed == "" {return true}
	return !install_would_downgrade(installed, running)
}

// Is the installed version newer than this one? Pure. An entry that cannot be
// read is not "newer": installing over it is the safe side.
install_would_downgrade :: proc(installed, running: string) -> bool {
	if installed == "" {return false}
	ia, ib, ic, iok := version_parse(installed)
	ra, rb, rc, rok := version_parse(running)
	if !iok || !rok {return false}
	return base.release_version_newer({ia, ib, ic}, {ra, rb, rc})
}

// Is this process the installed exe?
install_is_self :: proc(p: Install_Paths) -> bool {
	return plat.path_same_file(plat.exe_path(), p.exe)
}

// Does About show the Install row? Asked every frame the sheet draws, so the
// answer (a path compare with two file-system lookups) is computed once per
// process: the exe does not move, and the install folder does not either.
// False in a test build unless installtest set its paths.
@(private = "file")
install_offerable_cache: enum u8 {
	Unknown,
	Yes,
	No,
}

install_offerable :: proc() -> bool {
	if install_offerable_cache == .Unknown {
		p, ok := install_paths()
		install_offerable_cache = .Yes if ok && !install_is_self(p) else .No
	}
	return install_offerable_cache == .Yes
}

// At start, the primary, after the window exists. Never in a test build.
install_offer_at_start :: proc(app: ^App) {
	when NEWTPAD_TESTS {return}
	p, ok := install_paths()
	if !ok {return}
	installed, _, _ := plat.reg_get_sz(INSTALL_UNINSTALL_KEY, "DisplayVersion")
	if !install_offer_due(install_is_self(p), update_state_load().install_declined, installed, NEWTPAD_VERSION) {return}
	notice_post(app, "Install Newtpad on this PC? It adds Newtpad to the Start menu and to Open with.", .Info, .Install_Offer, {{"Install", .Install_Newtpad, ""}, {"Don't ask again", .Install_Decline, ""}})
}

// "Install" (the notice, About, the palette). The quick checks here; the work
// on the update worker (install_job_run), its answer in install_poll.
install_run :: proc(app: ^App) {
	p, ok := install_paths()
	if !ok {
		notice_error(app, "Could not install: Newtpad could not find where to install.", .Install_Done)
		return
	}
	if install_is_self(p) {
		app_note(app, "This copy of Newtpad is the installed one.")
		return
	}
	// Never a downgrade by hand either (red-team recommendation 11).
	installed, _, _ := plat.reg_get_sz(INSTALL_UNINSTALL_KEY, "DisplayVersion")
	if install_would_downgrade(installed, NEWTPAD_VERSION) {
		notice_error(app, fmt.tprintf("Could not install: Newtpad %s is installed, and it is newer than this copy (%s).", installed, NEWTPAD_VERSION), .Install_Done)
		return
	}
	if !update_spawn_install(app) {
		app_note(app, "Newtpad is busy with an update. Try again in a moment.")
		return
	}
	app_note(app, "Installing Newtpad...")
}

// The install itself, on the update worker. Literals only cross back.
install_job_run :: proc() -> (ok: bool, why: string, warn: string) {
	p, pok := install_paths()
	if !pok {return false, "Newtpad could not find where to install", ""}
	bytes, rok := plat.file_read_all(plat.exe_path(), context.allocator)
	defer delete(bytes)
	if !rok {return false, "Newtpad could not read its own file", ""}
	return install_apply(p, bytes, NEWTPAD_VERSION)
}

// The worker's answer, once, on the main thread.
install_poll :: proc(app: ^App) {
	u := &app.update
	if !u.applied {
		notice_error(app, fmt.tprintf("Could not install: %s.", u.reason if u.reason != "" else "the install did not complete"), .Install_Done)
		return
	}
	if u.warn != "" {
		notice_error(app, fmt.tprintf("Newtpad is installed, but %s.", u.warn), .Install_Done)
		return
	}
	notice_post(app, "Newtpad is installed. Start it from the Start menu from now on.", .Success, .Install_Done)
}

// "Don't ask again".
install_decline :: proc(app: ^App) {
	st := update_state_load()
	st.install_declined = true
	update_state_save(st)
	app_note(app, "Newtpad will not offer to install again. Install it any time from Settings, About.")
}

// --- the script mode -----------------------------------------------------------------

// `newtpad.exe --install`, from install.ps1. The same install as the Install
// button, with no window and no question. Exit codes (install.ps1 reads them):
//   0 installed, 5 installed but the PATH was left alone (unreadable),
//   1 failed, 4 refused: a newer version is installed, 2 a test build.
// The reason is in the log (%APPDATA%\Newtpad\logs).
INSTALL_EXIT_PATH_SKIPPED :: 5
INSTALL_EXIT_NEWER :: 4

install_cli_main :: proc() -> int {
	when NEWTPAD_TESTS {
		fmt.eprintln("newtpad: --install is not available in a test build")
		return 2
	}
	p, ok := install_paths()
	if !ok {return 1}
	if install_is_self(p) {return 0} // already the installed copy
	installed, _, _ := plat.reg_get_sz(INSTALL_UNINSTALL_KEY, "DisplayVersion")
	if install_would_downgrade(installed, NEWTPAD_VERSION) {
		base.log_warn("install: refused, %s is installed and newer than %s", installed, NEWTPAD_VERSION)
		return INSTALL_EXIT_NEWER
	}
	iok, why, warn := install_job_run()
	if !iok {
		base.log_error("install: failed: %s", why)
		return 1
	}
	if warn != "" {
		base.log_warn("install: %s", warn)
		return INSTALL_EXIT_PATH_SKIPPED
	}
	return 0
}

// --- the uninstall mode -------------------------------------------------------------

// `newtpad.exe --uninstall`, from Settings > Apps. Runs before the instance
// claim, with no window: message boxes only (spec §7.4). Returns the exit code.
uninstall_main :: proc() -> int {
	when NEWTPAD_TESTS {
		fmt.eprintln("newtpad: --uninstall is not available in a test build")
		return 2
	}
	TITLE :: "Remove Newtpad"
	p, ok := install_paths()
	if !ok || !install_is_self(p) {
		plat.message_info(TITLE, "This copy of Newtpad is not the installed one. Nothing was removed.")
		return 1
	}
	// The mutex is held by the primary only; a torn-off window lives in its own
	// process without it (red-team recommendation 7). Any Newtpad window counts.
	if plat.instance_running() || plat.instance_window_open() {
		plat.message_info(TITLE, "Close every Newtpad window first, then remove it again.")
		return 1
	}
	if !plat.message_yes_no(TITLE, "Remove Newtpad from this PC?") {return 0}
	data := plat.message_yes_no(TITLE, "Also delete your settings, themes and the text of tabs you did not save?\n\nThey go to the Recycle Bin. If Windows cannot put them there, it asks you before it deletes them.", true)
	rok, why := install_remove(p, plat.exe_path(), data)
	if !rok {
		plat.message_info(TITLE, fmt.tprintf("Newtpad was not removed completely: %s.", why))
		return 1
	}
	plat.message_info(TITLE, "Newtpad was removed.")
	return 0
}
