// Layer: program -- the built-in installer. newtpad.exe is its own installer: started from outside the install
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

import fmt "src:say"
import "core:strings"
import "core:thread"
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
	trash:      string, // %TEMP%: where the uninstall moves the running exe first (install_trash_dirs)
}

when NEWTPAD_TESTS {
	g_install_test_on: bool
	g_install_test_paths: Install_Paths
}

// Where the install goes. ok=false: unknown -- and, in a test build, always,
// unless installtest set its own (temp) paths.
@(optimization_mode = "favor_size")
install_paths :: proc() -> (p: Install_Paths, ok: bool) {
	when NEWTPAD_TESTS {
		if !g_install_test_on {return {}, false}
		return g_install_test_paths, true
	}
	tmp, _ := plat.env_read("TEMP") // "" when it is not set, or not readable
	return install_paths_from(plat.folder_local_appdata(), plat.folder_start_menu_programs(), plat.folder_roaming_appdata(), tmp)
}

// A LOOKUP THAT FAILS IS NEVER ANSWERED WITH ANOTHER FOLDER. The uninstall deletes
// by these paths, so there are all of them or none; %TEMP% alone may be missing
// (install_trash_dirs has two other places, and says so by leaving it empty).
install_paths_from :: proc(local, progs, roam, tmp: string) -> (p: Install_Paths, ok: bool) {
	p.dir = install_at(local, "Newtpad")
	p.exe = install_at(p.dir, "newtpad.exe")
	p.start_menu = install_at(progs, "Newtpad.lnk")
	p.data = install_at(roam, "Newtpad")
	p.trash = tmp
	if p.dir == "" || p.exe == "" || p.start_menu == "" || p.data == "" {return {}, false}
	return p, true
}

// `dir\name`, or "" when one of them is missing or there is no memory for it: a
// path that is cut short can name something else.
@(private = "file")
@(optimization_mode = "favor_size")
install_at :: #force_no_inline proc(dir, name: string) -> string {
	if dir == "" || name == "" {return ""}
	s, err := strings.concatenate({dir, "\\", name}, context.temp_allocator)
	return "" if err != nil else s
}

// May this install, or this uninstall, work on `p`? Asked before anything is
// changed. Every folder is known and a full path. And a test build works on the
// test's own folders only, whatever the test says: never on those of the person at
// this PC.
@(optimization_mode = "favor_size")
install_may :: proc(p: Install_Paths) -> bool {
	if !plat.install_allowed() {return false}
	for s in ([]string{p.dir, p.exe, p.start_menu, p.data}) {
		if !install_full_path(s) {return false}
	}
	when NEWTPAD_TESTS {
		for s in ([]string{p.dir, p.exe, p.start_menu, p.data, p.trash}) {
			if s != "" && !install_test_inside(s) {return false}
		}
	}
	return true
}

@(private = "file")
install_full_path :: proc(s: string) -> bool {
	if len(s) < 4 {return false}
	c := s[0] | 32
	return (c >= 'a' && c <= 'z' && s[1] == ':' && s[2] == '\\') || (s[0] == '\\' && s[1] == '\\')
}

when NEWTPAD_TESTS {
	// Inside the scratch folder of this test process; or the one other place a test
	// makes, on another drive: `if-trash-<pid>` beside this exe.
	install_test_inside :: proc(s: string) -> bool {
		below :: proc(s, dir: string) -> bool {
			return dir != "" && len(s) > len(dir) && strings.equal_fold(s[:len(dir)], dir) && s[len(dir)] == '\\'
		}
		if strings.contains(s, "..") {return false}
		scratch, state := plat.env_read("NEWTPAD_SESSION_DIR")
		if state == .Set && below(s, scratch) {return true}
		exe := plat.exe_path()
		cut := base.find_last_byte(exe, '\\')
		return cut > 0 && strings.equal_fold(s, fmt.tprintf("%s\\if-trash-%d", exe[:cut], plat.process_id()))
	}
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
@(optimization_mode = "favor_size")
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
	add(&ops, {key = un, name = "Publisher", kind = .Sz, sz = INSTALL_PUBLISHER, owner = un})
	add(&ops, {key = un, name = "DisplayIcon", kind = .Sz, sz = fmt.tprintf("%s,0", q), owner = un})
	add(&ops, {key = un, name = "InstallLocation", kind = .Sz, sz = p.dir, owner = un})
	add(&ops, {key = un, name = "UninstallString", kind = .Sz, sz = fmt.tprintf("%s %s", q, INSTALL_UNINSTALL_ARG), owner = un})
	add(&ops, {key = un, name = "NoModify", kind = .Dword, dword = 1, owner = un})
	add(&ops, {key = un, name = "NoRepair", kind = .Dword, dword = 1, owner = un})
	add(&ops, {key = un, name = "EstimatedSize", kind = .Dword, dword = size_kb, owner = un})
	// The version LAST: a write that stops half way leaves the old one, and the
	// next start sees the difference and writes all of it again.
	add(&ops, {key = un, name = "DisplayVersion", kind = .Sz, sz = version, owner = un})
	return ops[:]
}

