// Layer: program — session restore. On a bare launch we reopen the tabs from the
// last run (paths + caret/scroll/wrap), and for unsaved/untitled buffers we
// restore their content from crash-safe backups. Everything lives under
// %APPDATA%\Newtpad\. Save is atomic (temp + rename via file_write_atomic) and
// referenced backups always exist before session.txt points at them, so a crash
// mid-save never leaves a dangling reference (it may leave a harmless stale
// backup, cleaned on the next save / by the *.tmp sweep).
//
// The metadata format is one simple line per tab (hand-rolled, no dependency):
//   newtpad-session 1
//   active <index>
//   <cursor> <anchor> <top> <wrap> <enc> <backupIndex|-1> <path...>
// The path is the rest of the line (may contain spaces); -1 backup = clean tab.
// Lines of fewer than six fields are no tabs, and every build skips them: `seq` (the
// sequence, emergency.odin) and `order` (session_txt_make).
//
// Every later format APPENDS fields ahead of the path and bumps the version;
// the reader keeps a tolerant ladder so a session written by any older build
// still restores (see session_restore's per-version field counts). Format 5's
// field is the bookmark list.
//
// The markdown preview's PIXEL scroll offset (doc.md_top, the UI design 9.1 item 4)
// is deliberately NOT a field here, and the format is NOT bumped for it.
// `top` is the editor's line and the preview is DERIVED from it on the first
// frame after restore, by the same block map 9.4's Split sync uses -- so a
// restored preview lands at the top of the block the saved line is in, which is
// where the saved line is. Persisting the pixels instead would mean restoring a
// sub-block offset into a layout whose block heights depend on the window size,
// the type scale and the theme, none of which the session records: the same
// number would mean a different place. This way there is no migration and no
// saved position to lose.
package main

import fmt "src:say"
import filepath "src:pathname"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"
import base "src:base"
import plat "src:platform"

// How many tabs a start opens again, and how many texts from the Recovered folder. An
// unsaved text is never held back by it, on the way out or in. It was 64 until 0.143.7.
MAX_SESSION_TABS :: 1000

// The limit of the builds before, and what it means for the order in session.txt
// (session_txt_make).
SESSION_TABS_OLD :: 64

// Bookmarks persisted per tab (format 5). A cap, not because anyone will hit it
// -- every bookmark is one deliberate Ctrl+F2 -- but because this field is the
// first unbounded-length thing in a session line, and session.txt is rewritten
// on a ~2 s autosave timer. A run of the whole file bookmarked by some future
// "bookmark all matches" command would otherwise put a megabyte on that timer.
// Beyond the cap the extras are simply not written; the tab still restores.
SESSION_BOOKMARKS_MAX :: 256

// Largest buffer we snapshot into a crash-safe backup. A backup is a full
// in-memory copy (pt_collect) plus a full write, on the main thread; for a
// multi-GB buffer that is several GB of transient allocation and a multi-GB
// write on the ~2 s autosave timer — a multi-second freeze and a real OOM-crash
// risk (the most likely cause of the reported "2 GB opened, then died quickly").
// Above this a dirty buffer is not backed up: the tab is still recorded (a saved
// file reopens from disk, the live buffer is untouched), and the status bar warns
// while it stays dirty. Streaming/off-thread serialize is the proper fix (owed).
BACKUP_MAX :: 128 * 1024 * 1024
// A variable, not the constant, only so windowclosetest can lower it and prove the
// questions without a 128 MB fixture. Nothing in the product writes it.
backup_max := BACKUP_MAX

// Whether a dirty buffer is too large to auto-back-up, so its unsaved edits are
// not crash-protected until saved. Surfaced in the status bar.
doc_backup_skipped :: proc(d: ^Document) -> bool {
	return d != nil && doc_unsaved(d) && d.pt.length > backup_max
}

// --- handing one tab to another window -------------------------------------
//
// The tab tear-off (ui_tabs.odin) moves a document to a NEW PROCESS, and a
// process boundary means the buffer has to be written down. A path alone is not
// enough: the tab may be dirty, or untitled and have no path at all, and losing
// the edits in the move would make the gesture a data-loss bug rather than a
// convenience.
//
// One FILE rather than a longer command line, and that is a decision. Everything
// needed to rebuild the document -- encoding, BOM, line ending, caret, scroll,
// path, bytes -- travels together, so argv stays five numbers and a filename and
// cannot silently lose a field to quoting. It is also the same shape session.txt
// already uses (a version line, a metadata line, then the payload), which means
// one reader idiom in this file rather than two.
//
//   newtpad-handover 1
//   <enc> <bom> <eol> <cursor> <top> <modified> <path...>
//   <raw buffer bytes, EMPTY for a clean tab that has a path>
//
// <modified> is doc_unsaved: 1 also for an unedited tab whose file is gone, which
// the receiving window could not reopen from disk.
//
// The path is last on its line for the reason it is last in a session line: it
// may contain spaces, so it has to be "the rest".
//
// A CLEAN TAB CARRIES NO BYTES. It has a file on disk that says the same thing,
// and the receiving window reopens from it -- which also gets the file source back
// for a large file. Copying them would mean a multi-GB collect-and-write to move a
// tab whose contents are already sitting on the disk, and BACKUP_MAX only guards
// the DIRTY case (a clean buffer is never backed up because it never needs to be).
// So the size ceiling and the byte payload answer the same question from two
// directions, and neither is redundant.
//
// FORMAT 2 adds a third line ahead of the bytes: what the sending window knew
// about the file on disk.
//
//   <stamp ok> <mtime> <size> <disk_changed> <disk_gone> <hash ok> <hash> <hash size>
//
// Without it a dirty tab whose file another program had changed arrived with a
// FRESH stat and disk_changed false, and its next Ctrl+S saw no change and wrote
// over the other program's version. A format-1 handover (an older build) has no
// such line and reads as "nothing known": stamp not ok and no witness, which the
// save stage asks about. `save_over` never travels: an agreement to overwrite is
// given to one question in one window.
HANDOVER_VERSION :: "newtpad-handover 2"
HANDOVER_VERSION_1 :: "newtpad-handover 1"

Handover :: struct {
	path:     string,
	content:  []u8, // empty when `modified` is false and `path` is set
	enc:      base.Encoding,
	had_bom:  bool,
	eol:      base.Line_Ending,
	cursor:   int,
	top:      int,
	modified: bool,
	// Format 2: the sender's disk state, as plain numbers.
	stamp_ok:     bool,
	stamp_mtime:  u64,
	stamp_size:   i64,
	disk_changed: bool,
	disk_gone:    bool,
	hash_ok:      bool,
	hash:         u64,
	hash_size:    i64,
	// doc_from_handover had no memory for the text: the tab is a new, empty one.
	no_room: bool,
}

// A fresh path for one handover, under the session directory.
//
// Named by a counter rather than by a timestamp or a random number: two tabs torn
// off in the same millisecond must not collide, and this process is the only
// writer of its own store. It lives in the SESSION directory rather than %TEMP%
// so that a handover left behind by a spawn that never completed is swept by the
// same machinery that sweeps everything else here (session_sweep_tmp), instead of
// sitting in a system folder that nothing owns.
@(private = "file")
handover_seq: int

handover_path :: proc() -> string {
	dir, ok := session_dir()
	if !ok {return ""}
	handover_seq += 1
	return fmt.tprintf("%s%chandover-%d-%d", dir, filepath.SEPARATOR, plat.process_id(), handover_seq)
}

// Write `d` to `path` so another process can rebuild it. False if the buffer
// could not be collected or the write failed -- and the caller must then leave
// the tab exactly where it is.
handover_write :: proc(d: ^Document, path: string) -> bool {
	if d == nil {return false}
	// Watched (editmem.odin): a head line or a text that ran out of memory is short, and the
	// other window would take it for the document.
	context.allocator, context.temp_allocator = edit_mem_begin()
	// The same ceiling session_save applies to a backup, for the same measured
	// reason: this is a full in-memory copy plus a full write on the main thread,
	// and at multi-GB that is a multi-second freeze and a real OOM risk. A tab
	// that cannot be backed up cannot be handed over either, and tab_can_detach
	// refuses it before this is ever called.
	carries := doc_unsaved(d) || d.path == ""
	if carries && d.pt.length > BACKUP_MAX {return false}
	content: []u8
	if carries {
		have: bool
		content, have = base.pt_collect(&d.pt, context.temp_allocator)
		if !have {return false} // no memory: the tab stays where it is
		// A read of the original faulted mid-collect: those bytes are zeros, and
		// the receiving window would adopt them as the document (06-06). Refuse;
		// the tab stays where it is. Peeked, not taken -- the frame's recovery
		// needs the flag.
		if base.pt_faulted(&d.pt) {return false}
	}
	head := fmt.tprintf(
		"%s\n%d %d %d %d %d %d %s\n",
		HANDOVER_VERSION,
		int(d.enc),
		1 if d.had_bom else 0,
		int(d.eol),
		d.cursor,
		d.top,
		1 if doc_unsaved(d) else 0,
		d.path,
	)
	disk := fmt.tprintf(
		"%d %d %d %d %d %d %d %d\n",
		1 if d.disk_stamp.ok else 0,
		d.disk_stamp.mtime,
		d.disk_stamp.size,
		1 if d.disk_changed else 0,
		1 if d.disk_gone else 0,
		1 if d.disk_hash_ok else 0,
		d.disk_hash,
		d.disk_hash_size,
	)
	head = strings.concatenate({head, disk}, context.temp_allocator)
	body := make([]u8, len(head) + len(content), context.temp_allocator)
	if edit_mem_refused() {return false}
	copy(body, transmute([]u8)head)
	copy(body[len(head):], content)
	// The tab closes after this. Without it the tab stays, and no second one may come of a file.
	if !kept_write(path, body) {
		plat.file_delete(path)
		return false
	}
	return true
}

// Read a handover file back. It stays: until this window has saved its session, it is the
// only copy of the text on the disk (handover_took). One that cannot be read or parsed is
// looked at again by a later start (handover_rescue).
handover_read :: proc(path: string, allocator := context.allocator) -> (h: Handover, ok: bool) {
	raw, rok := plat.file_read_all(path, context.temp_allocator)
	if !rok {return {}, false}
	return handover_parse(raw, allocator)
}

// The bytes of a handover file, read back (handover_read; handover_rescue).
@(optimization_mode = "favor_size")
handover_parse :: proc(raw: []u8, allocator := context.allocator) -> (h: Handover, ok: bool) {
	// Two newlines, then the rest is bytes. Found by scanning rather than by
	// splitting the whole thing into lines: the payload is arbitrary data and may
	// contain any number of newlines, so it must never be treated as lines.
	nl1 := base.find_byte(string(raw), '\n')
	if nl1 < 0 {return {}, false}
	ver := string(raw[:nl1])
	if ver != HANDOVER_VERSION && ver != HANDOVER_VERSION_1 {return {}, false}
	rest := raw[nl1 + 1:]
	nl2 := base.find_byte(string(rest), '\n')
	if nl2 < 0 {return {}, false}
	meta := strings.split_n(string(rest[:nl2]), " ", 7, context.temp_allocator)
	if len(meta) < 6 {return {}, false}
	h.enc = base.Encoding(pint(meta[0]))
	h.had_bom = meta[1] == "1"
	h.eol = base.Line_Ending(pint(meta[2]))
	h.cursor = pint(meta[3])
	h.top = pint(meta[4])
	h.modified = meta[5] == "1"
	h.path = strings.clone(meta[6], allocator) if len(meta) == 7 else ""
	payload := rest[nl2 + 1:]
	if ver == HANDOVER_VERSION {
		nl3 := base.find_byte(string(payload), '\n')
		if nl3 < 0 {return {}, false}
		f := strings.split(string(payload[:nl3]), " ", context.temp_allocator)
		if len(f) != 8 {return {}, false}
		pu :: proc(s: string) -> u64 {
			n, _ := strconv.parse_u64(s)
			return n
		}
		h.stamp_ok = f[0] == "1"
		h.stamp_mtime = pu(f[1])
		h.stamp_size = i64(pint(f[2]))
		h.disk_changed = f[3] == "1"
		h.disk_gone = f[4] == "1"
		h.hash_ok = f[5] == "1"
		h.hash = pu(f[6])
		h.hash_size = i64(pint(f[7]))
		payload = payload[nl3 + 1:]
	}
	// Cloned out of the temp buffer: doc_from_content takes ownership of what it
	// is given and the document outlives this frame.
	h.content = make([]u8, len(payload), allocator)
	copy(h.content, payload)
	return h, true
}

// Build the torn-off tab a handover describes into `d` (zero). The one
// construction, called by main.odin's receiver and by savechangedtest.
//
// A clean tab with a path reopens from the file: no bytes traveled, the file
// says the same thing, and a fresh open gives it a fresh stamp and witness --
// right by construction. A dirty or untitled tab is rebuilt from the bytes and
// ADOPTS what the sending window knew about the file (stamp, disk_changed,
// disk_gone, the byte witness), never a fresh stat: a change the old window had
// seen, or one inside its poll window, is still a change here. The stamp carries
// no file ID (the format holds none), so the watcher compares size and mtime.
//
// A clean tab whose file vanished between the drag and the spawn falls back to
// an empty buffer carrying the path. That buffer is not the file, so it gets no
// stamp and no witness: if the file comes back, Save asks.
//
// False: the text is neither in `d` nor anywhere else than in the file it came in.
doc_from_handover :: proc(d: ^Document, h: ^Handover) -> bool {
	if !h.modified && h.path != "" {
		if doc_open_into(d, h.path) {return true}
	}
	if !doc_from_content_into(d, h.content, h.path, h.enc) { // marks it modified
		// No memory for the tab. Its text goes where the next start opens it from. This tab is
		// a new, empty one.
		kept := handover_to_recovered(h)
		h.no_room = len(h.content) > 0
		delete(h.content)
		h.content = nil
		doc_new_into(d)
		return kept
	}
	d.had_bom, d.eol = h.had_bom, h.eol
	if h.path == "" || !h.modified {return true}
	if h.stamp_ok {d.disk_stamp = plat.File_Stamp{mtime = h.stamp_mtime, size = h.stamp_size, ok = true}}
	d.disk_changed = h.disk_changed
	d.disk_gone = h.disk_gone
	if h.hash_ok {
		d.disk_hash, d.disk_hash_size, d.disk_hash_ok = h.hash, h.hash_size, true
	}
	return true
}

// This window has the text of the handover file `path` in the tab `d`: the file goes when the
// session with it is saved.
handover_took :: proc(a: ^App, path: string, d: ^Document) {
	append(&store_owe(a, path, true).gens, d.gen)
}

// ...or not, and then the window is empty where the person expects their text. `kept`: it is a
// file in the Recovered folder; else the handover file stays, and a later start takes it in.
handover_arrived :: proc(a: ^App, path: string, d: ^Document, h: ^Handover, kept: bool) {
	if kept {handover_took(a, path, d)}
	if !h.no_room {return}
	if kept {
		notice_error(a, "There is not enough memory for the text of the tab that you moved here. The text is in the Recovered folder, and Newtpad opens it at the next start.", .Recovered_Stuck, {{"Open folder", .Open_Recovered_Folder, ""}})
	} else {
		notice_error(a, "There is not enough memory for the text of the tab that you moved here. The text is safe on disk, and Newtpad opens it at a later start.", .Recovered_Stuck)
	}
}

