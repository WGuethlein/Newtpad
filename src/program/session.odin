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
//
// Every later format APPENDS fields ahead of the path and bumps the version;
// the reader keeps a tolerant ladder so a session written by any older build
// still restores (see session_restore's per-version field counts). Format 5's
// field is the bookmark list.
//
// The markdown preview's PIXEL scroll offset (doc.md_top, UI spec 9.1 item 4)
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

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:time"
import base "src:base"
import plat "src:platform"

MAX_SESSION_TABS :: 64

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

// Whether a dirty buffer is too large to auto-back-up, so its unsaved edits are
// not crash-protected until saved. Surfaced in the status bar.
doc_backup_skipped :: proc(d: ^Document) -> bool {
	return d != nil && d.modified && d.pt.length > BACKUP_MAX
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
// about the file on disk (HANDOFF §6fe, review round 1).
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
	// The same ceiling session_save applies to a backup, for the same measured
	// reason: this is a full in-memory copy plus a full write on the main thread,
	// and at multi-GB that is a multi-second freeze and a real OOM risk. A tab
	// that cannot be backed up cannot be handed over either, and tab_can_detach
	// refuses it before this is ever called.
	carries := d.modified || d.path == ""
	if carries && d.pt.length > BACKUP_MAX {return false}
	content: []u8
	if carries {
		content = base.pt_collect(&d.pt, context.temp_allocator)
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
		1 if d.modified else 0,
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
	copy(body, transmute([]u8)head)
	copy(body[len(head):], content)
	return plat.file_write_atomic(path, body)
}

// Read a handover file back. The file is DELETED whether or not it parsed: it is
// a one-shot transfer, and a malformed one left on disk would be picked up by
// nothing and cleaned by nothing.
handover_read :: proc(path: string, allocator := context.allocator) -> (h: Handover, ok: bool) {
	raw, rok := plat.file_read_all(path, context.temp_allocator)
	plat.file_delete(path)
	if !rok {return {}, false}
	// Two newlines, then the rest is bytes. Found by scanning rather than by
	// splitting the whole thing into lines: the payload is arbitrary data and may
	// contain any number of newlines, so it must never be treated as lines.
	nl1 := strings.index_byte(string(raw), '\n')
	if nl1 < 0 {return {}, false}
	ver := string(raw[:nl1])
	if ver != HANDOVER_VERSION && ver != HANDOVER_VERSION_1 {return {}, false}
	rest := raw[nl1 + 1:]
	nl2 := strings.index_byte(string(rest), '\n')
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
		nl3 := strings.index_byte(string(payload), '\n')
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
doc_from_handover :: proc(d: ^Document, h: ^Handover) {
	if !h.modified && h.path != "" {
		if doc_open_into(d, h.path) {return}
	}
	doc_from_content_into(d, h.content, h.path, h.enc) // marks it modified
	d.had_bom, d.eol = h.had_bom, h.eol
	if h.path == "" || !h.modified {return}
	if h.stamp_ok {d.disk_stamp = plat.File_Stamp{mtime = h.stamp_mtime, size = h.stamp_size, ok = true}}
	d.disk_changed = h.disk_changed
	d.disk_gone = h.disk_gone
	if h.hash_ok {
		d.disk_hash, d.disk_hash_size, d.disk_hash_ok = h.hash, h.hash_size, true
	}
}

@(private = "file")
pjoin :: proc(elems: []string) -> string {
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
// nowhere to put a backup. Wyatt asked for every tab to be draggable, so the
// second process needs a store rather than the gesture needing a rule. Its tabs
// are then backed up exactly like anyone else's; what makes them recoverable is
// session_adopt_orphans, which the next primary runs over any store whose window
// died without cleaning up.
@(private = "file")
session_dir_override: string

session_use_window_store :: proc() {
	base_dir, ok := session_root()
	if !ok {return}
	dir := pjoin({base_dir, "windows", fmt.tprintf("%d", plat.process_id())})
	plat.dir_create(pjoin({base_dir, "windows"}))
	plat.dir_create(dir)
	session_dir_override = strings.clone(dir)
	// Held open for the life of the process. It is what tells a later launch
	// whether this window is still alive: the pid in the directory name cannot,
	// because pids are reused, and a store adopted from a LIVE window would move
	// its tabs out from under it.
	plat.lock_hold(pjoin({dir, "lock"}))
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
session_adopt_orphans :: proc(a: ^App) -> int {
	root, ok := session_root()
	if !ok {return 0}
	wdir := pjoin({root, "windows"})
	names, nok := plat.dir_entries(wdir, context.temp_allocator)
	if !nok {return 0}
	adopted := 0
	for name in names {
		d := pjoin({wdir, name})
		if !plat.lock_try(pjoin({d, "lock"})) {continue} // still open in a live window
		if session_restore(a, d) {adopted += 1}
		// REMOVED WHEN ITS session.txt WAS READABLE, adopted tabs or not.
		//
		// The distinction that matters is "could we read it", NOT "did it give us
		// anything". A store whose file cannot be read may still hold backups -- the
		// unsaved work of the window that died -- and deleting it on a transient
		// read error would destroy exactly what this mechanism exists to preserve.
		// But a store that reads fine and simply holds no tabs is finished business,
		// and leaving it means retrying it on every launch forever: a real one of
		// those was found in %APPDATA%\Newtpad\windows on 2026-08-02, header intact,
		// zero tabs, no backups, immortal.
		//
		// A store with no session.txt at all goes too. session_save writes the
		// backups BEFORE the file that names them (this file's header), so a crash
		// between the two leaves backups nothing can ever name.
		if readable, _ := plat.file_read_all(pjoin({d, "session.txt"}), context.temp_allocator); readable != nil {
			plat.dir_remove_all(d)
		} else if ex, _ := plat.path_exists(pjoin({d, "session.txt"})); !ex {
			plat.dir_remove_all(d)
		}
	}
	return adopted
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
	plat.lock_release()
}

// The store this process actually uses -- the per-window one when it has been
// claimed, the shared one otherwise.
session_dir :: proc() -> (dir: string, ok: bool) {
	if session_dir_override != "" {return session_dir_override, true}
	return session_root()
}

// The shared store, ignoring any per-window override. Split out because
// session_use_window_store and session_adopt_orphans both need the ROOT while
// session_dir may already be answering with a window's own subdirectory.
session_root :: proc() -> (dir: string, ok: bool) {
	if over := os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator); over != "" {
		plat.dir_create(over)
		return over, true
	}
	appdata := os.get_env("APPDATA", context.temp_allocator)
	if appdata == "" {
		return "", false
	}
	dir = pjoin({appdata, "Newtpad"})
	plat.dir_create(dir) // ignore "already exists"
	return dir, true
}

@(private = "file")
backup_path :: proc(backups: string, i: int) -> string {
	return fmt.tprintf("%s%cbackup-%d", backups, filepath.SEPARATOR, i)
}

// Remove orphan atomic-write temp files (file_write_atomic uses "<path>.newtpad~")
// left by a crash mid-write. Bounded scan; runs once at startup.
session_sweep_tmp :: proc() {
	dir, ok := session_dir()
	if !ok {
		return
	}
	backups := pjoin({dir, "backups"})
	plat.file_delete(fmt.tprintf("%s%csession.txt.newtpad~", dir, filepath.SEPARATOR))
	for i in 0 ..< MAX_SESSION_TABS {
		plat.file_delete(fmt.tprintf("%s.newtpad~", backup_path(backups, i)))
	}
	spool_sweep()
}

// --- the pin's spool directory (block-read spec D2) ---------------------------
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
	if over := os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator); over != "" {
		plat.dir_create(over)
		dir = pjoin({over, "spool"})
	} else {
		local := os.get_env("LOCALAPPDATA", context.temp_allocator)
		if local == "" {return "", false}
		root := pjoin({local, "Newtpad"})
		plat.dir_create(root)
		dir = pjoin({root, "spool"})
	}
	plat.dir_create(dir)
	return dir, true
}

// A fresh spool path for one pin, so the pin's CREATE_NEW does not collide. The
// pid and a per-process sequence are not enough on their own: a run that died
// without its handle closing (power loss -- DELETE_ON_CLOSE covers a crash) can
// leave spool-<pid>-1.tmp behind, the next run with the same pid then failed
// every pin with Pin_Fail.Spool until the startup sweep ran. So the name also
// carries the wall clock, and a name that exists is skipped.
spool_path_new :: proc() -> (path: string, ok: bool) {
	@(static) seq: int
	dir := spool_dir() or_return
	stamp := u64(time.time_to_unix_nano(time.now()))
	for _ in 0 ..< 16 {
		seq += 1
		path = fmt.tprintf("%s%cspool-%d-%d-%x.tmp", dir, filepath.SEPARATOR, os.get_pid(), seq, stamp)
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

// `sweep_backups` deletes backup files the new session doesn't reference. Only
// safe when this process actually owns the previous session's tabs; pass false
// when a session existed but could not be restored.
@(optimization_mode = "favor_size")
session_save :: proc(a: ^App, sweep_backups := true) -> bool {
	dir, ok := session_dir()
	if !ok {
		return false
	}
	backups := pjoin({dir, "backups"})
	plat.dir_create(backups)

	tb := strings.builder_make(context.temp_allocator)
	active_idx := 0
	ti := 0
	used: [MAX_SESSION_TABS]bool
	for d, slot in a.docs {
		if d == nil || ti >= MAX_SESSION_TABS {continue}
		// skip the empty untitled scratch — nothing to restore
		if d.path == "" && !d.modified && d.pt.length == 0 {continue}

		backup_idx := -1
		// Cap the backup (see BACKUP_MAX): snapshotting a multi-GB buffer here
		// froze the autosave and risked an OOM crash. Skipping it never crashes and
		// never touches the live buffer; it only forgoes crash-protection for that
		// one huge dirty buffer, which the status bar flags.
		if (d.modified || (d.path == "" && d.pt.length > 0)) && d.pt.length <= BACKUP_MAX {
			content := base.pt_collect(&d.pt, context.temp_allocator) // internal UTF-8
			if base.pt_faulted(&d.pt) {
				// A read of the original faulted mid-collect (06-06): `content`
				// holds zeros where text was, and on restore a backup BECOMES the
				// document. Keep the last good one instead of writing this. Peeked,
				// not taken -- the frame's recovery needs the flag.
				backup_idx = session_keep_backup(d, backups, ti, &used)
			} else if plat.file_write_atomic(backup_path(backups, ti), content) {
				backup_idx = ti
				used[ti] = true
				d.backup_slot = ti + 1
			} else {
				d.backup_slot = 0 // swept below as unused
			}
		} else {
			d.backup_slot = 0 // clean, or too large: no backup of it survives this save
		}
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
		bm := strings.builder_make(context.temp_allocator)
		for b, i in d.bookmarks {
			if i >= SESSION_BOOKMARKS_MAX {break}
			if i > 0 {strings.write_byte(&bm, ',')}
			strings.write_int(&bm, b)
		}
		bm_field := strings.to_string(bm)
		if bm_field == "" {bm_field = "-"}

		fmt.sbprintf(
			&tb,
			"%d %d %d %d %d %d %d %d %d %d %d %d %s %d %s\n",
			d.cursor,
			d.anchor,
			d.top,
			// 2 = field wrap (HANDOFF §6dy). No format bump: an older build reads
			// `!= 0` and gets word wrap, a safe degradation.
			2 if d.field_wrap else (1 if d.wrap else 0),
			int(d.enc),
			backup_idx,
			d.disk_stamp.mtime,
			d.disk_stamp.size,
			1 if d.had_bom else 0,
			int(d.eol),
			int(d.md_mode),
			1 if d.table else 0,
			bm_field,
			// The user's ANSWER, not the resolved bool. Persisting the resolution
			// would freeze a guess into a decision: a file whose heuristic answer
			// was "headerless" would come back as though a person had said so, and
			// would then teach the family default and never be re-judged when its
			// contents changed. Auto restores as Auto and is decided again.
			int(d.table_header_mode),
			d.path,
		)
		ti += 1
	}

	body := fmt.tprintf("newtpad-session 6\nactive %d\n%s", active_idx, strings.to_string(tb))
	sp := pjoin({dir, "session.txt"})
	if !plat.file_write_atomic(sp, transmute([]u8)body) {
		return false
	}
	// session.txt now points only at backups we just wrote; delete the rest.
	if sweep_backups {
		for i in 0 ..< MAX_SESSION_TABS {
			if !used[i] {plat.file_delete(backup_path(backups, i))}
		}
	}
	return true
}

// The tab at session position `ti` cannot be backed up this time (its collect
// faulted). Keep its last good backup referenced, rather than writing zeros over
// it or dropping it -- the edits it holds are older than the buffer, but they are
// the user's, and a zero-filled backup would restore as the document.
//
// Backups are named by POSITION, so "its last good backup" is the file this
// document was last written to (backup_slot), which is position `ti` unless tabs
// moved since the last autosave. This pass writes positions in order, so:
//   - the same position: untouched, just keep referencing it;
//   - a LATER position: not yet overwritten this pass -- copy it to `ti`;
//   - an EARLIER one: already overwritten by another tab this pass. Nothing left
//     to keep; the tab restores from disk if the process dies before the next
//     clean autosave. Rare (a fault and a tab move inside one ~2 s window).
@(private = "file")
session_keep_backup :: proc(d: ^Document, backups: string, ti: int, used: ^[MAX_SESSION_TABS]bool) -> int {
	prev := d.backup_slot - 1
	switch {
	case prev == ti:
		used[ti] = true
		return ti
	case prev > ti && prev < MAX_SESSION_TABS:
		if b, ok := plat.file_read_all(backup_path(backups, prev), context.temp_allocator); ok {
			if plat.file_write_atomic(backup_path(backups, ti), b) {
				used[ti] = true
				d.backup_slot = ti + 1
				return ti
			}
		}
	}
	d.backup_slot = 0
	return -1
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
// family default" case (HANDOFF §6z), sabotage-verified by wiring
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
//     the same "trust disk for clean" reasoning §6b used for the buffer itself.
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
session_restore_bookmarks :: proc(d: ^Document, field: string, stamp: plat.File_Stamp, from_backup: bool) {
	if field == "" || field == "-" {return}
	if !from_backup {
		if !stamp.ok || !d.disk_stamp.ok {return}
		if stamp.mtime != d.disk_stamp.mtime || stamp.size != d.disk_stamp.size {return}
	}
	prev := -1
	rest := field
	for tok in strings.split_iterator(&rest, ",") {
		v, vok := strconv.parse_int(tok)
		if !vok || v <= prev || v < 0 || v > d.pt.length {continue}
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
session_restore_stamp :: proc(path: string, recorded: plat.File_Stamp) -> plat.File_Stamp {
	// No usable record: the file was gone when the session was written (a dirty
	// tab whose file had been deleted), or the line predates stamps (format 1).
	// The stamp stays NOT OK. It used to adopt the live stat, so a file another
	// program created at that path while Newtpad was closed looked like the one
	// this buffer was edited against, and Ctrl+S wrote over it with no question
	// (HANDOFF §6fe, review round 1). Not ok against a file that exists is a
	// change: the save stage asks, and the watcher reports it (disk_changed). A
	// file that is still gone stays not ok on both sides, so the watcher says
	// nothing and Save writes it back, as before.
	if !recorded.ok {return {}}
	s := recorded
	live := plat.file_stamp_id(path)
	if live.ok && live.size == recorded.size && live.mtime == recorded.mtime {
		s.vol, s.id = live.vol, live.id
	}
	return s
}

// `from` overrides the store to read, and exists for exactly one caller:
// session_adopt_orphans, which restores the tabs of a torn-off window whose
// process died. Everything else passes nothing and gets this process's own store.
// Appends, so adopting orphans on top of an already-restored session keeps both.
@(optimization_mode = "favor_size")
session_restore :: proc(a: ^App, from := "") -> bool {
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
	sp := pjoin({dir, "session.txt"})
	data, rerr := plat.file_read_all(sp, context.temp_allocator)
	if !rerr {
		return false
	}
	lines := strings.split_lines(string(data), context.temp_allocator)
	if len(lines) < 2 || !strings.has_prefix(lines[0], "newtpad-session") {
		return false
	}
	// Format 1 lines have no stamp fields. Read them rather than discarding a
	// session written by the previous build.
	ver := pint(strings.trim_space(lines[0][len("newtpad-session"):]))
	if ver < 1 {ver = 1}
	active := 0
	if strings.has_prefix(lines[1], "active ") {
		active = pint(lines[1][7:])
	}

	restored := 0
	active_slot := 0
	restored_slots := make([dynamic]int, 0, 16, context.temp_allocator)
	ti := 0
	for li in 2 ..< len(lines) {
		if len(lines[li]) == 0 {continue}
		// path is last and may contain spaces, so the split count is the field count
		nf := 7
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
		parts := strings.split_n(lines[li], " ", nf, context.temp_allocator)
		if len(parts) < 6 {continue}
		cursor := pint(parts[0])
		anchor := pint(parts[1])
		top := pint(parts[2])
		wrap := pint(parts[3]) != 0
		field_wrap := pint(parts[3]) == 2 // field wrap; word wrap underneath
		enc := base.Encoding(pint(parts[4]))
		bidx := pint(parts[5])
		stamp: plat.File_Stamp
		had_bom := false
		eol := base.Line_Ending.LF
		have_eol := false
		md_mode := Md_Mode.Off
		table := false
		header_mode := Table_Header_Mode.Auto
		bm_field := ""
		path := ""
		if ver >= 2 {
			if len(parts) >= 8 {
				mt := u64(pint(parts[6]))
				stamp = plat.File_Stamp{mtime = mt, size = i64(pint(parts[7])), ok = mt != 0}
			}
			if ver >= 3 {
				if len(parts) >= 10 {
					had_bom = pint(parts[8]) != 0
					eol = base.Line_Ending(pint(parts[9]))
					have_eol = true
				}
				if ver >= 4 {
					if len(parts) >= 12 {
						// Range-checked, not cast blind: an out-of-range integer
						// read off disk makes an invalid enum, and every switch on
						// it then falls through -- the same degrade-don't-corrupt
						// rule link_style and font_style follow in settings.odin.
						m := pint(parts[10])
						if m >= int(Md_Mode.Off) && m <= int(Md_Mode.Split) {
							md_mode = Md_Mode(m)
						}
						table = pint(parts[11]) != 0
					}
					if ver >= 5 {
						if len(parts) >= 13 {bm_field = parts[12]}
						if ver >= 6 {
							// Format 6: the user's answer about line 0, appended
							// after the bookmarks and ahead of the path, which is
							// where every added field goes. Range-checked like
							// md_mode above -- an out-of-range integer off disk
							// would make an invalid enum and every switch on it
							// would fall through.
							if len(parts) >= 14 {
								m := pint(parts[13])
								if m >= int(Table_Header_Mode.Auto) && m <= int(max(Table_Header_Mode)) {
									header_mode = Table_Header_Mode(m)
								}
							}
							path = parts[14] if len(parts) == 15 else ""
						} else {
							path = parts[13] if len(parts) == 14 else ""
						}
					} else {
						path = parts[12] if len(parts) == 13 else ""
					}
				} else {
					path = parts[10] if len(parts) == 11 else ""
				}
			} else {
				path = parts[8] if len(parts) == 9 else ""
			}
		} else {
			path = parts[6] if len(parts) == 7 else ""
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
			if content, cerr := plat.file_read_all(backup_path(backups, bidx), context.allocator); cerr {
				doc_from_content_into(d, content, path, enc)
				created = true
				from_backup = true
				d.backup_slot = bidx + 1 // a good backup: the one to keep if a later collect faults
			}
		}
		if !created && path != "" { // clean tab: reopen from disk
			created = doc_open_into(d, path)
		}
		if created {
			L := d.pt.length
			d.cursor = clamp(cursor, 0, L)
			d.anchor = clamp(anchor, 0, L)
			d.top = clamp(top, 0, L)
			// After the position clamps, not before: doc_view_apply re-anchors
			// doc.top to a line start when a line-scrolled view is on.
			doc_view_apply(d, Doc_View{wrap = wrap, md_mode = md_mode, table = table, table_header_mode = header_mode, field_wrap = field_wrap})
			// A buffer rebuilt from a backup has never been stat'd (doc_from_content
			// sets no stamp), while doc_open already stamped the clean-tab case. Adopt
			// what the session recorded so an unchanged file stays quiet -- and a file
			// that genuinely changed while we were closed still reports.
			if !d.disk_stamp.ok && d.path != "" {
				d.disk_stamp = session_restore_stamp(d.path, stamp)
			}
			// Same for the BOM and line endings, which doc_from_content does not set
			// either. Only for the backup path: doc_open detected both from the real
			// bytes and is authoritative for a clean tab.
			if from_backup && have_eol {
				d.had_bom = had_bom
				d.eol = eol
			}
			session_restore_bookmarks(d, bm_field, stamp, from_backup)
			// In FILE order, which IS display order: session_save walks a.docs in
			// slot order and writes one line per live tab, and `active` is that same
			// display index (ti), not a slot. app_add appends, so replaying the lines
			// top to bottom rebuilds the rail exactly as it was left -- restore is a
			// second, independent route to a scrambled rail and is pinned by
			// `newtpad taborder` as well.
			slot := app_add(a, d)
			append(&restored_slots, slot)
			if ti == active {active_slot = slot}
			restored += 1
		} else {
			free(d) // missing file / backup — skip this tab
		}
		ti += 1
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
	for s in by_distance {
		in_mru := false
		for m in a.mru {if m == s {in_mru = true;break}}
		if !in_mru {append(&a.mru, s)}
	}
	app_activate(a, active_slot)
	return true
}