// Write the plan. False at the first value Windows refuses.
@(private = "file")
@(optimization_mode = "favor_size")
install_plan_write :: proc(p: Install_Paths, version: string) -> bool {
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
			return false
		}
	}
	return true
}

// --- the entry after an in-app update ---------------------------------------------
//
// The updater replaces the exe and nothing else, so Windows' Installed apps went
// on showing the version that was INSTALLED, and an older download compared itself
// with that old number and offered to install over the newer program.

// Does the Apps entry name another version than this exe, which is the installed
// one? Asked at start: one path compare and one registry read. No entry at all is
// not stale: a copy put in the folder by hand was never registered.
install_entry_stale :: proc(p: Install_Paths, running: string) -> bool {
	if running == "" || !plat.path_same_file(running, p.exe) {return false}
	v, _, res := plat.reg_read_sz(INSTALL_UNINSTALL_KEY, "DisplayVersion")
	return res == .Ok && v != NEWTPAD_VERSION
}

// Write the Apps entry and the file types again (on the update worker: some 90
// values, and the exe is read for its size). Never the PATH or the Start menu
// shortcut: a user who took those away does not get them back with an update.
install_entry_refresh :: proc() {
	p, ok := install_paths()
	if !ok || !plat.install_allowed() {return}
	if install_plan_write(p, NEWTPAD_VERSION) {
		base.log_info("install: the Installed apps entry now says %s", NEWTPAD_VERSION)
	} else {
		base.log_warn("install: the Installed apps entry could not be written; the next start tries again")
	}
}

// The version that is installed, "" for none: the installed exe's own, because
// that is what an install would replace. The Apps entry answers only when the exe
// is there and has no version to read. Temp-allocated.
@(optimization_mode = "favor_size")
install_installed_version :: proc(p: Install_Paths) -> string {
	if e, is_dir := plat.path_exists(p.exe); !e || is_dir {return ""}
	if v, ok := plat.exe_file_version(p.exe); ok {return fmt.tprintf("%d.%d.%d", v[0], v[1], v[2])}
	v, _, _ := plat.reg_get_sz(INSTALL_UNINSTALL_KEY, "DisplayVersion")
	return v
}

// --- PATH (pure) -----------------------------------------------------------------

@(private = "file")
@(optimization_mode = "favor_size")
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

// Why nothing was done at all (install_may).
INSTALL_FOLDERS_UNKNOWN :: "Windows did not name all of the folders that Newtpad needs, so nothing was changed"
// Why the PATH was left alone (a literal for the notice).
INSTALL_PATH_UNREAD :: "your PATH was not changed, because Windows could not read it as text"