// The text of a tab that could not be built, as a file in the Recovered folder.
handover_to_recovered :: proc(h: ^Handover) -> bool {
	if len(h.content) == 0 {return true}
	dst, ok := recovered_free_path(0, filepath.base(h.path) if h.path != "" else text_file_name(h.content), plat.process_id())
	ok = ok && kept_write(dst, h.content)
	if !ok {base.log_warn("handover: a tab's text could not be kept in the Recovered folder")}
	return ok
}

@(optimization_mode = "favor_size")
pjoin :: #force_no_inline proc(elems: []string) -> string {
	s, _ := filepath.join(elems, context.temp_allocator)
	return s
}

@(private = "file")
pint :: proc(s: string) -> int {
	n, _ := strconv.parse_int(s)
	return n
}

// %APPDATA%\Newtpad, created if missing. temp-allocated.
//
// NEWTPAD_SESSION_DIR redirects the session store. Headless tests set it so they
// exercise save/restore against a temp dir instead of stomping the real session
// — these tests write backups and reset the session, which is destructive to a
// daily driver's unsaved tabs.
// Also used by settings.odin, which stores settings.txt alongside session.txt.
// A TORN-OFF WINDOW GETS ITS OWN STORE, under `windows\<pid>` of whichever
// directory would otherwise have been used. Set once, at startup, by a process
// launched with --detach.
//
// The alternative was the restriction this replaced: refuse to tear off anything
// unsaved, because a second process is not the primary instance and therefore had
// nowhere to put a backup. The owner asked for every tab to be draggable, so the
// second process needs a store rather than the gesture needing a rule. Its tabs
// are then backed up exactly like anyone else's; what makes them recoverable is
// session_adopt_orphans, which the next primary runs over any store whose window
// died without cleaning up.
@(private = "file")
session_dir_override: string

// False when no store could be locked: then this process has none (session_dir
// is the root, which it does not own, and main.odin's owns_store is false), and
// says so. It never writes a store whose lock it does not hold: a store without
// its lock held reads as a dead window's, and the next start adopts it, LIVE.
@(optimization_mode = "favor_size")
session_use_window_store :: proc() -> bool {
	base_dir, ok := session_root()
	if !ok {return false}
	windows := pjoin({base_dir, "windows"})
	plat.dir_create(windows)
	stem := fmt.tprintf("%d", plat.process_id())
	for _ in 0 ..< WINDOW_STORE_NAMES {
		dir := window_store_pick(windows, stem)
		plat.dir_create(dir)
		// Held open for the life of the process. It is what tells a later launch
		// whether this window is still alive: the pid in the directory name cannot,
		// because pids are reused, and a store adopted from a LIVE window would move
		// its tabs out from under it. Tried again for a moment (a scanner can hold
		// the new file), then under the next name.
		for try in 0 ..< WINDOW_STORE_TRIES {
			held := plat.lock_hold(pjoin({dir, "lock"}))
			when NEWTPAD_TESTS {
				if g_window_lock_fail > 0 {
					g_window_lock_fail -= 1
					if held {plat.lock_release()}
					held = false
				}
			}
			if held {
				session_dir_override = strings.clone(dir)
				return true
			}
			if try + 1 < WINDOW_STORE_TRIES {time.sleep(WINDOW_STORE_STEP_MS * time.Millisecond)}
		}
		base.log_warn("session: the lock of window store %s could not be taken; trying another name", dir)
	}
	base.log_error("session: no window store could be locked; this window's unsaved tabs are not backed up")
	return false
}

when NEWTPAD_TESTS {
	// storeclaimtest S7: lock_hold failures to inject, one per try.
	g_window_lock_fail: int
}

WINDOW_STORE_NAMES :: 3
WINDOW_STORE_TRIES :: 3
WINDOW_STORE_STEP_MS :: 50

// What a window says when it has no store (session_use_window_store failed).
NO_STORE_NOTE :: "Newtpad could not set up a place to keep this window's unsaved changes. Save your work before you close this window."

// Take the main store for this process (spec: two live processes never
// write the same store). `busy`: another live NEWTPAD owns it -- open in another
// Windows session of this account, whose single-instance mutex this one cannot
// see. main.odin then gives this process a window store of its own, and says so.
//
// Any program can hold the lock file for a moment (a scanner, a backup tool,
// the indexer): that is not another Newtpad, and treating it as one hid the
// user's session behind a false note. So the claim is tried again
// for MAIN_LOCK_TRY_MS, and `busy` needs proof: the owner file names a process
// (pid and start time) that is still running. Without it the window still gets
// a store of its own (the lock is not ours), with a log line and no note.
// An owner on another computer (one Newtpad folder used from two computers) is
// taken as alive at once: its pid cannot be checked from here, and waiting
// would only delay every start (`session_other_computer` picks the note).
session_claim_main_store :: proc() -> (ok: bool, busy: bool) {
	root, rok := session_root()
	if !rok {return false, false}
	lp, op := pjoin({root, "lock"}), pjoin({root, MAIN_LOCK_OWNER})
	tries := MAIN_LOCK_TRY_MS / MAIN_LOCK_STEP_MS
	for i := 0;; i += 1 {
		got, held := plat.main_lock_claim(lp)
		if got {
			pid := plat.process_id()
			t, _ := plat.process_start_time(pid)
			plat.file_write_atomic(op, transmute([]u8)fmt.tprintf("%d %d %s\n", pid, t, plat.computer_name()))
			return true, false
		}
		if !held {return false, false}
		alive, remote := session_lock_owner_alive(op)
		if alive {
			session_other_computer = remote
			return false, true
		}
		if i >= tries {break}
		time.sleep(MAIN_LOCK_STEP_MS * time.Millisecond)
	}
	base.log_warn("session: the main store's lock is held by a program that is not a running Newtpad")
	return false, false
}

MAIN_LOCK_OWNER :: "lock.owner"
MAIN_LOCK_TRY_MS :: 500
MAIN_LOCK_STEP_MS :: 100

// The main store's owner is on another computer (session_claim_main_store).
session_other_computer: bool

// Whether the owner file names a running process: the pid, AND the start time
// that process had when it wrote the file (a reused pid has another), on this
// computer. One named on another computer counts as alive (`remote`): the lock
// is held, and nothing here can see that computer's processes. Used only to
// choose the note, never to take anything from anyone: the lock decides that.
@(private = "file")
session_lock_owner_alive :: proc(path: string) -> (alive, remote: bool) {
	raw, ok := plat.file_read_all(path, context.temp_allocator)
	if !ok {return}
	f := strings.fields(strings.trim_space(string(raw)), context.temp_allocator)
	if len(f) != 2 && len(f) != 3 {return}
	if len(f) == 3 {
		me := plat.computer_name()
		if me != "" && !strings.equal_fold(f[2], me) {return true, true}
	}
	pid, pok := strconv.parse_u64(f[0])
	t, tok := strconv.parse_u64(f[1])
	if !pok || !tok || pid == 0 || t == 0 {return}
	now, live := plat.process_start_time(u32(pid))
	return live && now == t, false
}

// Release it at exit, after the hot-exit save, and with the crash journal's
// handle: the next owner adopts and cuts that journal.
session_release_main_store :: proc() {
	if !plat.main_lock_held() {return}
	start_good() // an ordinary close
	emergency_close()
	plat.main_lock_release()
}

// Whether this process writes a window store of its own (torn off, or the main
// store is another live process's).
session_owns_window_store :: proc() -> bool {return session_dir_override != ""}

// Which store this process writes, decided once at start, before anything reads
// session_dir(). The main store needs the single-instance claim (`primary`, per
// Windows session) AND the main store's lock (per user, across sessions): a
// primary in a second Windows session finds the lock held and gets a window
// store of its own, and says so (`other_session`, D8). A torn-off window always
// has its own; so does a second launch whose hand-off failed, which used to run
// with no store at all and lose its unsaved work when it closed.
session_take_store :: proc(primary, detach: bool) -> (main_store, other_session: bool) {
	if !detach && primary {
		busy: bool
		main_store, busy = session_claim_main_store()
		if main_store {return true, false}
		other_session = busy
		if !busy {base.log_warn("session: the main store could not be taken; this window keeps its own store")}
	}
	session_use_window_store()
	return false, other_session
}

// What a second Windows session's window says at its start.
OTHER_SESSION_NOTE :: "Newtpad is also open in another Windows session of your account. This window keeps its own tabs; they are not lost when you close it."
// ...and when the owner is on another computer that uses the same Newtpad folder.
OTHER_COMPUTER_NOTE :: "Newtpad is also open on another computer that uses your Newtpad folder. This window keeps its own tabs; they are not lost when you close it."

// A folder under `windows` that no store uses: `<pid>`, or `<pid>-2`, `<pid>-3`
// ... when a window that died left a store under the same pid (pids are
// reused). Taking that store over wrote this window's backup-0 over the dead
// window's text and swept the rest; left alone, it is
// adopted by the next primary like any other. No live process shares our pid,
// so nothing else picks a name here at the same moment. The main store cannot
// be taken over this way: the primary runs session_start_restore before its
// first save, which restores, rescues or reserves every backup already there.
window_store_pick :: proc(windows, stem: string) -> string {
	for k := 1;; k += 1 {
		dir := pjoin({windows, stem if k == 1 else fmt.tprintf("%s-%d", stem, k)})
		if ex, _ := plat.path_exists(dir); !ex {return dir}
	}
}

// The directory a torn-off window uses is removed on a clean exit, so anything
// left under `windows\` is the store of a window that crashed. Called by the
// PRIMARY at startup, after its own restore, and it appends.
//
// Liveness is decided by the lock file rather than by the pid: pids are reused,
// and adopting a live window's store would take its tabs away while it is using
// them. lock_try takes the lock only if nobody holds it, which on Windows is
// exactly "the owning process is gone" -- the handle dies with the process even
// on a hard kill, which is the case this exists for.
// `crash`, when given, is told what the dead windows' crash journals held: a
// store's journal is adopted into it first (emergency_adopt), so a torn-off
// window that crashed comes back with the work its journal saved.
//
// NOTHING OF A STORE IS DELETED HERE. Its tabs are only in this window's memory now, so it
// stays, claimed, until this window's session is saved with them (store_order.odin). Its tabs
// that are here already (the start before this one ended between the two) come no second time.
//
// The number of stores that this window owes a save for.
// `damaged` learns that the list of tabs of one of them was damaged. `since`: only the stores whose
// session.txt was written after it.
@(optimization_mode = "favor_size")
session_adopt_orphans :: proc(a: ^App, crash: ^Emerg_Adopt = nil, marks: []Store_Mark = nil, damaged: ^Session_Damage = nil, since := u64(0)) -> int {
	root, ok := session_root()
	if !ok {return 0}
	wdir := pjoin({root, "windows"})
	names, nok := plat.dir_entries(wdir, context.temp_allocator)
	if !nok {return 0}
	marks := marks
	if marks == nil {marks = store_marks()[:]}
	owed := len(a.owed)
	for name in names {
		d := pjoin({wdir, name})
		if since > 0 && plat.file_stamp(pjoin({d, "session.txt"})).mtime <= since {continue}
		lk := orphan_claim(d)
		if lk == nil {continue} // a live window's, or another adopter's
		if left, done := store_marked(marks, store_mark_of(d)); done {
			// An earlier start has its tabs, and ended before it removed the store.
			if !store_remove(d, &lk, left) {store_owe(a, d, false, lk, done = true, left = left)}
			continue
		}
		store_tmp_rescue(d)
		ea, ekeep := emergency_adopt(d)
		if crash != nil {emergency_merge(crash, ea)}
		if ekeep {
			// Its crash journal could not be converted now. The store waits for the next start,
			// whole: half of it now would be there twice then.
			plat.lock_drop(lk)
			continue
		}
		rep: Restore_Report
		had := len(a.docs)
		session_restore(a, d, &rep)
		// "Could we read session.txt" decides whether we may act at all: a store whose file
		// cannot be read may hold backups the file names. Such a store waits for the next
		// start.
		if rep.txt.damage == .Held {
			plat.lock_drop(lk)
			continue
		}
		aside := true
		if rep.txt.damage != .None {
			aside = session_put_aside(d, false)
			if damaged != nil {damaged^ = max(damaged^, Session_Damage.Part)}
		}
		// Every backup no adopted tab holds is moved to the Recovered folder now, also in a
		// store with no session.txt (its window died before the first commit: session_save
		// writes backups BEFORE the file that names them). One that cannot be moved keeps the
		// store (store_remove asks again).
		sb := strings.builder_make(context.temp_allocator)
		for p, i in session_rescue_backups(d, rep.held[:], rep.lost[:]) {fmt.sbprintf(&sb, "%s%d", "," if i > 0 else "", p.index)}
		left := strings.to_string(sb) if strings.builder_len(sb) > 0 else "-"
		handover_rescue(d, g_handover_rescue_age_s, a, marks) // a tab it was tearing off (A6)
		if len(rep.held) == 0 && len(a.docs) == had && !store_owed_inside(a, d) {
			// It gave this window nothing. The immortal store found on 2026-08-02 (header
			// intact, zero tabs, no backups) ends here.
			if !aside || !store_remove(d, &lk, left) {plat.lock_drop(lk)}
			continue
		}
		s := store_owe(a, d, false, lk, left = left)
		append(&s.gens, ..rep.gens[:])
	}
	return len(a.owed) - owed
}

when NEWTPAD_TESTS {
	g_adopt_dropped_hook: proc(dir: string)
}

// Claim the dead window store `dir` for this process alone.
// lock_try only says nobody held its lock a moment ago, and two adopters (the
// main store's owner and a second Windows session's window, starting together)
// could both restore it. The claim is that same lock, TAKEN and held until the
// adoption is done: a live window holds it, so does a live adopter, and the
// handle dies with either. The adopter empties the store before it lets go
// (session_adopt_orphans), so a second adopter that takes the lock in the
// moment before the folder is removed finds nothing to restore. nil: not ours.
//
// Not a rename of the folder (the spec's first design): Windows refuses to
// rename a folder while another program holds a file in it, and a scanner
// holding a backup is a case the adoption must still handle (orphanbackuptest 3).
orphan_claim :: proc(dir: string) -> rawptr {
	return plat.lock_take(pjoin({dir, "lock"}))
}

// --- backup numbers, and backups no tab could take ------------------
//
// THE INVARIANT: every unsaved text is held by an open tab, by a backup file the
// CURRENT session.txt names for that text, or by a file in the Recovered folder.
// Nothing deletes or overwrites the last copy but the user's own discard, and a
// backup is never restored into another text's tab.
//
// BACKUP FILES ARE NUMBERED BY DOCUMENT, NOT BY POSITION. A document keeps its number (`backup_slot` - 1) for as long as it lives.
// With numbers by position, a tab that moved (a tab to its left closed, a drag)
// wrote over another text's file: a failed write then left nothing, and a
// reorder whose session.txt failed to commit left the OLD session.txt naming
// files that held other texts, so tab "X" came back with Y's text and a Save
// wrote it over file X. A number that follows the document cannot do either.
// A new document takes the lowest number that no live document holds, that the
// last committed session.txt does not name (a closed tab's number is free only
// once a session.txt without it is on disk), and that no pin or reservation
// covers. The session format is unchanged: a line's backup field was always
// "the file this tab's text is in", and an older session's numbers (positions)
// read as numbers.

// One line of a session whose backup did not load: its backup number, and the
// line's path ("" for an untitled tab), which names the rescued file.
Lost_Backup :: struct {
	index: int,
	path:  string,
}

// What session_restore could not do; see its comment. Temp-allocated.
Restore_Report :: struct {
	txt:  Session_Txt, // the file, as it was read
	lost: [dynamic]Lost_Backup,
	held: [dynamic]int,
	gens: [dynamic]u64, // the tabs that have the texts of `held`
}