// Install `self_bytes` (this exe's own bytes) at p.exe and register it. Returns
// ok, or a plain reason (a literal: this runs on the worker). `warn` is a part
// that was skipped while the rest succeeded (the PATH). Safe to run over an
// existing install: the same folder, the same keys, overwritten; a running
// installed copy is renamed aside.
install_apply :: proc(p: Install_Paths, self_bytes: []u8, version: string) -> (ok: bool, why: string, warn: string) {
	if !install_may(p) {return false, INSTALL_FOLDERS_UNKNOWN, ""}
	plat.dir_create(p.dir) // "already exists" is fine
	if r := plat.exe_replace(p.exe, self_bytes); r != .Ok {
		base.log_warn("install: exe_replace %s -> %v", p.exe, r)
		if plat.replace_result_kept_old(r) {return false, "Newtpad could not be copied to its folder, and the copy that was there could not be put back. The old copy is kept in the same folder", ""}
		return false, "Newtpad could not be copied to its folder", ""
	}
	if !install_plan_write(p, version) {return false, "Windows refused a registry entry", ""}
	// The user PATH, its type kept (REG_EXPAND_SZ stays expandable). Written
	// only from a value that was READ, or that does not exist: a value that
	// exists and could not be read (another type, a race, bad text) is left
	// exactly as it is, and the user is told.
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

INSTALL_TRASH_PREFIX :: "newtpad-uninstall-"

// Where the uninstall may move its own running exe, in the order it tries. A
// running exe cannot be deleted, only renamed, and a rename cannot leave the
// drive: with %TEMP% on another drive the first try fails, and before the other
// two were here Newtpad could not be removed at all on such a PC. The second is
// where Windows keeps temporary files by default, on the drive of the install; that
// is where %TEMP% points on most PCs, and then it is in the list once.
@(optimization_mode = "favor_size")
install_trash_dirs :: proc(p: Install_Paths) -> [3]string {
	cut := base.find_last_byte(p.dir, '\\')
	if cut < 0 {return {p.trash, "", ""}}
	local := p.dir[:cut]
	second := install_at(local, "Temp")
	if p.trash != "" && plat.path_same_file(p.trash, second) {second = ""}
	return {p.trash, second, local}
}

// Delete the exe an earlier uninstall moved away, in every place it can be. Only
// the exact name install_remove gives, and only a file. Never in a test build unless
// the test set its own paths.
install_trash_sweep :: proc(p: Install_Paths) -> (n: int) {
	for dir in install_trash_dirs(p) {
		if dir == "" {continue}
		// %TEMP% may well be a link to another drive; the name says that it is ours.
		found, _ := plat.dir_files(dir, INSTALL_TRASH_PREFIX + "*.exe", true)
		for e in found {
			num := e.name[len(INSTALL_TRASH_PREFIX):len(e.name) - len(".exe")]
			digits := len(num) > 0
			for i in 0 ..< len(num) {if num[i] < '0' || num[i] > '9' {digits = false}}
			if digits && plat.exe_delete_left(install_at(dir, e.name)) {n += 1}
		}
	}
	return
}

// That clean-up at a start. %TEMP% can hold thousands of files, and a start waits
// for nothing: so on a thread of its own, once the first frame has been drawn.
@(private = "file")
g_install_sweep: enum u8 {
	None,
	Start, // no frame yet
	Drawn,
}

install_sweep_later :: proc() {g_install_sweep = .Start}

// Once per frame, before it is drawn (update_poll).
install_sweep_frame :: proc() {
	#partial switch g_install_sweep {
	case .Start:
		g_install_sweep = .Drawn
	case .Drawn:
		g_install_sweep = .None
		thread.create_and_start(proc() {if p, ok := install_paths(); ok {install_trash_sweep(p)}}, self_cleanup = true)
	}
}

// Remove everything install_apply made. `running` is this process's exe: if it
// is the installed one it is moved to p.trash (it cannot be deleted while it
// runs). `delete_data`: also send p.data to the Recycle Bin. Never a recursive
// delete of the install folder: only the files Newtpad put there.
//
// The exe goes FIRST: if it cannot be moved or
// deleted, nothing else is touched and the install still works. The moved exe
// is not deleted here (it is this process); the next start of any Newtpad
// removes it (install_trash_sweep), and Windows' temp clean-up can.
install_remove :: proc(p: Install_Paths, running: string, delete_data: bool) -> (ok: bool, why: string) {
	if !install_may(p) {return false, INSTALL_FOLDERS_UNKNOWN}
	if running != "" && plat.path_same_file(running, p.exe) {
		moved := false
		for dir in install_trash_dirs(p) {
			if dir == "" {continue}
			dest := install_at(dir, fmt.tprintf("%s%d.exe", INSTALL_TRASH_PREFIX, plat.process_id()))
			if dest == "" {continue}
			plat.file_delete(dest)
			if plat.file_move(p.exe, dest) {moved = true;break}
		}
		if !moved {return false, "Newtpad's file could not be removed, so nothing was changed"}
	} else if e, _ := plat.path_exists(p.exe); e && !plat.exe_delete_left(p.exe) {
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
				cut := base.find_last_byte(k, '\\')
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
	for f in ([]string{"newtpad.exe.previous", "LICENSE.txt", "unins000.exe", "unins000.dat"}) {plat.exe_delete_left(install_at(p.dir, f))}
	// Files an update left beside the exe.
	left, _ := plat.dir_files(p.dir, "newtpad.exe.*", true)
	for f in left {
		if plat.exe_leftover_suffix(strings.to_lower(f.name[len("newtpad.exe"):], context.temp_allocator)) {plat.exe_delete_left(install_at(p.dir, f.name))}
	}
	// The private copies of large files (session.odin spool_dir). No Newtpad runs,
	// so a copy here is what a power cut left, and the next start would delete it.
	spool := install_at(p.dir, "spool")
	copies, _ := plat.dir_files(spool, "spool-*")
	for f in copies {plat.file_delete(install_at(spool, f.name))}
	plat.dir_remove(spool) // only when empty, like the next line:
	plat.dir_remove(p.dir) // a folder with the user's own files stays
	if delete_data {
		if e, _ := plat.path_exists(p.data); e && !plat.folder_recycle(p.data) {ok, why = false, "your settings were not deleted"}
	}
	plat.install_notify_shell()
	return
}

// --- the offer (main thread) ------------------------------------------------------

// Should Newtpad offer to install at start? Pure (installtest drives it).
// `installed` is install_installed_version's answer ("" when there is none).
install_offer_due :: proc(from_install_dir, declined: bool, installed, running: string) -> bool {
	if from_install_dir || declined {return false}
	if installed == "" {return true}
	return !install_would_downgrade(installed, running)
}

// Is the installed version newer than this one? Pure. An entry that cannot be
// read is not "newer": installing over it is the safe side.
@(optimization_mode = "favor_size")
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
	installed := install_installed_version(p)
	if !install_offer_due(install_is_self(p), update_state_load().install_declined, installed, NEWTPAD_VERSION) {return}
	notice_post(app, "Install Newtpad on this PC? It adds Newtpad to the Start menu and to Open with.", .Info, .Install_Offer, {{"Install", .Install_Newtpad, ""}, {"Don't ask again", .Install_Decline, ""}})
}

// "Install" (the notice, About, the palette). The quick checks here; the work
// on the update worker (install_job_run), its answer in install_poll.
@(optimization_mode = "favor_size")
install_run :: proc(app: ^App) {
	p, ok := install_paths()
	if !ok {
		notice_error(app, "Could not install: Newtpad could not find where to install.", .Install_Done)
		return
	}
	if install_is_self(p) {
		app_note_program(app, "This copy of Newtpad is the installed one.")
		return
	}
	// Never a downgrade by hand either.
	installed := install_installed_version(p)
	if install_would_downgrade(installed, NEWTPAD_VERSION) {
		notice_error(app, fmt.tprintf("Could not install: Newtpad %s is installed, and it is newer than this copy (%s).", installed, NEWTPAD_VERSION), .Install_Done)
		return
	}
	if !update_spawn_install(app) {
		app_note_program(app, "Newtpad is busy with an update. Try again in a moment.")
		return
	}
	app_note_program(app, "Installing Newtpad...")
}

// The install itself, on the update worker. Literals only cross back.
@(optimization_mode = "favor_size")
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
@(optimization_mode = "favor_size")
install_decline :: proc(app: ^App) {
	st := update_state_load()
	st.install_declined = true
	update_state_save(st)
	app_note_program(app, "Newtpad will not offer to install again. Install it any time from Settings, About.")
}

// --- the script mode -----------------------------------------------------------------

// `newtpad.exe --install`, from install.ps1. The same install as the Install
// button, with no window and no question. Exit codes (install.ps1 reads them):
//   0 installed, 5 installed but the PATH was left alone (unreadable),
//   1 failed, 4 refused: a newer version is installed, 2 a test build.
// The reason is in the log (%APPDATA%\Newtpad\logs).
INSTALL_EXIT_PATH_SKIPPED :: 5
INSTALL_EXIT_NEWER :: 4