// A backup of the main store that could be neither read nor moved at a start:
// this process never writes over it and never deletes it, and moves it when it
// can (session_retry_pinned). No cap: a number is a few bytes.
Pinned_Backup :: struct {
	index: int,
	name:  string, // heap: the rescued file's tab name
}

RECOVERED_DIR :: "recovered"
RECOVERED_TITLE :: "Recovered - " // before the name, on a tab reopened from there

// What this process knows about its store's backup numbers. Kept for ONE store:
// reset when session_dir names another (a test's next store) and by each start.
Store_State :: struct {
	dir:       string, // heap
	committed: [dynamic]int, // the numbers the last committed session.txt names
	pinned:    [dynamic]Pinned_Backup,
	// Every backup present at a start that did not restore the session (Restore
	// session off) and that its session.txt does not name: never
	// written, never swept, for the whole run. Nothing frees it in
	// this run; the next start with restore on restores or rescues them.
	reserved:  [dynamic]int,
	// The numbers the on-disk session.txt names, read at a start that did not
	// restore it: a named file may be missing (moved to the
	// Recovered folder by a run that then crashed), and a new text written under
	// that number would be restored into the named tab -- with its path, so a
	// Save would write it over the user's file. Cleared when this process commits
	// a session.txt of its own, which no longer names them.
	named_old: [dynamic]int,
	// The numbers this process gave out. Without a sweep these are the files it may delete.
	mine:      [dynamic]int,
	// The start could not read session.txt, so which numbers it names is not
	// known. backup_number_new reads it once more; if that fails too, new numbers
	// start at NUMBER_BASE_UNKNOWN until this process commits a session.txt.
	named_unknown: bool,
	named_retried: bool,
	// The session.txt this process last committed, or found when it took the
	// store: its sequence (the `seq` line) and its stamp. The crash journal
	// records them, and its adoption converts the journal only over that same
	// session.txt (emergency.odin).
	seq:        u64,
	txt:        plat.File_Stamp,
	txt_exists: bool,
	// The session.txt that this start found was damaged (session_damage.odin): no backup is
	// deleted for not being named, in the whole run. `aside_owed`: it is not kept yet.
	no_sweep:   bool,
	aside_owed: bool,
}

// Where new backup numbers start while an unreadable session.txt may name any
// number. Every build numbers from 0 (positions up to 72 in older builds, the
// lowest free number here), so a number this high is one no session.txt on disk
// can name; it stays a short decimal file name.
NUMBER_BASE_UNKNOWN :: 1_000_000

@(private = "file")
g_store: Store_State

@(optimization_mode = "favor_size")
session_store_reset :: proc(dir: string) {
	delete(g_store.dir)
	for p in g_store.pinned {delete(p.name)}
	clear(&g_store.committed)
	clear(&g_store.pinned)
	clear(&g_store.reserved)
	clear(&g_store.named_old)
	clear(&g_store.mine)
	g_store.named_unknown, g_store.named_retried = false, false
	g_store.no_sweep, g_store.aside_owed = false, false
	g_store.dir = strings.clone(dir)
	g_store.seq, g_store.txt, g_store.txt_exists = session_txt_base(dir)
}

// `dir`\session.txt's sequence and stamp, and whether it exists.
@(optimization_mode = "favor_size")
session_txt_base :: proc(dir: string) -> (seq: u64, stamp: plat.File_Stamp, exists: bool) {
	sp := pjoin({dir, "session.txt"})
	if ex, _ := plat.path_exists(sp); !ex {return}
	stamp = plat.file_stamp(sp)
	data, ok := plat.file_read_all(sp, context.temp_allocator)
	if ok {seq = session_txt_seq(data)}
	return seq, stamp, true
}

// The `seq <n>` line of a session.txt, 0 when it has none (an older build's).
// A line of two fields: every reader skips a line of fewer than six, so an
// older build reads this file unchanged.
session_txt_seq :: proc(data: []u8) -> u64 {
	s := string(data)
	for line in strings.split_lines_iterator(&s) {
		if strings.has_prefix(line, "seq ") {
			n, _ := strconv.parse_u64(strings.trim_space(line[4:]))
			return n
		}
	}
	return 0
}

// What the crash journal records as its base: read straight from the store
// state, with no allocation and no environment lookup (session_store would do
// both), because the crash filter calls it.
session_store_base :: proc "contextless" () -> (seq: u64, stamp: plat.File_Stamp, exists: bool) {
	return g_store.seq, g_store.txt, g_store.txt_exists
}

// A lookup that fails for a moment (no memory for it) is not another store: what is
// known stays. A reset would forget the reserved and pinned backups, and the next save's
// sweep would then delete them.
@(optimization_mode = "favor_size")
session_store :: #force_no_inline proc() -> ^Store_State {
	if dir, ok := session_dir(); ok && dir != g_store.dir {session_store_reset(dir)}
	return &g_store
}

session_pinned :: proc(i: int) -> bool {
	for p in session_store().pinned {if p.index == i {return true}}
	return false
}

int_in :: proc(xs: []int, v: int) -> bool {
	for x in xs {if x == v {return true}}
	return false
}

// The lowest backup number a new document may take (see the block comment).
@(optimization_mode = "favor_size")
backup_number_new :: proc(a: ^App) -> int {
	st := session_store()
	if st.named_unknown && !st.named_retried {
		st.named_retried = true
		if nums, ok := session_named_numbers(st.dir); ok {
			append(&st.named_old, ..nums[:])
			st.named_unknown = false
		}
	}
	start := NUMBER_BASE_UNKNOWN if st.named_unknown else 0
	next: for n := start;; n += 1 {
		if int_in(st.committed[:], n) || int_in(st.reserved[:], n) || int_in(st.named_old[:], n) || session_pinned(n) {continue}
		for d in a.docs {if d != nil && d.backup_slot == n + 1 {continue next}}
		if !int_in(st.mine[:], n) {append(&st.mine, n)}
		return n
	}
}

// The person threw a text away, or it is in its file: its backup goes now, and not with the
// next session.txt, which may never be written. A session.txt that still names it brings
// back the file of the tab, or nothing.
@(optimization_mode = "favor_size")
backup_drop :: proc(slot: int) {
	st := session_store()
	n := slot - 1
	if n < 0 || int_in(st.reserved[:], n) || session_pinned(n) {return}
	if dir, ok := session_dir(); ok {plat.file_delete(backup_path(pjoin({dir, "backups"}), n))}
}

// The unsaved texts that a session.txt names, for a start that does not restore it.
@(private = "file")
session_named_texts :: proc(t: ^Session_Txt) -> (named: [dynamic]Lost_Backup) {
	named = make([dynamic]Lost_Backup, 0, 16, context.temp_allocator)
	for x in t.tabs {if x.l.backup >= 0 {append(&named, Lost_Backup{x.l.backup, x.l.path})}}
	return
}

// The backup numbers `dir`\session.txt names, and whether it could be read as a
// session (session_restore's header rule and field layout). Temp-allocated.
@(optimization_mode = "favor_size")
session_named_numbers :: proc(dir: string) -> (nums: [dynamic]int, ok: bool) {
	nums = make([dynamic]int, 0, 16, context.temp_allocator)
	data, rok := plat.file_read_all(pjoin({dir, "session.txt"}), context.temp_allocator)
	if !rok {return}
	lines := strings.split_lines(string(data), context.temp_allocator)
	if len(lines) < 2 || !strings.has_prefix(lines[0], "newtpad-session") {return}
	for li in 2 ..< len(lines) {
		parts := strings.split_n(lines[li], " ", 7, context.temp_allocator)
		if len(parts) < 6 {continue}
		if b := pint(parts[5]); b >= 0 {append(&nums, b)}
	}
	return nums, true
}

// Every backup read of one start shares this many milliseconds of retries: a scanner's brief open nearly always fits, and 64 files
// held for good cost 300 ms at a start, not 9.6 s. Outside a start, 0: no wait.
START_READ_BUDGET_MS :: 300

g_read_budget_ms: int
g_read_sleeps: int // how many 50 ms waits ran, for orphanbackuptest

// A backup read that a scanner's brief open does not defeat, within the start's
// budget. A file that is not there is not waited for.
@(optimization_mode = "favor_size")
session_read_backup :: proc(path: string) -> ([]u8, bool) {
	if b, ok := plat.file_read_all(path, context.allocator); ok {return b, true}
	for g_read_budget_ms >= 50 {
		if ex, _ := plat.path_exists(path); !ex {return nil, false}
		time.sleep(50 * time.Millisecond)
		g_read_budget_ms -= 50
		g_read_sleeps += 1
		if b, ok := plat.file_read_all(path, context.allocator); ok {return b, true}
	}
	return nil, false
}

// <root>\recovered, created when `create`. temp-allocated.
@(optimization_mode = "favor_size")
recovered_dir :: #force_no_inline proc(create := true) -> (string, bool) {
	root, ok := session_root()
	if !ok {return "", false}
	dir := pjoin({root, RECOVERED_DIR})
	if create {plat.dir_create(dir)}
	return dir, true
}

// The number in a backup's file name ("backup-12" -> 12). False for anything
// else, a temp file ("backup-3.newtpad~") included.
@(optimization_mode = "favor_size")
backup_index_of :: proc(name: string) -> (int, bool) {
	if !strings.has_prefix(name, "backup-") {return 0, false}
	digits := name[len("backup-"):]
	if digits == "" || len(digits) > 9 {return 0, false}
	for c in digits {if c < '0' || c > '9' {return 0, false}}
	return pint(digits), true
}

// A tab name made safe for a file name: the characters Windows
// refuses are replaced, and a name over RECOVERED_NAME_MAX characters is cut,
// its extension kept, so the move cannot fail on the name.
RECOVERED_NAME_MAX :: 100

@(optimization_mode = "favor_size")
recovered_safe_name :: proc(name: string) -> string {
	sb := strings.builder_make(context.temp_allocator)
	for r in name {
		if r < 32 || strings.contains_rune(`<>:"/\|?*`, r) {strings.write_byte(&sb, '_')} else {strings.write_rune(&sb, r)}
	}
	s := strings.to_string(sb)
	if s == "" {return UNTITLED}
	if strings.rune_count(s) <= RECOVERED_NAME_MAX {return s}
	// The last dot's tail, kept as typed: a name, not a file type (filetype.odin
	// owns those).
	ext := ""
	if dot := base.find_last_byte(s, '.'); dot > 0 && strings.rune_count(s[dot:]) <= 20 {ext = s[dot:]}
	keep := RECOVERED_NAME_MAX - strings.rune_count(ext)
	stem := s[:len(s) - len(ext)]
	n, cut := 0, len(stem)
	for _, i in stem {
		if n == keep {cut = i;break}
		n += 1
	}
	return strings.concatenate({stem[:cut], ext}, context.temp_allocator)
}

// Move one backup to the Recovered folder as
// "<yyyy-mm-dd hhmmss> <number> <name>.txt"; a name that exists gets " (2)",
// " (3)" and so on. A rename, never a read: it works on a file another program
// holds with share-delete.
@(optimization_mode = "favor_size")
recovered_move :: proc(src: string, index: int, name: string) -> bool {
	dst := recovered_free_path(index, name) or_return
	return plat.file_move(src, dst)
}

// A free path in the Recovered folder of recovered_move's shape. `pid` other than 0
// goes into the number field: every window's process can write there when a session
// ends, in the same second and with the same backup number, and "free" is only a look.
@(optimization_mode = "favor_size")
recovered_free_path :: proc(index: int, name: string, pid := u32(0)) -> (string, bool) {
	dir, ok := recovered_dir()
	if !ok {return "", false}
	c := plat.local_clock()
	when_ := fmt.tprintf("%04d-%02d-%02d %02d%02d%02d", c[0], c[1], c[2], c[3], c[4], c[5])
	safe := recovered_safe_name(name)
	// A name that is taken gets "<number>-<k>": the counter goes in the number
	// field, never after the name, so a name that itself ends in " (2)" keeps it.
	for k in 1 ..= 100 {
		num := fmt.tprintf("%d", index) if k == 1 else fmt.tprintf("%d-%d", index, k)
		if pid != 0 {num = fmt.tprintf("%d-%d%03d", index, pid, k)}
		file := fmt.tprintf("%s %s %s.txt", when_, num, safe)
		dst := pjoin({dir, file})
		// Short for want of memory: no start would open it, or it is another place.
		if _, shaped := recovered_shape(file); !shaped || len(dst) != len(dir) + 1 + len(file) {return "", false}
		if ex, _ := plat.path_exists(dst); ex {continue}
		return dst, true
	}
	return "", false
}

// How old a handover file must be before a start may take it, in seconds: the
// window it was written for reads it as it starts, well inside this. A variable
// so backupfailtest can take a file it has just written.
g_handover_rescue_age_s: f64 = 10

// Handover files left in `dir`. A tear-off writes the whole
// tab to handover-<pid>-<n>, then the new window reads and deletes it. If that
// window never started, or died before it read the file, the file was the only
// copy of the tab and nothing ever looked at it again: the folder of a torn-off
// window was even removed with it in. A file whose writer is no longer running
// and that is older than `min_age_s` goes to the Recovered folder: its TEXT,
// read as handover_read reads it, never the raw file with its header. A clean
// tab with a path held nothing unsaved, and its file is only deleted. A file that
// cannot be read, parsed or moved stays where it is; `kept` counts those, and a
// window store that keeps one is not removed.
//
// `marks`: what other stores have taken over already. `a`: a text that one of its tabs has is
// no second one, and its file goes with the next save.
@(optimization_mode = "favor_size")
handover_rescue :: proc(dir: string, min_age_s: f64, a: ^App = nil, marks: []Store_Mark = nil) -> (moved, kept: int) {
	names, ok := plat.dir_entries(dir, context.temp_allocator)
	if !ok {return}
	now := plat.file_time_now()
	for n in names {
		if !strings.has_prefix(n, "handover-") {continue}
		f := strings.split(n[len("handover-"):], "-", context.temp_allocator)
		if len(f) != 2 || !all_digits(f[0]) || !all_digits(f[1]) || len(f[0]) > 10 {continue}
		pid := u32(pint(f[0]))
		p := pjoin({dir, n})
		// Not ours in flight, and not a live writer's: its window may be
		// starting. A reused pid only makes this wait for a later start.
		if pid == plat.process_id() || plat.process_alive(pid) {kept += 1;continue}
		st := plat.file_stamp(p)
		age_s := f64(now - st.mtime) / 1e7 if now > st.mtime else 0
		if !st.ok {kept += 1;continue}
		// The mark first, whatever its age: this start removes the store that holds the mark.
		if _, done := store_marked(marks, {n, u64(st.size), st.mtime, ""}); done {
			if !plat.file_delete(p) && a != nil {store_owe(a, p, true, done = true)}
			continue
		}
		if age_s < min_age_s {kept += 1;continue}
		raw, rok := plat.file_read_all(p, context.temp_allocator)
		if !rok {kept += 1;continue}
		h, hok := handover_parse(raw, context.temp_allocator)
		if !hok {kept += 1;continue}
		if (h.modified || h.path == "") && len(h.content) > 0 && !recovered_has(h.content) {
			if a != nil {
				if o := doc_twin(a.docs[:], h.path, h.content); o != nil {
					append(&store_owe(a, p, true).gens, o.gen)
					kept += 1
					continue
				}
			}
			dst, fok := recovered_free_path(pint(f[1]), filepath.base(h.path) if h.path != "" else text_file_name(h.content))
			if !fok || !kept_write(dst, h.content) {kept += 1;continue}
			moved += 1
		}
		// Deleted only once its text is in the Recovered folder.
		plat.file_delete(p)
	}
	return
}

@(private = "file")
@(optimization_mode = "favor_size")
all_digits :: proc(s: string) -> bool {
	if s == "" {return false}
	for c in s {if c < '0' || c > '9' {return false}}
	return true
}

// The tab name in a file name of recovered_move's shape, and whether it has
// that shape: only such files are opened at a start, and so only
// such files are ever deleted. A file the user put or saved there is left alone.
@(optimization_mode = "favor_size")
recovered_shape :: proc(file: string) -> (name: string, ok: bool) {
	if !strings.has_suffix(file, ".txt") {return "", false}
	stem := file[:len(file) - len(".txt")]
	parts := strings.split_n(stem, " ", 4, context.temp_allocator)
	if len(parts) != 4 || parts[3] == "" {return "", false}
	d := parts[0]
	if len(d) != 10 || d[4] != '-' || d[7] != '-' || !all_digits(d[:4]) || !all_digits(d[5:7]) || !all_digits(d[8:]) {return "", false}
	// The number, or "<number>-<k>" for a name that was taken.
	num := parts[2]
	if i := base.find_byte(num, '-'); i > 0 {
		if !all_digits(num[:i]) || !all_digits(num[i + 1:]) {return "", false}
	} else if !all_digits(num) {return "", false}
	if len(parts[1]) != 6 || !all_digits(parts[1]) {return "", false}
	return parts[3], true
}

// Move every backup in `store`\backups that no restored tab holds (`held`) to
// the Recovered folder: the lost ones, and any file the session does not name.
// Returns the ones that could not be moved (held without share-delete), in
// `allocator`. Nothing is deleted here.
@(optimization_mode = "favor_size")
session_rescue_backups :: proc(store: string, held: []int, lost: []Lost_Backup, allocator := context.temp_allocator) -> [dynamic]Pinned_Backup {
	pinned := make([dynamic]Pinned_Backup, 0, 4, allocator)
	bdir := pjoin({store, "backups"})
	names, ok := plat.dir_entries(bdir, context.temp_allocator)
	if !ok {return pinned}
	for n in names {
		idx, isb := backup_index_of(n)
		if !isb || int_in(held, idx) {continue}
		name := ""
		for l in lost {if l.index == idx && l.path != "" {name = filepath.base(l.path)}}
		if name == "" {
			// What can be read of it: the move itself needs no read.
			head, _ := plat.file_read_range(pjoin({bdir, n}), 0, base.TEXT_NAME_SCAN, context.temp_allocator)
			name = text_file_name(head)
		}
		// Written there by a start that ended before it could go on: one is enough.
		if t, tok := plat.file_read_all(pjoin({bdir, n}), context.temp_allocator); tok && len(t) > 0 && recovered_has(t) && plat.file_delete(pjoin({bdir, n})) {continue}
		if !recovered_move(pjoin({bdir, n}), idx, name) {
			append(&pinned, Pinned_Backup{index = idx, name = strings.clone(name, allocator)})
		}
	}
	return pinned
}

// One more try at moving each pinned backup of this process's store: before
// each autosave and before the exit save. A pinned file that is gone (another
// program deleted it) is unpinned too. Numbers follow documents, so a released
// pin moves no other tab's file.
@(optimization_mode = "favor_size")
session_retry_pinned :: proc() {
	st := session_store()
	if len(st.pinned) == 0 {return}
	backups := pjoin({st.dir, "backups"})
	for i := len(st.pinned) - 1; i >= 0; i -= 1 {
		p := st.pinned[i]
		src := backup_path(backups, p.index)
		ex, _ := plat.path_exists(src)
		if !ex || recovered_move(src, p.index, p.name) {
			delete(p.name)
			ordered_remove(&st.pinned, i)
		}
	}
}

// Reopen files in the Recovered folder as new unsaved tabs, "Recovered -
// <name>", with their exact bytes (decision D2). Only files of recovered_move's
// shape, and only while the tabs stay under MAX_SESSION_TABS: the rest stay in the folder and count as `more`. A file stays on disk
// until its text is somewhere the next start opens (session_save). One that
// cannot be read (or is larger than a backup can be) stays and counts as stuck.
//
// The copy of a damaged file (`halves`) is opened too, unless a tab had it before, and
// its entry says what became of it; it is in none of the three numbers. `busy`: files of
// windows that are still running.
recovered_open :: proc(a: ^App, halves: []Half_Start = nil, busy: []string = nil) -> (opened, stuck, more: int) {
	dir, ok := recovered_dir(false)
	if !ok {return}
	names, nok := plat.dir_entries(dir, context.temp_allocator)
	if !nok {return}
	had := app_live_count(a)
	first := -1
	for n in names {
		name, shaped := recovered_shape(n)
		if !shaped || slice.contains(busy, n) {continue}
		half: ^Half_Start
		for &e in halves {if e.h.name == n {half = &e}}
		if half != nil && half.h.tab != .None {continue}
		p := pjoin({dir, n})
		if _, is_dir := plat.path_exists(p); is_dir {continue}
		// Taken BEFORE the read: a change in between makes the stamps differ, and
		// then the file is never deleted, only kept.
		st := plat.file_stamp_id(p)
		// A file the user has open as a file (saved there, or opened from
		// Explorer, under any spelling: the ID is compared too) is theirs now:
		// not a second, Recovered copy.
		if recovered_in_use(a, p, st) {continue}
		if app_live_count(a) >= MAX_SESSION_TABS {
			if half == nil {more += 1}
			continue
		}
		// A tab has this text already: the start before this one ended between a save of the
		// session and the end of this file. It is held by the file again.
		if half == nil && st.ok && st.size <= i64(backup_max) {
			if t, tok := plat.file_read_all(p, context.temp_allocator); tok {
				o := doc_twin(a.docs[:], "", t, any_file = true)
				if o != nil && o.recovered_file == "" {
					o.recovered_file, o.recovered_stamp, o.recovered_rev = strings.clone(p), st, o.revision
					continue
				}
			}
		}
		slot, rok := -1, false
		if !st.ok || st.size <= i64(backup_max) {slot, rok = recovered_tab_add(a, p, name, st, half.h.form if half != nil else {})}
		if !rok {
			if half == nil {stuck += 1}
			continue
		}
		if first < 0 {first = slot}
		if half != nil {half.opened = true} else {opened += 1}
	}
	if had == 0 && first >= 0 {app_activate(a, first)}
	return
}

// The file `p` of the Recovered folder, of the stamp `st`, as an unsaved tab. `form`: what
// its text is in the file it was made for, so that saved over that file it is the same
// file again.
@(optimization_mode = "favor_size")
recovered_tab_add :: proc(a: ^App, p, name: string, st: plat.File_Stamp, form: Save_Form) -> (slot: int, ok: bool) {
	content := session_read_backup(p) or_return
	d := new(Document)
	if !doc_from_content_into(d, content, "", .UTF8) {
		// No memory: the file stays where it is, for another start.
		delete(content)
		free(d)
		return -1, false
	}
	d.enc, d.had_bom = form.enc, form.bom
	d.odd, d.odd_byte = form.odd, form.odd_byte
	d.saved_enc, d.saved_bom = d.enc, d.had_bom
	d.recovered_file = strings.clone(p)
	d.recovered_stamp = st
	d.recovered_rev = d.revision
	d.recovered_title = strings.concatenate({RECOVERED_TITLE, name})
	slot = app_add(a, d)
	in_mru := false
	for m in a.mru {if m == slot {in_mru = true;break}}
	if !in_mru {append(&a.mru, slot)}
	return slot, true
}

// Whether an open document's file is `p`: by path (save_same_path), or by
// file ID where both sides carry one (a short 8.3 name, another drive letter, a
// link). No I/O: a document's ID is the one its open or save already took, or for a tab
// that is not read yet, one open for all such questions.
@(optimization_mode = "favor_size")
recovered_in_use :: proc(a: ^App, p: string, st: plat.File_Stamp) -> bool {
	for o in a.docs {
		if o == nil || o.path == "" {continue}
		if save_same_path(o.path, p) {return true}
		mine := o.disk_stamp if o.later == nil else tab_later_id(o)
		if plat.file_stamp_has_id(st) && plat.file_stamp_has_id(mine) && st.vol == mine.vol && st.id == mine.id {return true}
	}
	return false
}

// THE ONE WAY a Recovered file is deleted (session_save's settle, close_now).
// Newtpad deletes only bytes it put there: the file goes only while it is still
// exactly the file recovered_open read (same size, mtime and file ID) and no
// open document has it as its file. A Save As onto it, an edit from another
// program, or the same file open in a tab: it stays. Either way the tab forgets
// it and is an ordinary unsaved tab from then on.
//
// The copy of a file that is still damaged stays, whoever lets go of it
// (half_saved.odin); `tab` is what is left of the text then.
@(optimization_mode = "favor_size")
recovered_release :: proc(a: ^App, d: ^Document, tab := Half_Tab.Let_Go) {
	if d.recovered_file == "" {return}
	now := plat.file_stamp_id(d.recovered_file)
	if !half_saved_holds(d.recovered_file, tab) && now.ok && d.recovered_stamp.ok && plat.file_stamp_same(d.recovered_stamp, now) && !recovered_in_use(a, d.recovered_file, now) {
		plat.file_delete(d.recovered_file)
	}
	delete(d.recovered_file)
	d.recovered_file = ""
	d.recovered_stamp = {}
}

// What session_start_restore did, for main.odin.
Start_Restore :: struct {
	had_session: bool,
	restored:    bool, // this store's own session came back (adoption does not count)
	adopted:     int, // torn-off windows' stores adopted
	crash:       Emerg_Adopt, // what the crash journals of this start held (emergency.odin)
	opened:      int, // tabs reopened from the Recovered folder
	off_texts:   int, // unsaved texts of a session that the setting does not reopen
	damage:      Session_Damage, // of a session.txt (session_damage.odin)
	damaged:     int, // files that a stopped save left damaged (half_saved.odin)
	stuck:       int, // files there that could not be opened
	more:        int, // files there left for want of room in the tab strip
}

// The start of the primary window, in the order main.odin runs it and the tests
// drive it: restore the session, adopt dead torn-off windows, rescue or reserve
// the backups no tab took, reopen the Recovered folder, and say what came back.
// `restore` is the Restore session setting.
session_start_restore :: proc(a: ^App, restore: bool) -> (r: Start_Restore) {
	dir, _ := session_dir()
	marks := store_marks() // before anything rewrites a session.txt
	// The crash journal first: a crash's work goes into this store's backups and
	// session.txt, which everything below reads (spec, "Next start").
	r.crash, _ = emergency_adopt(dir, !restore)
	session_store_reset(dir)
	g_read_budget_ms = START_READ_BUDGET_MS
	defer g_read_budget_ms = 0
	r.had_session = session_exists()
	rep: Restore_Report
	r.restored = restore && session_restore(a, "", &rep)
	// Tabs from torn-off windows that died without cleaning up, after our own so
	// they land after the ones that were already there. Independent of the
	// setting: those tabs are unsaved work whose window is gone. Adoption does not
	// count as a restore of THIS store: it licensed the sweep of the
	// main store's old backups with restore off.
	r.adopted = session_adopt_orphans(a, &r.crash, marks[:], &r.damage)
	st := session_store()
	txt := rep.txt if restore else session_txt_read(dir, wait = true)
	r.damage = max(r.damage, txt.damage)
	switch {
	case txt.damage != .None:
		// Every text that is in no tab now comes back as a Recovered one, with the setting on
		// or off: the file cannot say which of them are old.
		lost := rep.lost if restore else session_named_texts(&txt)
		for p in session_rescue_backups(dir, rep.held[:], lost[:]) {
			append(&st.pinned, Pinned_Backup{index = p.index, name = strings.clone(p.name)})
		}
		st.no_sweep = true
		append(&st.mine, ..rep.held[:]) // a tab has each of these, and they go with its changes, as ever
		for t in txt.tabs {if t.l.backup >= 0 {append(&st.named_old, t.l.backup)}}
		if !txt.read {st.named_unknown = true}
		st.aside_owed = !session_put_aside(dir, false)
	case restore && txt.read:
		// held and lost describe every backup the file names; anything else in the
		// folder no session names. Restored tabs or not: a session whose every
		// backup failed to load still owns them.
		for p in session_rescue_backups(dir, rep.held[:], rep.lost[:]) {
			append(&st.pinned, Pinned_Backup{index = p.index, name = strings.clone(p.name)})
		}
	case restore && !r.had_session:
		// No session.txt, and backups: written before the first commit of a run
		// that died. Nothing names them; they go to the Recovered folder.
		for p in session_rescue_backups(dir, {}, {}) {
			append(&st.pinned, Pinned_Backup{index = p.index, name = strings.clone(p.name)})
		}
	case:
		// Restore off: the files of the last session stay closed. Its unsaved texts do not
		// stay hidden: the close that kept them without a question ran with the setting on,
		// or the process ended with no close at all. So they open as Recovered tabs.
		if txt.read && !restore {
			texts := session_named_texts(&txt)
			held := make([dynamic]int, 0, 16, context.temp_allocator)
			files, _ := plat.dir_entries(pjoin({dir, "backups"}), context.temp_allocator)
			for n in files {
				idx, isb := backup_index_of(n)
				if !isb {continue}
				is_named := false
				for t in texts {if t.index == idx {is_named = true}}
				if is_named {r.off_texts += 1} else {append(&held, idx)}
			}
			for p in session_rescue_backups(dir, held[:], texts[:]) {
				append(&st.pinned, Pinned_Backup{index = p.index, name = strings.clone(p.name)})
			}
		}
		// The others stay exactly as they are, reserved for this whole run.
		names, _ := plat.dir_entries(pjoin({dir, "backups"}), context.temp_allocator)
		for n in names {if idx, isb := backup_index_of(n); isb {append(&st.reserved, idx)}}
		// And every number session.txt names, present or not.
		if nums, ok := session_named_numbers(dir); ok {
			append(&st.named_old, ..nums[:])
		} else if r.had_session {
			st.named_unknown = true
		}
	}
	// Tabs the last primary was tearing off when it or the new window died (A6):
	// before recovered_open, which then reopens them.
	handover_rescue(dir, g_handover_rescue_age_s, a, marks[:])
	halves, busy := half_saved_starts(a)
	r.opened, r.stuck, r.more = recovered_open(a, halves[:], busy[:])
	r.damaged = len(halves)
	half_saved_say(a, halves[:])
	// The Error first: a later notice waits behind an Error, and would replace an Info.
	if r.stuck > 0 {
		rdir, _ := recovered_dir(false)
		msg := fmt.tprintf("%d unsaved text%s could not be opened. %s kept in %s.", r.stuck, "" if r.stuck == 1 else "s", "It is" if r.stuck == 1 else "They are", rdir)
		notice_error(a, msg, .Recovered_Stuck, {{"Open folder", .Open_Recovered_Folder, ""}})
	}
	note := emergency_note(r.crash)
	// The card of a careful start says that it crashed (start_say). A text that was lost by it
	// is said all the same.
	whole := r.crash.lost == 0 && r.crash.unavailable == 0 && (r.crash.outcome == .Adopted || r.crash.outcome == .Stale)
	if start_careful() && whole && r.more == 0 {note = ""}
	if r.damage != .None {
		if note != "" && !whole {notice_post(a, note, .Info, .Crash_Recovered)}
		session_damage_say(a, &r, len(st.pinned), note != "" && whole)
	} else if note != "" {
		// The crash is the news (D4); what the Recovered folder gave back rides
		// along, in one card: a second Info would replace the first.
		also := fmt.tprintf(" Newtpad also reopened %d unsaved text%s from the Recovered folder.", r.opened, "" if r.opened == 1 else "s") if r.opened > 0 && r.crash.outcome != .Stale else ""
		tail := fmt.tprintf(" %d more unsaved text%s %s in the Recovered folder.", r.more, "" if r.more == 1 else "s", "is" if r.more == 1 else "are") if r.more > 0 else ""
		msg := fmt.tprintf("%s%s%s", note, also, tail)
		if r.more > 0 {
			notice_post(a, msg, .Info, .Crash_Recovered, {{"Open folder", .Open_Recovered_Folder, ""}})
		} else {
			notice_post(a, msg, .Info, .Crash_Recovered)
		}
	} else if (r.opened > 0 && !start_careful()) || r.more > 0 {
		head := fmt.tprintf("Newtpad reopened %d unsaved text%s it could not restore last time.", r.opened, "" if r.opened == 1 else "s") if r.opened > 0 else ""
		if r.off_texts > 0 && r.opened > 0 {
			head = "Restore session is off, but there was 1 unsaved text. Newtpad opened it." if r.opened == 1 else fmt.tprintf("Restore session is off, but there were %d unsaved texts. Newtpad opened them.", r.opened)
		}
		tail := fmt.tprintf("%d more unsaved text%s %s in the Recovered folder.", r.more, "" if r.more == 1 else "s", "is" if r.more == 1 else "are") if r.more > 0 else ""
		msg := strings.trim_space(fmt.tprintf("%s %s", head, tail))
		if r.more > 0 {
			notice_post(a, msg, .Info, .Recovered_Opened, {{"Open folder", .Open_Recovered_Folder, ""}})
		} else {
			notice_post(a, msg, .Info, .Recovered_Opened)
		}
	}
	return
}