@(optimization_mode = "favor_size")
install_cli_main :: proc() -> int {
	when NEWTPAD_TESTS {
		fmt.eprintln("newtpad: --install is not available in a test build")
		return 2
	}
	p, ok := install_paths()
	if !ok {return 1}
	if install_is_self(p) {return 0} // already the installed copy
	installed := install_installed_version(p)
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
// claim, with no window: message boxes only. Returns the exit code.
@(optimization_mode = "favor_size")
uninstall_main :: proc() -> int {
	when NEWTPAD_TESTS {
		fmt.eprintln("newtpad: --uninstall is not available in a test build")
		return 2
	}
	return uninstall_run(plat.exe_path(), {
		// The mutex is held by the primary only; a torn-off window lives in its own
		// process without it. Any Newtpad window counts.
		open   = proc() -> bool {return plat.instance_running() || plat.instance_window_open()},
		yes_no = plat.message_yes_no,
		tell   = plat.message_info,
	})
}

// Everything the uninstall asks of the world outside it, so that installfaketest can
// give the answers.
Uninstall_World :: struct {
	open:   proc() -> bool, // is a Newtpad window open?
	yes_no: proc(title, text: string, default_no := false) -> bool,
	tell:   proc(title, text: string),
}

// The uninstall from its first question to its last word. `running` is this
// process's exe. Nothing is changed before a Yes.
uninstall_run :: proc(running: string, w: Uninstall_World) -> int {
	TITLE :: "Remove Newtpad"
	p, ok := install_paths()
	if !ok || !plat.path_same_file(running, p.exe) {
		w.tell(TITLE, "This copy of Newtpad is not the installed one. Nothing was removed.")
		return 1
	}
	if w.open() {
		w.tell(TITLE, "Close every Newtpad window first, then remove it again.")
		return 1
	}
	if !w.yes_no(TITLE, uninstall_question()) {return 0}
	data := w.yes_no(TITLE, uninstall_data_question(p), true)
	rok, why := install_remove(p, running, data)
	if !rok {
		w.tell(TITLE, fmt.tprintf("Newtpad was not removed%s: %s.", "" if strings.has_suffix(why, "nothing was changed") else " completely", why))
		return 1
	}
	w.tell(TITLE, uninstall_done_text(p))
	return 0
}

// --- what the uninstall says ----------------------------------------------------------

uninstall_question :: proc() -> string {
	return "Remove Newtpad from this PC?\n\nThis removes the program and its entries in the Start menu, in Open with and in PATH. Your files stay where they are."
}

@(private = "file")
uninstall_has_key :: proc(p: Install_Paths) -> bool {
	e, _ := plat.path_exists(fmt.tprintf("%s\\license.txt", p.data))
	return e
}

// The second question. One folder holds everything Newtpad keeps, so one answer
// decides about all of it, and the question names all of it: a buyer who said
// yes to "settings and themes" lost the license key with them. The key first;
// it is named only when there is one.
uninstall_data_question :: proc(p: Install_Paths) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "Also delete everything Newtpad keeps in this folder?\n\n")
	strings.write_string(&b, p.data)
	strings.write_string(&b, "\n\nIt holds:\n")
	if uninstall_has_key(p) {strings.write_string(&b, "- your license key (keep the email that it came in)\n")}
	strings.write_string(&b, "- the text of tabs you did not save, and recovered texts\n")
	strings.write_string(&b, "- settings, shortcuts, color rules, themes and language files\n")
	strings.write_string(&b, "- the lists of recent and closed files\n")
	strings.write_string(&b, "- logs and crash reports\n")
	strings.write_string(&b, "\nIf you choose Yes, the folder goes to the Recycle Bin. If Windows cannot put it there, it asks you before it deletes it.\n")
	strings.write_string(&b, "If you choose No, the folder stays, and Newtpad uses it again if you install it later.")
	return strings.to_string(b)
}

// The last message, from what is on the disk now: what is still there, and where.
uninstall_done_text :: proc(p: Install_Paths) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "Newtpad was removed.")
	if e, _ := plat.path_exists(p.data); e {
		what := "Your license key, your settings and the text of tabs you did not save" if uninstall_has_key(p) else "Your settings and the text of tabs you did not save"
		fmt.sbprintf(&b, "\n\n%s are still in this folder:\n%s", what, p.data)
	}
	if e, _ := plat.path_exists(p.dir); e {
		fmt.sbprintf(&b, "\n\nThis folder is still there. Delete it if you do not need what is in it:\n%s", p.dir)
	}
	return strings.to_string(b)
}