// Release this window's store at exit -- the LOCK only. The directory stays.
//
// It is tempting to delete it on a clean exit so that "a store exists" means "a
// window crashed", and that would be wrong, because closing a window here is a
// HOT EXIT and not a prompt: session_save has just written the unsaved buffers
// into it precisely so they are not lost. Deleting them would make closing a
// torn-off window the one way to destroy work in this editor.
//
// So a store outlives its window either way, and the lock -- not the presence of
// the directory -- is what says whether anyone is still using it. The next
// primary adopts it and deletes it then.
session_release_window_store :: proc() {
	if session_dir_override == "" {return}
	emergency_close() // before its adopter may remove the store
	plat.lock_release()
}

when NEWTPAD_TESTS {
	// windowclosetest: this process is the next primary after its window store was
	// let go.
	session_window_store_forget_for_test :: proc() {
		delete(session_dir_override)
		session_dir_override = ""
	}
}

// The store this process actually uses -- the per-window one when it has been
// claimed, the shared one otherwise.
@(optimization_mode = "favor_size")
session_dir :: #force_no_inline proc() -> (dir: string, ok: bool) {
	if session_dir_override != "" {return session_dir_override, true}
	return session_root()
}

// The shared store, ignoring any per-window override. Split out because
// session_use_window_store and session_adopt_orphans both need the ROOT while
// session_dir may already be answering with a window's own subdirectory.
@(optimization_mode = "favor_size")
session_root :: #force_no_inline proc() -> (dir: string, ok: bool) {
	return store_folder("APPDATA", "")
}

// The folder that NEWTPAD_SESSION_DIR names, or else `<env>\\Newtpad`, with `sub`
// under it. Created when missing.
//
// "Not set" and "could not be read" are different answers. A process that was
// given its own folder and cannot read the variable now (no memory for it) has NO
// folder: falling back to the default one would save its session over the user's.
@(private = "file")
@(optimization_mode = "favor_size")
store_folder :: proc(env, sub: string) -> (dir: string, ok: bool) {
	over, state := plat.env_read("NEWTPAD_SESSION_DIR")
	switch state {
	case .Failed:
		return "", false
	case .Set:
		dir = over
	case .Not_Set:
		base, bs := plat.env_read(env)
		if bs != .Set {return "", false}
		dir = pjoin({base, "Newtpad"})
	}
	if dir == "" {return "", false} // no memory for the join
	when NEWTPAD_TESTS {if store_test_refused(dir) {return "", false}}
	plat.dir_create(dir) // ignore "already exists"
	if sub == "" {return dir, true}
	dir = pjoin({dir, sub})
	if dir == "" {return "", false}
	plat.dir_create(dir)
	return dir, true
}

// "" without memory for it, or with no folder: a part of this path would name a file
// somewhere else.
@(optimization_mode = "favor_size")
backup_path :: proc(backups: string, i: int) -> string {
	if backups == "" {return ""}
	name: [32]u8
	return strings.concatenate({backups, fmt.bprintf(name[:], "%cbackup-%d", filepath.SEPARATOR, i)}, context.temp_allocator)
}

// Remove orphan atomic-write temp files (file_write_atomic uses "<path>.newtpad~")
// left by a crash mid-write. Bounded scan; runs once at startup.
// session_sweep_tmp, in this process's own store only. With no store,
// session_dir() is the main store, whose temp files are its owner's, being
// written now.
session_sweep_own_tmp :: proc(main_store: bool) {
	if main_store || session_owns_window_store() {session_sweep_tmp()}
	if main_store {recovered_sweep_tmp()}
}

// Half-written files in the Recovered folder: a crash in the middle of the copy that a
// save into a file makes first (doc_save_into), or of a text put there at a close. No
// start opens one. Only a file with a name that Newtpad makes there, and only an old
// one: every window writes into this folder, and one that is being written is new.
recovered_sweep_tmp :: proc() {
	dir, ok := recovered_dir(false)
	if !ok {return}
	sweep_half_written(dir)
	root, _ := session_root()
	sweep_half_written(pjoin({root, HALF_SAVED_DIR})) // the records have the same names
}

@(private = "file")
@(optimization_mode = "favor_size")
sweep_half_written :: proc(dir: string) {
	names, _ := plat.dir_entries(dir, context.temp_allocator)
	now := plat.file_time_now()
	for n in names {
		// The time in front of the name; the end of it can be another (atomic_tmp_create).
		if !strings.has_suffix(n, ".newtpad~") || len(n) < 30 {continue}
		if _, ours := recovered_shape(strings.concatenate({n[:18], "0 x.txt"}, context.temp_allocator)); !ours {continue}
		p := pjoin({dir, n})
		st := plat.file_stamp(p)
		if st.ok && f64(i64(now) - i64(st.mtime)) / 1e7 > g_recovered_tmp_age_s {plat.file_delete(p)}
	}
}

// How old a half-written file in the Recovered folder must be before a start takes it
// away, in seconds. A variable for tempnametest.
g_recovered_tmp_age_s: f64 = 600

session_sweep_tmp :: proc() {
	dir, ok := session_dir()
	if !ok {
		return
	}
	store_tmp_rescue(dir)
	backups := pjoin({dir, "backups"})
	names, _ := plat.dir_entries(dir, context.temp_allocator)
	for n in names {
		if plat.atomic_tmp_is_of(n, "session.txt") {plat.file_delete(pjoin({dir, n}))}
	}
	// Every backup number, not a fixed range: numbers follow documents.
	names, _ = plat.dir_entries(backups, context.temp_allocator)
	for n in names {
		if strings.has_prefix(n, "backup-") && strings.has_suffix(n, ".newtpad~") {plat.file_delete(pjoin({backups, n}))}
	}
	spool_sweep()
}

// --- the pin's spool directory ---------------------------
//
// %LOCALAPPDATA%\Newtpad\spool, NOT the session store: that is %APPDATA%
// (Roaming), and a multi-GB copy of a log has no business in a roaming profile.
// NEWTPAD_SESSION_DIR moves it under the override, so a test never writes to the
// real one. Spools are DELETE_ON_CLOSE, so a crash or a kill removes them when
// the OS closes the handle; spool_sweep is for the one case that cannot --
// power loss -- and deletes whatever is left at startup. A spool another running
// Newtpad still has open refuses the delete (it is opened without share-delete),
// so the sweep cannot take a live one.
spool_dir :: proc() -> (dir: string, ok: bool) {
	return store_folder("LOCALAPPDATA", "spool")
}

// A fresh spool path for one pin, so the pin's CREATE_NEW does not collide. The
// pid and a per-process sequence are not enough on their own: a run that died
// without its handle closing (power loss -- DELETE_ON_CLOSE covers a crash) can
// leave spool-<pid>-1.tmp behind, the next run with the same pid then failed
// every pin with Pin_Fail.Spool until the startup sweep ran. So the name also
// carries the wall clock, and a name that exists is skipped.
@(optimization_mode = "favor_size")
spool_path_new :: proc() -> (path: string, ok: bool) {
	@(static) seq: int
	dir := spool_dir() or_return
	stamp := u64(time.time_to_unix_nano(time.now()))
	for _ in 0 ..< 16 {
		seq += 1
		path = fmt.tprintf("%s%cspool-%d-%d-%x.tmp", dir, filepath.SEPARATOR, plat.process_id(), seq, stamp)
		if exists, _ := plat.path_exists(path); !exists {return path, true}
	}
	return "", false
}

spool_sweep :: proc() {
	dir, ok := spool_dir()
	if !ok {return}
	names, _ := plat.dir_entries(dir, context.temp_allocator)
	for n in names {
		if strings.has_prefix(n, "spool-") {plat.file_delete(pjoin({dir, n}))}
	}
}

// Persist the open tabs + view state, backing up unsaved/untitled buffers. Skips
// the empty scratch buffer. Safe to call on exit or periodically.
// True if a previous session file exists. Used to tell "first ever run" apart
// from "a session is there but we failed to load it" — in the second case the
// backups on disk belong to tabs we never adopted, and sweeping them would
// destroy unsaved work.
session_exists :: proc() -> bool {
	dir, ok := session_dir()
	if !ok {
		return false
	}
	ex, _ := plat.path_exists(pjoin({dir, "session.txt"}));return ex
}

// --- one session.txt line --------------------------------------------------
//
// The fields of one tab's line, as numbers and bytes. session_save fills one
// from a Document; the crash journal (emergency.odin) records the same fields
// at a crash and its adoption fills one from the record. Both then write the
// line through session_line_encode: one encoder, so the two routes to
// session.txt cannot drift (spec, "Why one producer for the line").
Session_Line :: struct {
	cursor, anchor, top: int,
	// 2 = field wrap. No format bump: an older build reads
	// `!= 0` and gets word wrap, a safe degradation.
	wrap:        int,
	enc:         int,
	backup:      int, // the tab's backup file number, -1 for none
	mtime:       u64,
	size:        i64,
	bom:         bool,
	eol:         int,
	md_mode:     int,
	table:       bool,
	bookmarks:   []int, // the first SESSION_BOOKMARKS_MAX are written
	// The user's ANSWER, not the resolved bool. Persisting the resolution
	// would freeze a guess into a decision: a file whose heuristic answer
	// was "headerless" would come back as though a person had said so, and
	// would then teach the family default and never be re-judged when its
	// contents changed. Auto restores as Auto and is decided again.
	header_mode: int,
	path:        string,
}

// The time and size that a session line, and the crash journal, record for the tab's
// file: the version the tab's text was made from. The next start compares the file
// with them, so a file that changed while Newtpad was closed is reported.
//
// ZERO, "unknown", for a tab that says its file changed (disk_changed). disk_stamp is
// then the NEW version's, so that the watcher reports it once; recorded, it would
// tell the next start that the text was made from that version: no mark, no
// question, and Ctrl+S puts the older text over the other program's. Every reader
// takes unknown for "changed" when a file is there: the watcher's first poll marks
// the tab, and Ctrl+S before it asks (session_restore_stamp).
//
// Contextless: the crash filter calls it.
session_stamp_of :: proc "contextless" (d: ^Document) -> (mtime: u64, size: i64) {
	if d.disk_changed {return 0, 0}
	return d.disk_stamp.mtime, d.disk_stamp.size
}

@(optimization_mode = "favor_size")
session_line_of :: proc(d: ^Document, backup: int) -> Session_Line {
	mtime, size := session_stamp_of(d)
	return Session_Line {
		cursor = d.cursor,
		anchor = d.anchor,
		top = d.top,
		wrap = 2 if d.field_wrap else (1 if d.wrap else 0),
		enc = int(d.enc),
		backup = backup,
		mtime = mtime,
		size = size,
		bom = d.had_bom,
		eol = int(d.eol),
		md_mode = int(doc_md_stored(d)),
		table = d.table,
		bookmarks = d.bookmarks[:],
		header_mode = int(d.table_header_mode),
		path = d.path,
	}
}

// A buffer size that session_line_encode never overruns for `l`.
session_line_cap :: proc(l: ^Session_Line) -> int {
	return 16 * 21 + min(len(l.bookmarks), SESSION_BOOKMARKS_MAX) * 21 + len(l.path) + 2
}

// Write `l` as one session.txt line (format 6, with its newline) into `out`,
// with no allocation. Returns the bytes written; a line that does not fit is
// cut at len(out) (session_line_cap gives a size that always fits).
//
//   <cursor> <anchor> <top> <wrap> <enc> <backup> <mtime> <size> <bom> <eol>
//   <md_mode> <table> <bookmarks> <header_mode> <path...>
//
// Bookmarks are comma-separated with NO SPACES, which is the load-bearing part:
// the path is still "the rest of the line", so every field ahead of it has to
// be a single token or every later split index moves. "-" for an empty set is
// NOT load-bearing (strings.split_n emits an empty part for a doubled
// separator); it is there so a human reading session.txt sees a field rather
// than a gap.
@(optimization_mode = "favor_size")
session_line_encode :: proc(l: ^Session_Line, out: []u8) -> int {
	n := 0
	put :: proc(out: []u8, n: ^int, s: string) {
		for i in 0 ..< len(s) {
			if n^ >= len(out) {return}
			out[n^] = s[i]
			n^ += 1
		}
	}
	dec :: proc(out: []u8, n: ^int, v: i64) {
		tmp: [24]u8
		k := 0
		neg := v < 0
		u := u64(-v) if neg else u64(v)
		for {
			tmp[k] = u8('0' + u % 10)
			k += 1
			u /= 10
			if u == 0 {break}
		}
		if neg {tmp[k] = '-';k += 1}
		for i := k - 1; i >= 0; i -= 1 {put(out, n, string(tmp[i:i + 1]))}
	}
	udec :: proc(out: []u8, n: ^int, v: u64) {
		tmp: [24]u8
		k := 0
		u := v
		for {
			tmp[k] = u8('0' + u % 10)
			k += 1
			u /= 10
			if u == 0 {break}
		}
		for i := k - 1; i >= 0; i -= 1 {put(out, n, string(tmp[i:i + 1]))}
	}
	dec(out, &n, i64(l.cursor));put(out, &n, " ")
	dec(out, &n, i64(l.anchor));put(out, &n, " ")
	dec(out, &n, i64(l.top));put(out, &n, " ")
	dec(out, &n, i64(l.wrap));put(out, &n, " ")
	dec(out, &n, i64(l.enc));put(out, &n, " ")
	dec(out, &n, i64(l.backup));put(out, &n, " ")
	udec(out, &n, l.mtime);put(out, &n, " ")
	dec(out, &n, l.size);put(out, &n, " ")
	put(out, &n, "1 " if l.bom else "0 ")
	dec(out, &n, i64(l.eol));put(out, &n, " ")
	dec(out, &n, i64(l.md_mode));put(out, &n, " ")
	put(out, &n, "1 " if l.table else "0 ")
	if len(l.bookmarks) == 0 {put(out, &n, "-")}
	for b, i in l.bookmarks {
		if i >= SESSION_BOOKMARKS_MAX {break}
		if i > 0 {put(out, &n, ",")}
		dec(out, &n, i64(b))
	}
	put(out, &n, " ")
	dec(out, &n, i64(l.header_mode));put(out, &n, " ")
	put(out, &n, l.path)
	put(out, &n, "\n")
	return n
}

// One tab's line for session_txt_make.
Session_Out :: struct {
	text:    string, // session_line_encode's, with its newline
	unsaved: bool, // it names a backup
}

// The text of session.txt: THE ONE WRITER of its layout, for session_save and for the
// adoption of a crash journal. `lines` and `active` are in the order of the tabs.
//
// A build up to 0.142.2 reads every line, but writes back only the first 64, and the
// unsaved text of a later tab is lost with that. So when there is one, the lines with
// unsaved text come first in the file, and a line `order` says which tab each line is:
// `order 70,0,1,...` when the first line is tab 70. Every older build skips that line and
// shows the tabs in the order of the file. `active` counts lines. `marks`: store_owed_lines.
//
// The third line and the last one are about the check sum (session_sum_line).
@(optimization_mode = "favor_size")
session_txt_make :: proc(lines: []Session_Out, active: int, seq: u64, allocator := context.temp_allocator, marks := "") -> string {
	mixed := false
	for l, i in lines {if l.unsaved && i >= SESSION_TABS_OLD {mixed = true}}
	sb := strings.builder_make(allocator)
	if !mixed {
		fmt.sbprintf(&sb, "newtpad-session 6\nactive %d\n%s\n", active, SESSION_CHECKED)
		for l in lines {strings.write_string(&sb, l.text)}
		fmt.sbprintf(&sb, "%sseq %d\n", marks, seq)
		session_sum_line(&sb, lines)
		return strings.to_string(sb)
	}
	order := make([dynamic]int, 0, len(lines), allocator)
	for l, i in lines {if l.unsaved {append(&order, i)}}
	for l, i in lines {if !l.unsaved {append(&order, i)}}
	first := 0
	for tab, i in order {if tab == active {first = i}}
	fmt.sbprintf(&sb, "newtpad-session 6\nactive %d\n%s\n", first, SESSION_CHECKED)
	for tab in order {strings.write_string(&sb, lines[tab].text)}
	strings.write_string(&sb, "order ")
	for tab, i in order {fmt.sbprintf(&sb, "%s%d", "," if i > 0 else "", tab)}
	fmt.sbprintf(&sb, "\n%sseq %d\n", marks, seq)
	session_sum_line(&sb, lines)
	return strings.to_string(sb)
}

// Which line comes at each place of the strip: the file's `order` line turned around, or
// the lines as they are when there is none, or one that does not name each of the `n`
// tabs once.
session_txt_order :: proc(lines: []string, n: int, allocator := context.temp_allocator) -> []int {
	at := make([]int, n, allocator)
	for &v, i in at {v = i}
	for l in lines {
		if !strings.has_prefix(l, "order ") {continue}
		got := make([]int, n, allocator)
		for &v in got {v = -1}
		k := 0
		rest := strings.trim_space(l[len("order "):])
		for tok in strings.split_iterator(&rest, ",") {
			tab, ok := strconv.parse_int(tok, 10)
			if !ok || k >= n || tab < 0 || tab >= n || got[tab] >= 0 {return at}
			got[tab] = k
			k += 1
		}
		return got if k == n else at
	}
	return at
}

// `sweep_backups` deletes the backup files the new session.txt does not name,
// never a pinned or reserved one (session_store). The crash filter passes false.
//
// A tab whose file already holds its current text (its last write succeeded at
// this revision) is named again without a collect or a write.
//
// `now` is the autosave's clock: a tab whose last write
// failed is skipped until its own retry time, and keeps naming its last good
// file. Zero (the exit save, the crash filter, tests) tries every tab.
@(optimization_mode = "favor_size")
session_save :: proc(a: ^App, sweep_backups := true, now := time.Tick{}) -> bool {
	dir, ok := session_dir()
	if !ok {
		return false
	}
	// Before the watch below: it has a watch of its own.
	for d in a.docs {if d != nil && !about_tab(d) {cell_out_make(d)}}
	// For the lists and the text of session.txt (editmem.odin): one that ran out of memory
	// is short, and the sweep below deletes every backup that is not on the list. Not for
	// the copies of the tabs' texts: a tab without one has its own answer below, and the
	// others are still saved.
	_, lists := edit_mem_begin()
	backups := pjoin({dir, "backups"})
	if backups == "" {return false}
	// Not the autosave: this one is complete when it returns.
	if now == {} {backup_runs_stop()}
	plat.dir_create(backups)
	st := session_store()
	store_owed_begin(a)

	out := make([dynamic]Session_Out, 0, len(a.docs), lists)
	active_idx := 0
	ti := 0
	// The numbers this session.txt names: after it commits, the only files the
	// sweep may not take (besides pins and reservations).
	named := make([dynamic]int, 0, 16, lists)
	// Every document whose backup this pass wrote or tried to write: if session.txt
	// then fails, nothing on disk names those backups, so each is flagged (A2).
	tried := make([dynamic]^Document, 0, 8, lists)
	// Recovered tabs whose text has reached a place the NEXT start opens: their
	// file in the Recovered folder goes once session.txt is on disk.
	settled := make([dynamic]^Document, 0, 4, lists)
	for d, slot in a.docs {
		if d == nil || about_tab(d) {continue}
		// skip the empty untitled scratch — nothing to restore
		if d.path == "" && !d.modified && d.pt.length == 0 {continue}

		// A Recovered tab not edited since it opened: its Recovered file holds it,
		// and the next start opens that file again. A backup of it as well would
		// be a second copy that a restore-off start reserves and a restore-on
		// start brings back as a duplicate, one more per start. Not in session.txt either, for the same reason. Unless the file is
		// gone, or no longer what Newtpad read or wrote there (another program
		// deleted or changed it): then it is backed up like any text.
		cell := cell_out(d) // a cell that is still open is unsaved text too
		cell_id := cell.id if cell != nil else 0
		// No memory for its text: as a write that failed. The last good backup can have it.
		cell_short := cell == nil && d.table_editing && d.cell_out.short
		if d.path == "" && cell == nil && !cell_short && recovered_holds(d) {continue}

		needs := doc_unsaved(d) || cell != nil || cell_short || (d.path == "" && d.pt.length > 0)
		// MAX_SESSION_TABS bounds the tabs a start reopens from their files; it
		// never drops unsaved text: a tab that needs a backup is always
		// written, whatever its position. Backup numbers are not bounded by it.
		if ti >= MAX_SESSION_TABS && !needs {
			// Out of session.txt, so the sweep takes its file: no good backup and
			// nothing failing, as for any clean tab below.
			d.backup_failed, d.backup_good = false, false
			d.backup_retry_at, d.backup_retry_s = {}, 0
			continue
		}

		// A file that is here only because another program waits for it is not a tab of the
		// next start. Its text is, while no file has it.
		if !needs && wait_visitor(a, d) {
			d.backup_failed, d.backup_good = false, false
			continue
		}

		backup_idx := -1
		// Cap the backup (see BACKUP_MAX): snapshotting a multi-GB buffer here
		// froze the autosave and risked an OOM crash. Skipping it never crashes and
		// never touches the live buffer; it only forgoes crash-protection for that
		// one huge dirty buffer, which the status bar flags.
		if needs && d.pt.length <= backup_max {
			// This document's own file number, taken once (session_store's block
			// comment). It never moves with the tab.
			if d.backup_slot == 0 {d.backup_slot = backup_number_new(a) + 1}
			n := d.backup_slot - 1
			if d.backup_good && d.backup_rev == d.revision && !backup_file_kept(backup_path(backups, n), d.backup_size) {
				// The file is gone, emptied or replaced since it was written: it is
				// not a good backup any more. Write it again below, and a failed
				// write then names nothing.
				d.backup_good = false
			}
			if d.backup_good && d.backup_rev == d.revision && d.backup_cell == cell_id && !cell_short {
				// The file already holds this text (checked just above): name it
				// again, write nothing.
				backup_idx = n
				d.backup_failed = false
				append(&tried, d)
			} else if d.backup_failed && now != {} && !backup_write_due(d.backup_retry_at, now) {
				// Failing, and its retry time has not come: keep naming the last
				// good file. The other tabs are written as usual.
				if d.backup_good {backup_idx = n}
			} else if now != {} && backup_run_goes(d, backup_path(backups, n)) {
				// A long text is written beside the window (save_run.odin). Until it is there
				// this pass goes on naming the last good file, and the next one names it.
				if d.backup_good {
					backup_idx = n
					append(&tried, d)
				}
			} else {
				content, have := base.pt_collect(&d.pt, context.temp_allocator) // internal UTF-8
				have = have && !cell_short
				if have && cell != nil {
					content = cell_out_put(cell, content)
					have = content != nil
				}
				if base.pt_faulted(&d.pt) {
					// A read of the original faulted mid-collect (06-06): `content`
					// holds zeros where text was, and on restore a backup BECOMES the
					// document. Keep naming the last good one instead. Peeked, not
					// taken -- the frame's recovery needs the flag.
					if d.backup_good {backup_idx = n}
				} else if bp := backup_path(backups, n); have && bp != "" && backup_write(bp, content) {
					backup_idx = n
					backup_done(d, d.revision, i64(len(content)))
					d.backup_cell = cell_id
					append(&tried, d)
				} else {
					// The write failed (a full disk, a share that dropped, a scanner
					// holding the temp), or there was no memory for the copy, which is
					// then empty. A failed atomic write leaves the old file
					// whole, and the file is this document's own: keep naming it.
					// Older edits beat none, and the sweep below used to delete the
					// only copy.
					if d.backup_good {backup_idx = n}
					backup_not_done(d, now if now != {} else base.tick())
					append(&tried, d)
				}
			}
		} else if needs && d.backup_good && backup_file_kept(backup_path(backups, d.backup_slot - 1), d.backup_size) {
			// It grew over the limit after its last backup. That older text stays named
			// until the tab is saved, discarded or closed: it is all that a kill or a
			// forced sign-out leaves.
			backup_idx = d.backup_slot - 1
			d.backup_failed = false
			d.backup_retry_at, d.backup_retry_s = {}, 0
		} else {
			// Clean, or too large from the start: no backup of it survives this save
			// (the sweep takes the file), and neither is a FAILED backup -- a buffer
			// over BACKUP_MAX has its own warning (doc_backup_skipped).
			d.backup_failed = false
			d.backup_good = false
			d.backup_retry_at, d.backup_retry_s = {}, 0
		}
		if backup_idx >= 0 {append(&named, backup_idx)}
		// A Recovered tab's file may go once its text is somewhere the next start
		// opens: a backup session.txt names, AND the next start
		// restores the session; or a real file it was saved to. With Restore
		// session off the next start does not read this session.txt, so the file
		// stays and the tab reopens from it until it is saved or discarded. THIS
		// text, not an older one: when the write above failed, `backup_idx` can name the
		// last good backup. recovered_keep takes that name away from a tab whose newest
		// text it wrote; this line holds even if it did not.
		if d.recovered_file != "" && ((session_restores(a) && backup_idx >= 0 && d.backup_rev == d.revision) || (!doc_unsaved(d) && d.path != "")) {append(&settled, d)}
		if slot == a.active {active_idx = ti}
		// mtime/size go in the line (format 2) so a restored dirty buffer knows what
		// the file looked like when we left it. Without them a restored buffer had a
		// zero stamp, the watcher compared it against the real file and reported a
		// change within a second of every launch -- on the hot-exit feature itself,
		// telling the user to reload away the work it had just restored.
		// had_bom and eol ride along too (format 3). doc_from_content sets neither,
		// so a restored dirty buffer forgot both: a UTF-8-BOM config file came back
		// BOM-less and a CRLF file came back LF, and the next save wrote it that way
		// -- which breaks Excel and PowerShell on the first, and produces a
		// whole-file diff on the second.
		// md_mode and table ride along too (format 4). Without them a restored
		// tab always came back .Off/false: leave a .md in Split, restart, and it
		// is plain text again -- and with a family default set (batch 2's
		// remember_views) the restore actively disagreed with what a fresh open
		// of the same file would have done. table_delim is NOT persisted: it is
		// re-derived from the path and first line by doc_view_apply, which is
		// cheaper than a field that can go stale against the file.
		// Bookmarks ride along too (format 5). Comma-separated with NO SPACES,
		// which is the load-bearing part: the path is still "the rest of the
		// line", so every field ahead of it has to be a single token or every
		// later split index moves.
		//
		// "-" for an empty set is NOT load-bearing and is not claimed to be --
		// strings.split_n emits an empty part for a doubled separator, so the
		// positions would survive an empty token (sabotage-verified: removing
		// the placeholder breaks nothing). It is here so a human reading
		// session.txt sees a field rather than a gap, and so a field appended
		// after it later is unambiguous by eye.
		// ONE encoder for the line (session_line_encode), shared with the crash
		// journal's adoption, so the two routes to session.txt cannot drift.
		ln := session_line_of(d, backup_idx)
		lb := make([]u8, session_line_cap(&ln), lists)
		append(&out, Session_Out{string(lb[:session_line_encode(&ln, lb)]), backup_idx >= 0})
		ti += 1
	}

	// The sequence: newer than any session.txt this process has seen here, and
	// the crash journal's base (emergency.odin).
	seq := max(plat.file_time_now(), st.seq + 1)
	body := session_txt_make(out[:], active_idx, seq, lists, store_owed_lines(a, backups, named[:], lists))
	sp := pjoin({dir, "session.txt"})
	if edit_mem_refused() {
		for d in a.docs {if d != nil && doc_unsaved(d) {d.backup_failed = true}}
		return false
	}
	if st.aside_owed {st.aside_owed = !session_put_aside(dir, true)} // still not kept: not written over
	if st.aside_owed || !plat.file_write_atomic(sp, transmute([]u8)body) {
		// The backups just written are named by nothing on disk: the old
		// session.txt names the old ones, or none. Say so on every such tab, and
		// the autosave retries. `committed` is unchanged: the old file
		// is still the one on disk.
		for d in tried {d.backup_failed = true}
		return false
	}
	st.seq, st.txt, st.txt_exists = seq, plat.file_stamp(sp), true
	clear(&st.committed)
	append(&st.committed, ..named[:])
	// The old session.txt is replaced: what it named binds nothing any more.
	clear(&st.named_old)
	st.named_unknown = false
	// A recovered text is now held by what the next start opens: its copy in the
	// Recovered folder can go. Only now, after session.txt, so a crash in between
	// leaves two copies, never none.
	// Read back first: this deletes a copy.
	for d in settled {
		if doc_unsaved(d) {
			t, tok := base.pt_collect(&d.pt, context.temp_allocator)
			if !tok || base.pt_faulted(&d.pt) || !kept_is(backup_path(backups, d.backup_slot - 1), t) {continue}
		} else if !plat.file_stamp_same(plat.file_stamp(d.path), d.disk_stamp) {
			continue // not the file that Newtpad wrote: another look at the next save
		}
		recovered_release(a, d, .Backup if doc_unsaved(d) else .Let_Go)
	}
	store_owed_settle(a, sp, transmute([]u8)body)
	// session.txt now names only the backups above; delete the rest, never a
	// pinned or reserved one. Every number in the folder, not a fixed range.
	{
		names, _ := plat.dir_entries(backups, context.temp_allocator)
		for n in names {
			idx, isb := backup_index_of(n)
			if (!sweep_backups || st.no_sweep) && !int_in(st.mine[:], idx) {continue}
			if !isb || int_in(named[:], idx) || int_in(st.reserved[:], idx) || session_pinned(idx) {continue}
			plat.file_delete(pjoin({backups, n}))
		}
	}
	return true
}

// The backup file of `d` holds its text as of revision `rev`.
backup_done :: proc(d: ^Document, rev: u64, size: i64) {
	d.backup_good, d.backup_rev, d.backup_size, d.backup_cell = true, rev, size, 0
	d.backup_failed = false
	d.backup_retry_at, d.backup_retry_s = {}, 0
}

// ...or it could not be written: the last good one is what there is.
backup_not_done :: proc(d: ^Document, now: time.Tick) {
	d.backup_failed = true
	d.backup_retry_s = BACKUP_RETRY_S if d.backup_retry_s == 0 else backup_retry_next(d.backup_retry_s)
	d.backup_retry_at = time.tick_add(now, time.Duration(d.backup_retry_s * f64(time.Second)))
}

// Once per frame (main.odin), never inside session_save, which also runs from
// the crash filter, where posting a notice would allocate and touch UI state.
// ONE Error card per failure episode for the whole app: posted when the first tab's backup fails, naming it, or counting
// the tabs when several fail at once; taken down as soon as no tab is failing
// -- a later backup succeeded, or the user saved the file. A new episode after
// that posts one new card. A card the user closes stays closed for that
// episode unless more tabs start failing than it named; the footer of each
// failing tab still warns.
backup_notice_settle :: proc(a: ^App) {
	n := 0
	one: ^Document
	for d in a.docs {
		if d != nil && d.backup_failed && doc_unsaved(d) {
			n += 1
			one = d
		}
	}
	// The card describes the tabs failing NOW: when that set changes (A saved
	// while B still fails), a card still up is replaced. One the user closed
	// stays closed while no more tabs fail than it described; a tab beyond
	// those is news the user has not seen, and gets a new card. backup_card_n keeps the count the closed card gave.
	if n > 0 && a.backup_card {
		same := n == a.backup_card_n && (n != 1 || one.gen == a.backup_card_gen)
		up := a.notice != "" && a.notice_id == .Backup_Failed
		for w in a.notice_wait {if w.id == .Backup_Failed {up = true}}
		if !same && up {
			notice_clear_for(a, .Backup_Failed, a.backup_card_gen)
			a.backup_card = false
		} else if !same && n > a.backup_card_n {
			a.backup_card = false
		}
	}
	if n > 0 && !a.backup_card {
		if n == 1 {
			msg := fmt.tprintf("Newtpad could not back up the unsaved changes in %s. If Newtpad closes now, those changes may be lost. Save the file to keep them.", doc_name_said(one))
			notice_error(a, msg, .Backup_Failed, {{"Save", .Save, ""}}, one.gen)
			a.backup_card_gen = one.gen
		} else {
			msg := fmt.tprintf("Newtpad could not back up the unsaved changes in %d tabs. If Newtpad closes now, those changes may be lost. Save the files to keep them.", n)
			notice_error(a, msg, .Backup_Failed)
			a.backup_card_gen = 0
		}
		a.backup_card = true
		a.backup_card_n = n
	} else if n == 0 && a.backup_card {
		notice_clear_for(a, .Backup_Failed, a.backup_card_gen)
		a.backup_card = false
	}
}

// How long the commits of backup files may still wait for a file that another program
// holds, all together; negative: each its own time. Set for one session_keep. When it is
// used up, a held file fails at its first try, which costs nothing there: a new number
// comes next. Never for session.txt or a Recovered file, which have no second place.
CLOSE_BACKUP_WAIT_MS :: 1000
@(private = "file")
g_backup_wait_ms := -1

@(private = "file")
backup_write :: proc(path: string, content: []u8) -> bool {
	plat.commit_wait_left_ms = g_backup_wait_ms
	defer {
		g_backup_wait_ms = plat.commit_wait_left_ms
		plat.commit_wait_left_ms = -1
	}
	return plat.file_write_atomic(path, content)
}

// Whether a backup this session wrote is still on disk as written: a file (not
// a directory) of `size` bytes. One attribute read, no open, so every save may
// ask it, the exit and crash saves included. It allocates only the wide path
// from the temp allocator, as the rest of session_save does. A same-size rewrite
// by another program is not caught; nothing but Newtpad writes this folder.
@(private = "file")
@(optimization_mode = "favor_size")
backup_file_kept :: proc(path: string, size: i64) -> bool {
	ex, dir := plat.path_exists(path)
	if !ex || dir {return false}
	st := plat.file_stamp(path)
	return st.ok && st.size == size
}

// Whether a failing tab's write is due at `now`. Pure.
backup_write_due :: proc(retry_at, now: time.Tick) -> bool {
	return retry_at == {} || time.tick_diff(retry_at, now) >= 0
}

// The earliest retry time of a tab whose backup is failing (zero: none).
session_next_retry :: proc(a: ^App) -> (t: time.Tick) {
	for d in a.docs {
		if d == nil || !d.backup_failed || !doc_unsaved(d) || d.backup_retry_at == {} {continue}
		if t == {} || time.tick_diff(d.backup_retry_at, t) > 0 {t = d.backup_retry_at}
	}
	return
}

// session.txt could not be written and its retry has not come (main.odin's
// txt_hold): the next start finds no edit made since the last good session.txt,
// in ANY tab, not only those the failed pass tried. Each frame while it is held,
// every tab that needs a backup is flagged, so its footer warns and the card
// counts it. The next good session_save clears the flags of
// the tabs it writes. A loop over the tabs; no I/O.
session_txt_held_flag :: proc(a: ^App) {
	for d in a.docs {
		if d == nil || d.backup_failed || d.pt.length > backup_max {continue}
		// An unedited Recovered tab is held by its Recovered file (O1).
		if d.recovered_file != "" && d.path == "" && d.revision == d.recovered_rev {continue}
		if doc_unsaved(d) {d.backup_failed = true}
	}
}

// Whether any tab's last backup failed: the autosave then keeps the session
// dirty and tries again after BACKUP_RETRY_S.
session_backup_failing :: proc(a: ^App) -> bool {
	for d in a.docs {if d != nil && d.backup_failed && doc_unsaved(d) {return true}}
	return false
}

// --- what a close would lose -------------------
//
// The next start shows an unsaved text in two cases: session.txt names a backup
// that holds it, or it is a file in the Recovered folder. A window that closes with
// a text in neither asks about it first (window_close_request), and a sign-out waits.

// Why closing now would lose a tab's text.
Close_Risk :: enum u8 {
	None, // nothing unsaved, or the next start has it
	No_Store, // this window has no store (session_use_window_store)
	Restore_Off, // the next start does not read the session
	Too_Large, // over backup_max: never backed up
	Backup_Failed, // it could not be written anywhere
}

// One tab a close must ask about.
Close_Text :: struct {
	slot: int,
	why:  Close_Risk,
}

// Whether the next start shows what session.txt names, as far as this window knows.
session_restores :: proc(a: ^App) -> bool {return a.settings.restore_session && !a.restore_unsure}

// Whether `d` holds unsaved text at all. An untitled tab that was typed into and
// emptied again is `doc_unsaved`, and there is nothing in it to lose.
@(private = "file")
close_has_text :: proc(d: ^Document) -> bool {
	return d != nil && doc_unsaved(d) && (d.path != "" || d.pt.length > 0)
}

// Why closing NOW would lose `d`'s text, as the disk is. A text is kept in two ways
// only: its Recovered file still holds it; or the session.txt on disk names a backup
// of exactly this revision (`committed` is that file's list, also after a write of
// it that failed).
@(private = "file")
@(optimization_mode = "favor_size")
session_risk :: proc(a: ^App, d: ^Document, owns: bool) -> Close_Risk {
	if !close_has_text(d) || recovered_holds(d) {return .None}
	if !owns {return .No_Store}
	if !session_restores(a) {return .Restore_Off}
	if d.pt.length > backup_max {return .Too_Large}
	if d.backup_slot > 0 && d.backup_good && d.backup_rev == d.revision && int_in(session_store().committed[:], d.backup_slot - 1) {return .None}
	return .Backup_Failed
}

// Whether a sign-out now would lose a text for a reason that is known already:
// session_risk's questions, answered from flags and numbers alone. The frame loop
// asks this once per frame, so it touches no disk, and a tab that is only waiting
// for its next autosave is no reason.
session_risk_known :: proc(a: ^App, owns: bool) -> bool {
	for d in a.docs {
		if !close_has_text(d) || (d.recovered_file != "" && d.revision == d.recovered_rev) {continue}
		if !owns || !session_restores(a) || d.pt.length > backup_max || d.backup_failed {return true}
	}
	return false
}

// Put every unsaved text where the next start shows it, trying harder than the
// autosave does, and return the tabs whose text is still nowhere, in tab order
// (temp-allocated). Before a window closes, at a sign-out, and when the graphics
// device is gone for good. Three tries for a text:
//   1. session_save, now, whatever the tab's retry time says;
//   2. a new backup number: another program can hold the old file open;
//   3. a file in the Recovered folder, which every start reopens.
// The save on the way out (main.odin) runs session_save once more, and it takes
// nothing of this back: a new number is the tab's own from here on, and a Recovered
// file goes only when a backup of the same text is named.
//
// `owns` false: this window has no store, and session.txt is another process's.
// `forced`: nobody can be asked (the session is ending, there is no device to draw a
// question with). A text of a window with no store, or with Restore session off,
// then goes to the Recovered folder: a backup would be on disk at best, and the next
// start would say nothing about it.
session_keep :: proc(a: ^App, owns, can_sweep: bool, forced := false) -> [dynamic]Close_Text {
	risks := make([dynamic]Close_Text, 0, 4, context.temp_allocator)
	unsaved := false
	for d in a.docs {
		pieces_keep(d)
		if d != nil && doc_unsaved(d) {unsaved = true}
	}
	if !unsaved {return risks}
	// What the next start will read, not what this window read at its own.
	if restore, known := settings_restore_next(); known {
		a.settings.restore_session, a.restore_unsure = restore, false
	} else {
		a.restore_unsure = true
	}
	// One waiting time for all the backup files that other programs hold: each would
	// take 300 ms of its own, with the window frozen.
	g_backup_wait_ms = CLOSE_BACKUP_WAIT_MS
	defer g_backup_wait_ms = -1
	if owns && session_save(a, can_sweep) {
		renumbered := false
		for d in a.docs {
			if session_risk(a, d, owns) == .Backup_Failed && backup_renumber(a, d) {renumbered = true}
		}
		if renumbered {session_save(a, can_sweep)} // names the new files
	}
	for d in a.docs {
		why := session_risk(a, d, owns)
		if why == .Backup_Failed || (forced && (why == .Restore_Off || why == .No_Store)) {recovered_keep(a, d)}
	}
	for d, i in a.docs {
		if why := session_risk(a, d, owns); why != .None {append(&risks, Close_Text{i, why})}
	}
	return risks
}

// `d`'s text under a backup number of its own that no file has. Nothing changes
// when that fails too: the old number, and the last good backup under it, stay the
// tab's. When it works, the caller's session_save names the new file, and only then
// does the sweep take the old one.
@(private = "file")
backup_renumber :: proc(a: ^App, d: ^Document) -> bool {
	dir, ok := session_dir()
	if !ok {return false}
	content := base.pt_collect(&d.pt, context.temp_allocator)
	if base.pt_faulted(&d.pt) || len(content) != d.pt.length {return false} // not the whole text (session_save)
	n := backup_number_new(a)
	if !kept_write(backup_path(pjoin({dir, "backups"}), n), content) {return false}
	d.backup_slot = n + 1
	d.backup_good = true
	d.backup_rev = d.revision
	d.backup_size = i64(len(content))
	d.backup_failed = false
	d.backup_retry_at, d.backup_retry_s = {}, 0
	return true
}

// `d`'s text as a file in the Recovered folder. The tab is held by that file from
// then on, as a tab that a start reopened from there is, until it is edited, saved
// or closed: one set of rules for both (recovered_holds, recovered_release).
@(optimization_mode = "favor_size")
recovered_keep :: proc(a: ^App, d: ^Document) -> bool {
	if d.pt.length > backup_max {return false} // recovered_open would not open it
	content := base.pt_collect(&d.pt, context.temp_allocator)
	if base.pt_faulted(&d.pt) || len(content) != d.pt.length {return false}
	name := doc_display_name(d)
	if d.path == "" {
		name = strings.trim_prefix(name, RECOVERED_TITLE)
		if doc_text_name(d) != "" {name = text_file_name(content)}
	}
	dst, ok := recovered_free_path(max(d.backup_slot - 1, 0), name, plat.process_id())
	if !ok || !kept_write(dst, content) {return false}
	st := plat.file_stamp_id(dst)
	// An older text of this tab goes, now that the newer one is on disk.
	if !half_saved_move(d, dst) || filepath.base(d.recovered_file) != filepath.base(dst) {recovered_release(a, d)}
	d.recovered_file = strings.clone(dst)
	d.recovered_stamp = st
	d.recovered_rev = d.revision
	// No older backup of it is named any more: the next start would show that text
	// beside this one.
	d.backup_good = false
	d.backup_failed = false
	d.backup_retry_at, d.backup_retry_s = {}, 0
	return true
}

// Whether `d`'s text is safe in its Recovered file: not edited since it was read or
// written there, and the file still what it was then.
@(optimization_mode = "favor_size")
recovered_holds :: proc(d: ^Document) -> bool {
	if d.recovered_file == "" || d.revision != d.recovered_rev {return false}
	now := plat.file_stamp(d.recovered_file)
	return now.ok && d.recovered_stamp.ok && plat.file_stamp_same(now, d.recovered_stamp)
}


// Reopen the last session into `a` (which must be empty). Returns false if there
// is no session or nothing could be restored.
//
// This procedure deliberately NEVER calls app_apply_view_defaults, and that is a
// rule, not an omission. Every tab here is built directly (doc_open /
// doc_from_content) and then given the view the session recorded for that
// specific file; the family default is what a FRESH open falls back to when
// there is nothing better. Applying it on top would silently overwrite a view
// the user deliberately left set -- a .md tab left in Preview coming back as
// Split because the family default says so. Restore wins over the default,
// always. (The reasoning also lives at app_apply_view_defaults in app.odin, at
// the other end of the same rule.)
//
// The test that holds the line is viewmemtest's "session restore wins over the
// family default" case, sabotage-verified by wiring
// app_apply_view_defaults in here and watching it fail. Worth knowing before
// trusting it: that assertion was VACUOUS for eight tasks of batch 6 -- it
// expected md_mode == .Off against a session format that carried only `wrap`,
// so the value was constant whether this code was right or wrong. Format 4
// persists md_mode and it now asserts .Preview against a .Split family default,
// which is the version that can actually fail. If a future format change makes
// another of its values constant again, the case needs the same treatment.
// Put a session line's bookmark field back onto a restored tab, or refuse to.
//
// A bookmark is a byte offset into a specific sequence of bytes, so it is only
// meaningful against the file the session recorded. Three gates, in order:
//
//   - `from_backup` is the crash-safe copy of the buffer as we left it, so its
//     offsets are exactly the ones that were written. Always trusted.
//   - a clean tab is reopened from disk, so the offsets are only good if the
//     file is byte-for-byte what it was. The recorded stamp against the stamp
//     doc_open just took answers that, and a mismatch DROPS the whole set --
//     the same "trust disk for clean" reasoning an earlier change used for the buffer itself.
//     Restoring them anyway would put marks on lines nobody bookmarked, which
//     is worse than losing them, because it is silent.
//   - anything that is not a line start in the buffer that actually loaded is
//     dropped individually. That is defense against a stamp that did not move
//     (mtime granularity, a same-size in-place rewrite), and it is also what
//     keeps doc.bookmarks' invariant true for a set that came off disk rather
//     than out of the shift rules.
//
// Out-of-order or duplicate entries in the file are dropped by the same pass,
// so a hand-edited session.txt cannot break the sorted-list assumption that
// bookmark_find relies on.
@(private = "file")
session_restore_bookmarks :: proc(d: ^Document, marks: []int, stamp: plat.File_Stamp, from_backup: bool) {
	if len(marks) == 0 {return}
	if !from_backup {
		if !stamp.ok || !d.disk_stamp.ok {return}
		if stamp.mtime != d.disk_stamp.mtime || stamp.size != d.disk_stamp.size {return}
	}
	prev := -1
	for v in marks {
		if v <= prev || v > d.pt.length {continue}
		if v > 0 {
			one: [1]u8
			base.pt_read(&d.pt, v - 1, one[:])
			if one[0] != '\n' {continue}
		}
		append(&d.bookmarks, v)
		prev = v
		if len(d.bookmarks) >= SESSION_BOOKMARKS_MAX {break}
	}
}

// The change-detection baseline for a dirty tab rebuilt from its backup, with
// its `recorded` stamp from the session line (which has no file ID: the store
// never carries one -- adding fields would bump the format, and an older build
// reading a newer line takes the extra fields as part of the path, silently
// dropping clean tabs and restoring dirty ones under a bogus name).
//
// The identity is therefore read LIVE, through one handle opened here, and
// adopted only when that file's size and mtime are still the recorded ones --
// i.e. it is, as far as anything can tell, the file this buffer was edited
// against. A file that changed while Newtpad was closed keeps the recorded,
// ID-less stamp: the watcher then sees a size or mtime difference and reports
// it, and with no ID the merge's identity gate answers "cannot tell", as it
// did before IDs existed. Adopting the new file's ID there would be wrong --
// it would vouch for a file the buffer never saw.
//
// One open per restored dirty tab, on the UI thread, beside the read of its
// backup (plat.file_stamp_id's caller list).
//
// `there`: the file is there now, exactly as recorded.
session_restore_stamp :: proc(path: string, recorded: plat.File_Stamp) -> (s: plat.File_Stamp, there: bool) {
	// No usable record: the file was gone when the session was written (a dirty
	// tab whose file had been deleted), the file had changed under the tab
	// (session_stamp_of), or the line predates stamps (format 1).
	// The stamp stays NOT OK. It used to adopt the live stat, so a file another
	// program created at that path while Newtpad was closed looked like the one
	// this buffer was edited against, and Ctrl+S wrote over it with no question. Not ok against a file that exists is a
	// change: the save stage asks, and the watcher reports it (disk_changed). A
	// file that is still gone stays not ok on both sides, so the watcher says
	// nothing and Save writes it back, as before.
	if !recorded.ok {return}
	s = recorded
	live := plat.file_stamp_id(path)
	there = live.ok && live.size == recorded.size && live.mtime == recorded.mtime
	if there {s.vol, s.id = live.vol, live.id}
	return
}

// session_line_encode, read back: one tab's line, whatever build wrote it (`ver` is the
// format of the file). `form`: the line knows the BOM and the line ending. Not ok: no tab's
// line. The path and the bookmarks point into the line and the temp allocator.
//
// Every number is range-checked where a wrong one could be an invalid enum: every switch
// on it would fall through. The positions are clamped to the text when it is there.
@(optimization_mode = "favor_size")
session_line_decode :: proc(line: string, ver: int) -> (l: Session_Line, form, ok: bool) {
	nf := 7 // the path is last and may have spaces, so the split count is the field count
	switch {
	case ver >= 6:
		nf = 15
	case ver == 5:
		nf = 14
	case ver == 4:
		nf = 13
	case ver == 3:
		nf = 11
	case ver == 2:
		nf = 9
	}
	p := strings.split_n(line, " ", nf, context.temp_allocator)
	if len(p) < 6 || (ver == SESSION_FORMAT && len(p) != nf) {return}
	for x in p[:6] {if _, isn := strconv.parse_int(x, 10); !isn {return}}
	l.cursor, l.anchor, l.top = pint(p[0]), pint(p[1]), pint(p[2])
	l.wrap = pint(p[3]) // 2: field wrap, word wrap underneath
	if l.wrap < 0 || l.wrap > 2 {l.wrap = 1}
	if v := pint(p[4]); v >= 0 && v <= int(max(base.Encoding)) {l.enc = v}
	l.backup = pint(p[5])
	if ver >= 2 && len(p) >= 8 {l.mtime, l.size = u64(pint(p[6])), i64(pint(p[7]))}
	if ver >= 3 && len(p) >= 10 {
		l.bom, form = pint(p[8]) != 0, true
		if v := pint(p[9]); v >= 0 && v <= int(max(base.Line_Ending)) {l.eol = v}
	}
	if ver >= 4 && len(p) >= 12 {
		if m := pint(p[10]); m >= int(Md_Mode.Off) && m <= int(Md_Mode.Split) {l.md_mode = m}
		l.table = pint(p[11]) != 0
	}
	if ver >= 5 && len(p) >= 13 && p[12] != "-" {
		marks := make([dynamic]int, 0, 8, context.temp_allocator)
		rest := p[12]
		for tok in strings.split_iterator(&rest, ",") {
			v, vok := strconv.parse_int(tok)
			if vok && v >= 0 {append(&marks, v)}
		}
		l.bookmarks = marks[:]
	}
	if ver >= 6 && len(p) >= 14 {
		if m := pint(p[13]); m >= int(Table_Header_Mode.Auto) && m <= int(max(Table_Header_Mode)) {l.header_mode = m}
	}
	if len(p) == nf {l.path = p[nf - 1]}
	return l, form, true
}

// The version of the file that a session line was written about. No time: unknown.
@(private = "file")
session_line_stamp :: proc(l: ^Session_Line) -> plat.File_Stamp {
	if l.mtime == 0 {return {}}
	return {mtime = l.mtime, size = l.size, ok = true}
}

// Put a restored tab, whose text is there, where its session line says: position, view,
// bookmarks, and what the line knows about its file.
@(optimization_mode = "favor_size")
session_tab_place :: proc(d: ^Document, l: ^Session_Line, form, from_backup: bool) {
	recorded := session_line_stamp(l)
	L := d.pt.length
	// The file can have changed since: the caret goes after a character that it is inside of.
	d.cursor = base.whole_land(&d.pt, l.cursor)
	d.anchor = base.whole_land(&d.pt, l.anchor)
	d.top = clamp(l.top, 0, L)
	// After the position clamps, not before: doc_view_apply re-anchors
	// doc.top to a line start when a line-scrolled view is on.
	view := Doc_View{wrap = l.wrap != 0, md_mode = Md_Mode(l.md_mode), table = l.table, table_header_mode = Table_Header_Mode(l.header_mode), field_wrap = l.wrap == 2}
	if start_careful() {d.plain_view, d.plain_kept = view, true}
	doc_view_apply(d, view)
	// A buffer rebuilt from a backup has never been stat'd (doc_from_content
	// sets no stamp), while doc_open already stamped the clean-tab case. Adopt
	// what the session recorded so an unchanged file stays quiet -- and a file
	// that genuinely changed while we were closed still reports.
	there := false
	if !d.disk_stamp.ok && d.path != "" {
		d.disk_stamp, there = session_restore_stamp(d.path, recorded)
	}
	// Same for the BOM and line endings, which doc_from_content does not set
	// either. Only for the backup path: doc_open detected both from the real
	// bytes and is authoritative for a clean tab.
	if from_backup && form {
		d.had_bom = l.bom
		d.eol = base.Line_Ending(l.eol)
	}
	// A text can be in a backup only because its file was gone: a share that was
	// away at the close. The file is there again, and holds that text: the tab
	// is clean, and follows it. Asked here, because the watcher has nothing to
	// report about a file with the recorded stamp. For any other stamp its first
	// poll asks the same (doc_merge_disk_change).
	if from_backup && there {doc_disk_same(d, d.disk_stamp, true)}
	session_restore_bookmarks(d, l.bookmarks, recorded, from_backup)
	if d.backup_good {d.backup_rev = d.revision} // the file holds exactly this buffer
}

// `from` overrides the store to read, and exists for exactly one caller:
// session_adopt_orphans, which restores the tabs of a torn-off window whose
// process died. Everything else passes nothing and gets this process's own store.
// Appends, so adopting orphans on top of an already-restored session keeps both.
//
// `rep`, when given, is told what the restore could NOT do: whether
// session.txt was read as a session at all, every line whose backup did not load
// (`lost`, with the line's path for the rescued file's name), and every backup
// that did (`held`). Nothing here deletes or moves a file; the rescue
// (session_rescue_backups) acts on the report.
@(optimization_mode = "favor_size")
session_restore :: proc(a: ^App, from := "", rep: ^Restore_Report = nil) -> bool {
	dir, ok := from, true
	if from == "" {dir, ok = session_dir()}
	if !ok {
		return false
	}
	// The closed-tab stack lives beside session.txt in its own file (recent.odin
	// says why it is not a section here). This window's own store only: adopted
	// orphans bring their tabs, not their history.
	if from == "" {closed_load(a)}
	backups := pjoin({dir, "backups"})
	txt := session_txt_read(dir, wait = from == "" && g_read_budget_ms > 0)
	if rep != nil {rep.txt = txt}
	if !txt.read {return false}
	when NEWTPAD_TESTS {start_crash_here("session")}
	// This store's committed numbers: every backup this file names, loaded or not
	// (a lost one is moved or pinned; either way no new document may take it).
	// An adopted orphan's numbers are its own store's, not ours.
	if from == "" {clear(&session_store().committed)}

	restored := 0
	active_slot := 0
	here := len(a.docs) if from != "" else 0 // tabs that an adopted one can be the same as
	restored_slots := make([dynamic]int, 0, 16, context.temp_allocator)
	tabs := txt.tabs[:]
	if from == "" {for t in tabs {if t.l.backup >= 0 {append(&session_store().committed, t.l.backup)}}}
	for ti in session_txt_order(txt.lines, len(tabs)) {
		l := &tabs[ti].l
		bidx, path := l.backup, l.path
		// A tab of a backup file, which only older builds make: its text, and no file.
		own := ""
		if store_backup_named(path) && store_backup_is(path) {path, own = "", path}
		// A file with more tabs than any build writes: the unsaved texts all come back,
		// and the files are still on the disk.
		if bidx < 0 && restored >= MAX_SESSION_TABS {continue}

		if bidx < 0 && path != "" {
			open := false
			for o in a.docs[:here] {if o != nil && o.path != "" && save_same_path(o.path, path) {open = true;break}}
			if open {continue}
		}
		d := new(Document)
		created := false
		// "the session RECORDED a backup" (bidx >= 0) is not "the backup LOADED".
		// A missing, swept or unreadable backup falls through to doc_open below,
		// which is a reopen FROM DISK -- so everything that is only true of a
		// restored buffer (the recorded BOM/EOL, and above all the bookmark
		// offsets, which describe the bytes we wrote, not the bytes on disk) must
		// key off this and not off bidx.
		from_backup := false
		if bidx >= 0 { // dirty/untitled: restore content from the backup
			content, cerr := session_read_backup(backup_path(backups, bidx))
			if o := doc_twin(a.docs[:here], path, content) if cerr else nil; o != nil {
				// This text is here already, and this store goes when that tab is saved.
				if rep != nil {
					append(&rep.held, bidx)
					append(&rep.gens, o.gen)
				}
				delete(content)
				free(d)
				continue
			}
			if cerr && !doc_from_content_into(d, content, path, base.Encoding(l.enc)) {
				delete(content) // no memory: as a backup that could not be read
				cerr = false
			}
			if cerr {
				created = true
				from_backup = true
				d.backup_size = i64(len(content))
				// The document takes the number of the file it came from (backup
				// numbers follow documents), unless another restored tab already
				// holds it (a hand-edited or damaged session.txt), or the file is
				// another store's (an adopted orphan): then it takes a new number at
				// its first save, and the old file is never written by this tab.
				if from == "" {
					dup := false
					for o in a.docs {if o != nil && o.backup_slot == bidx + 1 {dup = true;break}}
					if !dup {
						d.backup_slot = bidx + 1
						d.backup_good = true
					}
				}
				if rep != nil {append(&rep.held, bidx)}
			} else if rep != nil {
				// Not loaded: an untitled line is dropped and a line with a path
				// reopens from disk below, and either way this backup is the only
				// copy of the edits. The rescue moves it out.
				append(&rep.lost, Lost_Backup{index = bidx, path = strings.clone(path, context.temp_allocator)})
			}
		}
		if !created && own != "" {created = store_backup_copy(d, own)}
		waits := !created && path != "" && a.later.on && tab_later_make(a, d, l, session_line_stamp(l))
		if waits {
			created = true
		} else if !created && path != "" { // clean tab: reopen from disk
			why: plat.Open_Why
			created = doc_open_into(d, path, nil, &why)
			// The tab is gone from the strip, so it is said (open_fails_say).
			if !created {append(&a.open_failed, Open_Failed{strings.clone(path), why})}
		}
		if created {
			if !waits {session_tab_place(d, l, tabs[ti].form, from_backup)}
			// In the order of the tabs (session_txt_order), and app_add appends, so the
			// rail is exactly as it was left -- restore is a second, independent route to a
			// scrambled rail and is pinned by `newtpad taborder` as well. `active` is the
			// number of a line in the file, not a slot.
			slot := app_add(a, d)
			append(&restored_slots, slot)
			if from_backup && rep != nil {append(&rep.gens, d.gen)}
			if ti == txt.active {active_slot = slot}
			restored += 1
		} else {
			free(d) // missing file / backup — skip this tab
		}
	}

	if restored == 0 {
		return false
	}
	// EVERY restored tab goes into the MRU, not just the active one. app_add does
	// not touch it, so restore used to leave `mru == [active]`, and closing that
	// one tab found the MRU empty with the rest of the session still open -- the
	// undeleteable untitled tab (audit 2026-12-09, 08-01; app_close now also falls
	// back to a live slot on its own).
	//
	// In order of DISTANCE from the active tab, right neighbor first: active,
	// +1, -1, +2, -2, ... A restored session has no real recency to replay, and
	// display order was the first guess -- which made closing tab 7 of 10 jump to
	// tab 1. Distance order makes the first close after a relaunch land on the
	// right-hand neighbor, which is also what app_close's own strip fallback
	// picks, so the two halves of this fix agree about where a close goes.
	// Behind whatever the MRU already holds (an adopted orphan restores INTO a
	// live App), then the active tab moved to the front by app_activate.
	center := 0
	for s, i in restored_slots {if s == active_slot {center = i;break}}
	by_distance := make([dynamic]int, 0, len(restored_slots), context.temp_allocator)
	append(&by_distance, restored_slots[center])
	for k := 1; len(by_distance) < len(restored_slots); k += 1 {
		if center + k < len(restored_slots) {append(&by_distance, restored_slots[center + k])}
		if center - k >= 0 {append(&by_distance, restored_slots[center - k])}
	}
	later_rank(a, by_distance[:])
	for s in by_distance {
		in_mru := false
		for m in a.mru {if m == s {in_mru = true;break}}
		if !in_mru {append(&a.mru, s)}
	}
	// The one in front is read now; when its file does not open, the nearest that does is in
	// front.
	for s in by_distance {
		if tab_load_now(a, s) {
			app_activate(a, s)
			return true
		}
	}
	return false
}
