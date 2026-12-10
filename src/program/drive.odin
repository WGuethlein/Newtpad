// Layer: program -- the live driver: `newtpad drive --pipe <ns> ...`. DEBUG ONLY:
// the whole file is inside `when NEWTPAD_TESTS`, so a release exe has none of it
// (main.odin's release arm refuses `drive` with exit code 3 instead).
//
// docs/superpowers/specs/2026-12-09-live-driver-design.md is the design. In one
// paragraph: an agent connects to a named pipe, writes one JSON request line and
// reads one JSON reply line. A request becomes "steps", each step is input
// INJECTED before one frame of the real loop (platform/drive.odin), and the reply
// is written after the frame that consumed the last step has been rendered and
// presented -- so what a reply reports is what the owner would have seen.
//
// The JSON, the state dump and the command semantics live here because they name
// App and Document; every Win32 detail stays behind plat.drive_*.
package main

import "base:intrinsics"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import "core:unicode/utf8"
import base "src:base"
import plat "src:platform"
import ui "src:ui"

when NEWTPAD_TESTS {

	DRIVE_PROTOCOL :: 1

	DRIVE_USAGE :: `usage: newtpad drive --pipe <ns> [--hidden] [--pos X,Y] [--size W,H]
                     [--idle-exit SECONDS] [--parent-pid PID] [FILE...]

  A DEBUG-build instance driven over \\.\pipe\newtpad-drive-<ns>. <ns> is
  [a-z0-9-]{1,32}. NEWTPAD_SESSION_DIR must be set, and must not be (or be
  inside) %APPDATA%\Newtpad. --pos defaults to 2560,32; --idle-exit to 900
  (0 = never). Use tools\drive\newtpad_drive.py rather than starting this by
  hand: it copies the exe, hides the console and cleans up.`

	Drive_Args :: struct {
		ns:          string,
		hidden:      bool,
		x, y, w, h:  i32,
		idle_exit_s: int,
		parent_pid:  u32,
		files:       [dynamic]string,
	}

	// `newtpad drive ...` -> what to do. is_drive is false for every other command
	// line; err is non-empty (and the usage) when it IS a drive line that cannot
	// run. Pure, so drivetest can assert it.
	drive_parse_args :: proc(args: []string) -> (a: Drive_Args, is_drive: bool, err: string) {
		if len(args) < 2 || args[1] != "drive" {return}
		is_drive = true
		a.x, a.y, a.w, a.h = 2560, 32, 1280, 720
		a.idle_exit_s = 900
		pair :: proc(s: string) -> (x, y: i32, ok: bool) {
			c := strings.index_byte(s, ',')
			if c < 0 {return}
			xa, xok := parse_i64(s[:c])
			ya, yok := parse_i64(s[c + 1:])
			return i32(xa), i32(ya), xok && yok
		}
		i := 2
		for i < len(args) {
			arg := args[i]
			val := args[i + 1] if i + 1 < len(args) else ""
			switch arg {
			case "--pipe":
				a.ns = val
				i += 2
			case "--hidden":
				a.hidden = true
				i += 1
			case "--pos":
				ok: bool
				a.x, a.y, ok = pair(val)
				if !ok {return a, true, fmt.tprintf("drive: bad --pos %q\n%s", val, DRIVE_USAGE)}
				i += 2
			case "--size":
				ok: bool
				a.w, a.h, ok = pair(val)
				if !ok || a.w < 100 || a.h < 100 {return a, true, fmt.tprintf("drive: bad --size %q\n%s", val, DRIVE_USAGE)}
				i += 2
			case "--idle-exit":
				n, ok := parse_i64(val)
				if !ok || n < 0 {return a, true, fmt.tprintf("drive: bad --idle-exit %q\n%s", val, DRIVE_USAGE)}
				a.idle_exit_s = int(n)
				i += 2
			case "--parent-pid":
				n, ok := parse_i64(val)
				if !ok || n <= 0 {return a, true, fmt.tprintf("drive: bad --parent-pid %q\n%s", val, DRIVE_USAGE)}
				a.parent_pid = u32(n)
				i += 2
			case:
				if strings.has_prefix(arg, "--") {return a, true, fmt.tprintf("drive: unknown option %q\n%s", arg, DRIVE_USAGE)}
				append(&a.files, arg)
				i += 1
			}
		}
		if a.ns == "" {return a, true, fmt.tprintf("drive: --pipe <ns> is required\n%s", DRIVE_USAGE)}
		if !drive_ns_valid(a.ns) {return a, true, fmt.tprintf("drive: namespace %q is not [a-z0-9-]{{1,32}}\n%s", a.ns, DRIVE_USAGE)}
		return
	}

	@(private = "file")
	parse_i64 :: proc(s: string) -> (n: i64, ok: bool) {
		t := strings.trim_space(s)
		if t == "" {return}
		neg := t[0] == '-'
		if neg {t = t[1:]}
		if t == "" {return}
		for c in t {
			if c < '0' || c > '9' {return}
			n = n * 10 + i64(c - '0')
		}
		return -n if neg else n, true
	}

	drive_ns_valid :: proc(ns: string) -> bool {
		if len(ns) == 0 || len(ns) > 32 {return false}
		for c in ns {
			if !((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-') {return false}
		}
		return true
	}

	// Is `dir` one of `roots` (plat.drive_forbidden_roots: the real store and the
	// install directory, from the known-folder API and from the environment), or
	// inside one? Both sides in plat.drive_canonical_path's one spelling -- full
	// path, 8.3 names expanded, lower case -- so `%APPDATA%\newtpad\.\x` and
	// `C:\Users\WYATT~1\...` are caught as well. Returns the root it hit.
	drive_session_dir_refused :: proc(dir: string, roots: []string) -> (hit: string, refused: bool) {
		full := plat.drive_canonical_path(dir)
		for r in roots {
			if r == "" {continue}
			if full == r || strings.has_prefix(full, fmt.tprintf("%s\\", r)) {return r, true}
		}
		return "", false
	}

	// A second driven launch in a namespace that already has one. Exits: the
	// single-instance hand-off would raise the first one's window (main.odin).
	drive_refuse_second :: proc() {
		fmt.eprintfln("drive: namespace %q already has a driven instance -- a second launch is refused (a same-namespace hand-off is T6 work)", g_driver.args.ns)
		os.exit(2)
	}

	// --- the driver --------------------------------------------------------------

	Drive_Act_Kind :: enum u8 {
		Chord, // key + its modifiers; key == .None with r != 0 is a typed rune under them
		Rune, // one typed character (US table)
		Mod_Down,
		Mod_Up,
		Activate,
	}

	Drive_Act :: struct {
		kind:             Drive_Act_Kind,
		frame:            int, // which injection frame of the command this belongs to
		key:              plat.Key,
		ctrl, shift, alt: bool,
		r:                rune,
		mod:              plat.Drive_Mod,
		active:           bool,
	}

	Drive_Section :: enum u8 {
		Window,
		Tabs,
		Doc,
		Overlay,
		Status,
		Notice,
		Settings,
		Jobs,
		Filter,
	}

	Drive_Cmd :: struct {
		line:      string, // the request as received (owned)
		id:        string, // the id's JSON text, echoed back (owned)
		name:      string, // owned
		acts:      [dynamic]Drive_Act,
		n_frames:  int, // injection frames; 0 = reply after the frame it arrived in
		next:      int, // the next injection frame to run
		err_code:  string, // static strings
		err_msg:   string, // owned
		sections:  bit_set[Drive_Section],
		quit_kill: bool,
		fg_before: plat.Drive_Fg,
		shot:      bool,
		extra:     string, // owned: command-specific reply fields, ",\"k\":v..."
		// `wait`: real time (ms) or idle, after any frames. Pending while set.
		wait_ms:   i64,
		wait_idle: bool,
		timeout:   i64, // ms, for wait idle
		wait_t0:   time.Tick, // real time the wait began
		wait_v0:   i64, // vclock_ms when it began (wait ms moves the clock with it)
		waiting:   bool, // the wait has not been satisfied yet
	}

	// What the frame loop knows that the driver cannot reach from App: locals of
	// main(). Built at the hook.
	Drive_Frame :: struct {
		session_dirty: bool,
	}

	Driver :: struct {
		on:          bool,
		args:        Drive_Args,
		pipe:        plat.Drive_Pipe,
		pipe_name:   string,
		pipe_open:   bool,
		session_dir: string,
		transcript:  string,
		shots_dir:   string,
		frame:       u64,
		cur:         ^Drive_Cmd,
		last_cmd:    time.Tick, // real time, for --idle-exit
		closing:     bool,
		window:      ^plat.Window,
		gfx:         ^plat.Gfx, // for the screenshot capture; set at the first frame_end
		shot_path:   string, // the last screenshot's raw file (owned)
		shot_w:      i32,
		shot_h:      i32,
		// The virtual clock (app_now): the real tick at drive start plus vclock_ms,
		// which moves only when a command advances it (spec §5).
		epoch:       time.Tick,
		vclock_ms:   i64,
	}

	g_driver: Driver

	// main()'s hook, before anything else reads the command line or the session
	// store. Exits the process on a bad line rather than returning: a drive line
	// that cannot run must never fall through to the GUI (spec §6, the fall-through
	// trap), and must never reach instance_send_open.
	drive_main_args :: proc() {
		a, is_drive, err := drive_parse_args(os.args)
		if !is_drive {return}
		if err != "" {
			fmt.eprintln(err)
			os.exit(2)
		}
		if reason := drive_begin(&g_driver, a); reason != "" {
			fmt.eprintfln("drive: refusing to start -- %s", reason)
			os.exit(2)
		}
		// Nothing after this sees the drive arguments: parse_args reads a bare
		// launch, and the files are opened by the hook at app_consume_open_requests.
		os.args = os.args[:1]
	}

	// Validate and switch drive mode on. Returns "" or why it refused.
	drive_begin :: proc(d: ^Driver, a: Drive_Args) -> string {
		sd := os.get_env("NEWTPAD_SESSION_DIR", context.allocator)
		if sd == "" {return "NEWTPAD_SESSION_DIR is not set (a driven instance must never touch the real session store)"}
		roots := plat.drive_forbidden_roots()
		if hit, refused := drive_session_dir_refused(sd, roots[:]); refused {
			return fmt.tprintf("NEWTPAD_SESSION_DIR (%s) is the real store or the install directory (%s), or inside it", sd, hit)
		}
		if !plat.drive_enable(a.ns, a.hidden) {return fmt.tprintf("bad namespace %q", a.ns)}
		d.on = true
		d.args = a
		for &f in d.args.files {f = strings.clone(plat.drive_full_path(f))}
		d.session_dir = strings.clone(plat.drive_full_path(sd))
		drive_dir := fmt.tprintf("%s\\drive", d.session_dir)
		plat.dir_create(d.session_dir)
		plat.dir_create(drive_dir)
		d.transcript = strings.clone(fmt.tprintf("%s\\transcript.jsonl", drive_dir))
		d.shots_dir = strings.clone(fmt.tprintf("%s\\shots", drive_dir))
		plat.dir_create(d.shots_dir)
		d.pipe_name = strings.clone(fmt.tprintf("\\\\.\\pipe\\newtpad-drive-%s", a.ns))
		d.epoch = time.tick_now()
		d.last_cmd = d.epoch
		// Nobody is at this window to dismiss a modal: a crash ends the process (the
		// client sees the pipe close), and an error box would block the loop.
		plat.crash_set_silent(true)
		plat.message_error_set_silent(true)
		if a.parent_pid != 0 && !plat.drive_watch_parent(a.parent_pid) {
			return fmt.tprintf("--parent-pid %d is not a running process", a.parent_pid)
		}
		return ""
	}

	// Spin (skip the idle wait) while a command is in flight.
	drive_wants_frame :: proc(d: ^Driver) -> bool {return d.on && d.cur != nil}

	// The virtual clock's reading, for app_now.
	drive_now :: proc(d: ^Driver) -> time.Tick {
		return time.tick_add(d.epoch, time.Duration(d.vclock_ms) * time.Millisecond)
	}

	// After the pump, before the frame reads its input: take a request off the
	// pipe, and inject this frame's step of the one in flight.
	drive_frame_begin :: proc(d: ^Driver, w: ^plat.Window, app: ^App, text: ^plat.Text) {
		d.window = w
		if !d.closing {
			if plat.drive_parent_gone() {
				fmt.println("drive: parent process exited -- closing")
				drive_close_window(d, w)
			} else if d.cur == nil && d.args.idle_exit_s > 0 && time.duration_seconds(time.tick_since(d.last_cmd)) > f64(d.args.idle_exit_s) {
				fmt.printfln("drive: no command for %d s -- closing (--idle-exit)", d.args.idle_exit_s)
				drive_close_window(d, w)
			}
		}
		if d.cur == nil && d.pipe_open {
			lines := make([dynamic]string, context.temp_allocator)
			plat.drive_pipe_poll(&d.pipe, &lines)
			if len(lines) > 0 {
				d.last_cmd = time.tick_now()
				d.cur = drive_accept(d, lines[0], w)
				for l in lines {delete(l)}
			}
		}
		c := d.cur
		if c == nil || c.err_code != "" {return}
		if c.next < c.n_frames {
			for a in c.acts {
				if a.frame != c.next {continue}
				drive_exec(w, a)
			}
			c.next += 1
			if c.shot && c.next == c.n_frames {plat.gfx_capture_arm(d.gfx)}
			return
		}
		if !c.waiting {return}
		if c.wait_ms > 0 {
			// `wait ms`: real frames for real time, and the virtual clock moves
			// with it -- landing EXACTLY on v0 + ms, so what a script sees after a
			// wait does not depend on how long the frames happened to take.
			el := i64(time.duration_milliseconds(time.tick_since(c.wait_t0)))
			if el >= c.wait_ms {
				d.vclock_ms = c.wait_v0 + c.wait_ms
				c.waiting = false
			} else {
				d.vclock_ms = c.wait_v0 + el
				time.sleep(time.Duration(min(c.wait_ms - el, 10)) * time.Millisecond)
			}
		} else if c.wait_idle {
			// Checked at frame_end, against the frame just drawn. Do not spin a
			// core while the workers finish (a hidden window's Present need not
			// block on vsync).
			time.sleep(5 * time.Millisecond)
		}
	}

	// What still keeps a driven instance from being idle: every live document's
	// index and lex-index workers (unless faulted: a faulted worker never sets
	// `done`), a search worker still scanning, a search restart that WILL happen
	// (find_poll only restarts for an open find bar or filter), the update check,
	// and a held button or tab drag. Empty = idle.
	//
	// Not test_modes.odin's doc_workers_quiet, deliberately: that one counts
	// search_running, which is `th != nil || find.dirty` -- and every edit sets
	// find.dirty (find_invalidate) whether or not the find bar is open, and only
	// an open bar clears it. After one typed character with the bar closed it
	// never reports quiet, so `wait idle` built on it could never succeed.
	drive_idle_blockers :: proc(app: ^App, w: ^plat.Window) -> [dynamic]string {
		out := make([dynamic]string, context.temp_allocator)
		for d, i in app.docs {
			if d == nil {continue}
			if d.idx.th != nil && !doc_index_done(d) && !intrinsics.atomic_load(&d.idx.fault) {append(&out, fmt.tprintf("doc[%d].index", i))}
			if d.lex_idx.th != nil && !lex_index_done(d) && !intrinsics.atomic_load(&d.lex_idx.fault) {append(&out, fmt.tprintf("doc[%d].lex", i))}
			if d.search.th != nil && !intrinsics.atomic_load(&d.search.done) {append(&out, fmt.tprintf("doc[%d].search", i))}
			if d.find.dirty && (d.find.active || d.filter) {append(&out, fmt.tprintf("doc[%d].find", i))}
		}
		if update_running(&app.update) {append(&out, "update")}
		if w.mouse_down {append(&out, "mouse_down")}
		if app.tab_drag {append(&out, "tab_drag")}
		return out
	}

	@(private = "file")
	drive_close_window :: proc(d: ^Driver, w: ^plat.Window) {
		d.closing = true
		plat.window_request_close(w)
	}

	@(private = "file")
	drive_exec :: proc(w: ^plat.Window, a: Drive_Act) {
		switch a.kind {
		case .Chord:
			if a.key != .None {
				plat.drive_chord(w, a.key, a.ctrl, a.shift, a.alt)
				return
			}
			// A rune under modifiers (`ctrl+space`): hold what is not already held.
			hc, hs, ha := plat.drive_mods_held()
			if a.ctrl && !hc {plat.drive_mod(w, .Ctrl, true)}
			if a.shift && !hs {plat.drive_mod(w, .Shift, true)}
			if a.alt && !ha {plat.drive_mod(w, .Alt, true)}
			plat.drive_type_rune(w, a.r)
			if a.alt && !ha {plat.drive_mod(w, .Alt, false)}
			if a.shift && !hs {plat.drive_mod(w, .Shift, false)}
			if a.ctrl && !hc {plat.drive_mod(w, .Ctrl, false)}
		case .Rune:
			plat.drive_type_rune(w, a.r)
		case .Mod_Down:
			plat.drive_mod(w, a.mod, true)
		case .Mod_Up:
			plat.drive_mod(w, a.mod, false)
		case .Activate:
			plat.drive_activate(w, a.active)
		}
	}

	// --- requests ------------------------------------------------------------------

	@(private = "file")
	jget :: proc(o: json.Object, k: string) -> (json.Value, bool) {
		v, ok := o[k]
		return v, ok
	}

	@(private = "file")
	jstring :: proc(o: json.Object, k: string) -> (string, bool) {
		v, ok := o[k]
		if !ok {return "", false}
		s, sok := v.(json.String)
		return string(s), sok
	}

	@(private = "file")
	jint :: proc(o: json.Object, k: string, def: i64) -> (i64, bool) {
		v, ok := o[k]
		if !ok {return def, true}
		#partial switch n in v {
		case json.Integer:
			return i64(n), true
		case json.Float:
			return i64(n), f64(i64(n)) == f64(n)
		}
		return def, false
	}

	@(private = "file")
	jbool :: proc(o: json.Object, k: string, def: bool) -> (bool, bool) {
		v, ok := o[k]
		if !ok {return def, true}
		b, bok := v.(json.Boolean)
		return bool(b), bok
	}

	@(private = "file")
	drive_fail :: proc(c: ^Drive_Cmd, code, msg: string) {
		c.err_code = code
		c.err_msg = strings.clone(msg)
	}

	// Parse a chord in keys.txt's grammar (ctrl+/alt+/shift+ prefixes, then a key
	// name from keymap.odin's table) -- but NOT keys.txt's refusal rules: Alt+F4
	// and Shift chords must be drivable. "space" is accepted as the space bar.
	// Refused: anything that would start DefWindowProc's system-menu modal loop
	// (bare F10, Alt+F10, Alt+Space), which takes the keyboard.
	drive_parse_chord :: proc(s: string) -> (a: Drive_Act, code: string, msg: string) {
		a.kind = .Chord
		rest := strings.trim_space(s)
		for {
			if len(rest) >= 5 && strings.equal_fold(rest[:5], "ctrl+") {a.ctrl = true;rest = rest[5:];continue}
			if len(rest) >= 4 && strings.equal_fold(rest[:4], "alt+") {a.alt = true;rest = rest[4:];continue}
			if len(rest) >= 6 && strings.equal_fold(rest[:6], "shift+") {a.shift = true;rest = rest[6:];continue}
			break
		}
		if rest == "" {return a, "bad_chord", fmt.tprintf("no key in %q", s)}
		if strings.equal_fold(rest, "space") {
			if a.alt && !a.ctrl {return a, "refused_modal_chord", fmt.tprintf("%q opens the system menu, a modal loop that takes the keyboard", s)}
			a.r = ' '
			return a, "", ""
		}
		k, ok := key_from_name(rest)
		if !ok {return a, "bad_chord", fmt.tprintf("unknown key %q in %q", rest, s)}
		if k == .F10 && !a.ctrl {return a, "refused_modal_chord", fmt.tprintf("%q enters the menu-bar modal loop, which takes the keyboard", s)}
		a.key = k
		return a, "", ""
	}

	@(private = "file")
	mod_from_name :: proc(s: string) -> (plat.Drive_Mod, bool) {
		switch strings.to_lower(s, context.temp_allocator) {
		case "ctrl", "control":
			return .Ctrl, true
		case "shift":
			return .Shift, true
		case "alt":
			return .Alt, true
		}
		return .Ctrl, false
	}

	@(private = "file")
	json_scalar_text :: proc(v: json.Value) -> string {
		#partial switch x in v {
		case json.Integer:
			return fmt.aprintf("%d", i64(x))
		case json.Float:
			return fmt.aprintf("%v", f64(x))
		case json.String:
			b := strings.builder_make()
			jstr(&b, string(x))
			return strings.to_string(b)
		}
		return strings.clone("null")
	}

	// One request line -> a command in flight. Never fails to produce one: a bad
	// request is a command whose reply is its error.
	@(private = "file")
	drive_accept :: proc(d: ^Driver, line: string, w: ^plat.Window) -> ^Drive_Cmd {
		c := new(Drive_Cmd)
		c.line = strings.clone(line)
		c.fg_before = plat.drive_foreground_snapshot(w)
		v, perr := json.parse(transmute([]u8)line, json.DEFAULT_SPECIFICATION, true, context.temp_allocator)
		obj, isobj := v.(json.Object)
		if perr != .None || !isobj {
			c.id = strings.clone("null")
			c.name = strings.clone("")
			drive_fail(c, "bad_json", fmt.tprintf("request is not a JSON object (%v)", perr))
			return c
		}
		if idv, ok := jget(obj, "id"); ok {c.id = json_scalar_text(idv)} else {c.id = strings.clone("null")}
		name, _ := jstring(obj, "cmd")
		c.name = strings.clone(name)

		switch name {
		case "hello":
		case "state":
			c.sections = ~bit_set[Drive_Section]{}
			if sv, ok := jget(obj, "sections"); ok {
				arr, aok := sv.(json.Array)
				if !aok {drive_fail(c, "bad_args", "sections must be an array of names");break}
				c.sections = {}
				for e in arr {
					s, sok := e.(json.String)
					found := false
					if sok {
						for sec in Drive_Section {
							if strings.equal_fold(fmt.tprintf("%v", sec), string(s)) {c.sections += {sec};found = true}
						}
					}
					if !found {drive_fail(c, "bad_args", fmt.tprintf("unknown section %v", e));break}
				}
			}
		case "screenshot":
			c.shot = true
		case "key":
			chord, ok := jstring(obj, "chord")
			if !ok {drive_fail(c, "bad_args", "key needs \"chord\"");break}
			repeat, rok := jint(obj, "repeat", 1)
			burst, bok := jbool(obj, "burst", false)
			if !rok || !bok || repeat < 1 || repeat > 1000 {drive_fail(c, "bad_args", "repeat must be 1..1000, burst a bool");break}
			a, code, msg := drive_parse_chord(chord)
			if code != "" {drive_fail(c, code, msg);break}
			for i in 0 ..< int(repeat) {
				a.frame = 0 if burst else i
				append(&c.acts, a)
			}
		case "type":
			text, tok := jstring(obj, "text")
			if !tok {
				path, pok := jstring(obj, "file")
				if !pok {drive_fail(c, "bad_args", "type needs \"text\" or \"file\"");break}
				data, rok := plat.file_read_all(path, context.temp_allocator)
				if !rok {drive_fail(c, "bad_args", fmt.tprintf("cannot read %q", path));break}
				text = string(data)
			}
			burst, bok := jbool(obj, "burst", false)
			if !bok {drive_fail(c, "bad_args", "burst must be a bool");break}
			if !utf8.valid_string(text) {drive_fail(c, "bad_args", "text is not valid UTF-8");break}
			i := 0
			for r in text {
				if r == '\r' {continue}
				append(&c.acts, Drive_Act{kind = .Rune, r = r, frame = 0 if burst else i})
				i += 1
			}
		case "mods":
			for which in ([2]string{"down", "up"}) {
				lv, ok := jget(obj, which)
				if !ok {continue}
				arr, aok := lv.(json.Array)
				if !aok {drive_fail(c, "bad_args", fmt.tprintf("%s must be an array", which));break}
				for e in arr {
					s, sok := e.(json.String)
					m, mok := mod_from_name(string(s))
					if !sok || !mok {drive_fail(c, "bad_args", fmt.tprintf("unknown modifier %v (ctrl, shift, alt)", e));break}
					append(&c.acts, Drive_Act{kind = .Mod_Down if which == "down" else .Mod_Up, mod = m})
				}
			}
		case "focus":
			active, ok := jbool(obj, "active", true)
			if _, has := jget(obj, "active"); !has || !ok {drive_fail(c, "bad_args", "focus needs \"active\": bool");break}
			append(&c.acts, Drive_Act{kind = .Activate, active = active})
		case "clipboard":
			// The VIRTUAL clipboard a driven Ctrl+C/X writes and Ctrl+V reads; the
			// owner's real one is never opened (platform/clipboard.odin).
			op, _ := jstring(obj, "op")
			switch op {
			case "get":
				text, has := plat.drive_clip_get(context.temp_allocator)
				b := strings.builder_make(context.temp_allocator)
				strings.write_string(&b, ",\"text\":")
				jstr(&b, text)
				fmt.sbprintf(&b, ",\"has_text\":%v", has)
				c.extra = strings.clone(strings.to_string(b))
			case "set":
				text, tok := jstring(obj, "text")
				if !tok {drive_fail(c, "bad_args", "clipboard set needs \"text\"");break}
				if !utf8.valid_string(text) {drive_fail(c, "bad_args", "text is not valid UTF-8");break}
				plat.drive_clip_set(text)
			case:
				drive_fail(c, "bad_args", "clipboard op is get or set")
			}
		case "dialog":
			// Queue answers for the modal dialogs the next commands will raise. With
			// nothing queued a dialog is answered at once with its safe default.
			if clr, ok := jbool(obj, "clear", false); !ok {
				drive_fail(c, "bad_args", "clear must be a bool")
				break
			} else if clr {plat.drive_dialog_clear()}
			if qv, has := jget(obj, "queue"); has {
				arr, aok := qv.(json.Array)
				if !aok {drive_fail(c, "bad_args", "queue must be an array of {kind, answer, path}");break}
				for e in arr {
					eo, eok := e.(json.Object)
					if !eok {drive_fail(c, "bad_args", "each queue entry is an object");break}
					kname, _ := jstring(eo, "kind")
					kind, kok := plat.drive_dialog_kind_from_name(kname)
					if !kok {drive_fail(c, "bad_args", fmt.tprintf("unknown dialog kind %q", kname));break}
					ans, _ := jstring(eo, "answer")
					path, _ := jstring(eo, "path")
					if why := plat.drive_dialog_queue(kind, ans, path); why != "" {
						drive_fail(c, "bad_args", fmt.tprintf("%s: %q -- %s (one of %v)", kname, ans, why, plat.DRIVE_DIALOG_ANSWERS[kind]))
						break
					}
				}
			}
			if c.err_code == "" {c.extra = strings.clone(fmt.tprintf(",\"pending\":%d", plat.drive_dialog_pending()))}
		case "clock":
			// Advance the virtual clock (app_now). The frame this command is
			// answered after already runs on the new time: an autosave debounce,
			// a notice's expiry, a caret phase.
			ms, ok := jint(obj, "advance_ms", -1)
			if !ok || ms < 0 || ms > 86_400_000 {drive_fail(c, "bad_args", "clock needs \"advance_ms\": 0..86400000");break}
			d.vclock_ms += ms
		case "wait":
			// One of: {"frames":N} real frames; {"ms":N} real time, with the
			// virtual clock moving by exactly N; {"until":"idle","timeout_ms":T}.
			_, hf := jget(obj, "frames")
			_, hm := jget(obj, "ms")
			until, hu := jstring(obj, "until")
			forms := 0
			for h in ([3]bool{hf, hm, hu}) {if h {forms += 1}}
			if forms != 1 {drive_fail(c, "bad_args", "wait takes exactly one of frames, ms, until");break}
			switch {
			case hf:
				n, ok := jint(obj, "frames", 1)
				if !ok || n < 1 || n > 10_000 {drive_fail(c, "bad_args", "frames must be 1..10000");break}
				c.n_frames = int(n)
			case hm:
				n, ok := jint(obj, "ms", 0)
				if !ok || n < 1 || n > 60_000 {drive_fail(c, "bad_args", "ms must be 1..60000");break}
				c.wait_ms, c.waiting = n, true
			case hu:
				if until != "idle" {drive_fail(c, "bad_args", "until must be \"idle\"");break}
				t, ok := jint(obj, "timeout_ms", 5000)
				if !ok || t < 1 || t > 60_000 {drive_fail(c, "bad_args", "timeout_ms must be 1..60000");break}
				c.wait_idle, c.timeout, c.waiting = true, t, true
			}
			c.wait_t0 = time.tick_now()
			c.wait_v0 = d.vclock_ms
		case "quit":
			mode, _ := jstring(obj, "mode")
			switch mode {
			case "", "close":
			case "kill":
				c.quit_kill = true
			case:
				drive_fail(c, "bad_args", "quit mode is close or kill")
			}
		case "":
			drive_fail(c, "bad_args", "request has no \"cmd\"")
		case:
			drive_fail(c, "unknown_cmd", fmt.tprintf("unknown cmd %q", name))
		}
		if c.err_code == "" {
			// `shot: true` on an input command captures the frame that drew its LAST
			// step -- the only way to see a frame that differs from the one before it,
			// which is also what makes a capture taken after Present detectable.
			switch name {
			case "key", "type", "mods", "focus":
				s, sok := jbool(obj, "shot", false)
				if !sok {drive_fail(c, "bad_args", "shot must be a bool")}
				c.shot = s
			}
		}
		if c.err_code == "" {
			for a in c.acts {c.n_frames = max(c.n_frames, a.frame + 1)}
			// No steps: armed now, captured by THIS frame's gfx_end_frame just
			// before Present. With steps: armed in frame_begin with the last one.
			if c.shot && c.n_frames == 0 {plat.gfx_capture_arm(d.gfx)}
		}
		return c
	}

	@(private = "file")
	drive_free :: proc(c: ^Drive_Cmd) {
		delete(c.line)
		delete(c.id)
		delete(c.name)
		delete(c.err_msg)
		delete(c.extra)
		delete(c.acts)
		free(c)
	}

	// --- replies -------------------------------------------------------------------

	// After render_frame and present, before the frame's temp memory goes: open the
	// pipe on the first frame (so "connectable" means "a frame is on screen"), and
	// answer the command in flight once its last step has been drawn.
	drive_frame_end :: proc(d: ^Driver, rc: ^Render_Ctx, f: Drive_Frame) {
		d.frame += 1
		d.gfx = rc.gfx
		if !d.pipe_open {
			d.pipe_open = plat.drive_pipe_open(&d.pipe, d.pipe_name)
			if d.pipe_open {
				fmt.printfln("drive: ready on %s (pid %d, session %s)", d.pipe_name, plat.drive_pid(), d.session_dir)
			} else {
				fmt.eprintfln("drive: could not create %s (another driver in this namespace?) -- closing", d.pipe_name)
				drive_close_window(d, rc.window)
			}
		}
		c := d.cur
		if c != nil && c.err_code == "" && c.next >= c.n_frames && c.waiting && c.wait_idle {
			blockers := drive_idle_blockers(rc.app, rc.window)
			if len(blockers) == 0 {
				c.waiting = false
			} else if i64(time.duration_milliseconds(time.tick_since(c.wait_t0))) >= c.timeout {
				drive_fail(c, "timeout", fmt.tprintf("not idle after %d ms; still busy: %v", c.timeout, blockers[:]))
			}
		}
		if c == nil || (c.err_code == "" && (c.next < c.n_frames || c.waiting)) {return}

		b := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(&b, "{{\"id\":%s,", c.id)
		if c.err_code == "" && c.shot {drive_take_shot(d, c, rc)}
		if c.err_code != "" {
			strings.write_string(&b, "\"ok\":false,\"error\":{\"code\":")
			jstr(&b, c.err_code)
			strings.write_string(&b, ",\"message\":")
			jstr(&b, c.err_msg)
			fmt.sbprintf(&b, "}},\"frame\":%d", d.frame)
			drive_events_json(&b)
			strings.write_byte(&b, '}')
		} else {
			fmt.sbprintf(&b, "\"ok\":true,\"frame\":%d,\"vclock_ms\":%d", d.frame, d.vclock_ms)
			switch c.name {
			case "hello":
				drive_hello_json(&b, d, rc)
			case "state":
				drive_state_json(&b, rc, f, c.sections)
			}
			strings.write_string(&b, c.extra)
			if c.shot {
				strings.write_string(&b, ",\"raw\":")
				jstr(&b, d.shot_path)
				fmt.sbprintf(&b, ",\"w\":%d,\"h\":%d", d.shot_w, d.shot_h)
			}
			fg := plat.drive_foreground_snapshot(rc.window)
			if (fg.foreground_is_us && !c.fg_before.foreground_is_us) || (fg.active_is_us && !c.fg_before.active_is_us) {
				strings.write_string(&b, ",\"warning\":\"foreground_changed\"")
				fmt.eprintfln("drive: WARNING -- the driven window became foreground/active during %q (fg %v, active %v)", c.name, fg.foreground_is_us, fg.active_is_us)
			}
			drive_events_json(&b)
			strings.write_byte(&b, '}')
		}
		reply := strings.to_string(b)
		plat.drive_pipe_reply(&d.pipe, reply)
		drive_transcript(d, c, reply)
		quit := c.err_code == "" && c.name == "quit"
		kill := quit && c.quit_kill
		drive_free(c)
		d.cur = nil
		if kill {
			drive_end(d)
			os.exit(0)
		}
		if quit {drive_close_window(d, rc.window)}
	}

	// The frame just presented, to <session>\drive\shots\shot-<frame>.bgra: the
	// magic NPDRAW01, u32 width, u32 height, then BGRA rows top-down. The pipe never
	// carries pixels; the client turns this into a PNG (tools/drive).
	@(private = "file")
	drive_take_shot :: proc(d: ^Driver, c: ^Drive_Cmd, rc: ^Render_Ctx) {
		px, w, h, ok := plat.gfx_capture_take(rc.gfx, context.temp_allocator)
		if !ok {
			drive_fail(c, "capture_failed", "no frame was captured (device lost, or a zero-size window)")
			return
		}
		path := fmt.tprintf("%s\\shot-%d.bgra", d.shots_dir, d.frame)
		head: [16]u8
		copy(head[:8], "NPDRAW01")
		(^u32le)(&head[8])^ = u32le(w)
		(^u32le)(&head[12])^ = u32le(h)
		fh, err := os.open(path, os.File_Flags{.Write, .Create, .Trunc})
		if err != nil {
			drive_fail(c, "capture_failed", fmt.tprintf("cannot write %s", path))
			return
		}
		os.write(fh, head[:])
		os.write(fh, px)
		os.close(fh)
		delete(d.shot_path)
		d.shot_path = strings.clone(path)
		d.shot_w, d.shot_h = w, h
	}

	@(private = "file")
	drive_transcript :: proc(d: ^Driver, c: ^Drive_Cmd, reply: string) {
		b := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(&b, "{{\"frame\":%d,", d.frame)
		if c.err_code == "bad_json" {
			strings.write_string(&b, "\"req_raw\":")
			jstr(&b, c.line)
		} else {
			strings.write_string(&b, "\"req\":")
			strings.write_string(&b, c.line)
		}
		fmt.sbprintf(&b, ",\"rep\":%s}}\n", reply)
		h, err := os.open(d.transcript, os.File_Flags{.Write, .Create, .Append})
		if err != nil {return}
		os.write(h, transmute([]u8)strings.to_string(b))
		os.close(h)
	}

	drive_end :: proc(d: ^Driver) {
		if d.pipe_open {
			plat.drive_pipe_close(&d.pipe)
			d.pipe_open = false
		}
	}

	// Every side-channel event since the previous reply (platform/drive.odin),
	// by category. Each category is really collected -- an empty array means
	// nothing happened, not "not implemented". `tripped` is cumulative and must
	// stay 0: it counts real OS calls that a bypassed gate let through as far as
	// their tripwire.
	drive_events_json :: proc(b: ^strings.Builder) {
		evs := plat.drive_events_take()
		defer plat.drive_events_free(evs)
		names := [plat.Drive_Event_Kind]string {
			.Dialog    = "dialogs",
			.Clipboard = "clipboard",
			.Shell     = "shell",
			.Process   = "process",
			.Network   = "network",
			.Tripwire  = "tripwire",
		}
		strings.write_string(b, ",\"events\":{")
		first := true
		for kind in plat.Drive_Event_Kind {
			if !first {strings.write_byte(b, ',')}
			first = false
			jstr(b, names[kind])
			strings.write_string(b, ":[")
			n := 0
			for e in evs {
				if e.kind != kind {continue}
				if n > 0 {strings.write_byte(b, ',')}
				n += 1
				switch kind {
				case .Dialog:
					strings.write_string(b, "{\"kind\":")
					jstr(b, e.what)
					jkv_s(b, "text", e.text)
					jkv_s(b, "answer", e.answer)
					jkv_s(b, "answered", e.answered)
					strings.write_byte(b, '}')
				case .Clipboard:
					strings.write_string(b, "{\"op\":")
					jstr(b, e.what)
					fmt.sbprintf(b, ",\"bytes\":%d}}", e.bytes)
				case .Shell, .Process, .Network, .Tripwire:
					strings.write_string(b, "{\"op\":")
					jstr(b, e.what)
					jkv_s(b, "target", e.text)
					jkv_s(b, "result", e.answer)
					strings.write_byte(b, '}')
				}
			}
			strings.write_byte(b, ']')
		}
		fmt.sbprintf(b, "}},\"tripped\":%d", plat.drive_tripped())
	}

	// --- JSON output ---------------------------------------------------------------

	jstr :: proc(b: ^strings.Builder, s: string) {
		strings.write_byte(b, '"')
		for i in 0 ..< len(s) {
			c := s[i]
			switch c {
			case '"':
				strings.write_string(b, "\\\"")
			case '\\':
				strings.write_string(b, "\\\\")
			case '\n':
				strings.write_string(b, "\\n")
			case '\r':
				strings.write_string(b, "\\r")
			case '\t':
				strings.write_string(b, "\\t")
			case:
				if c < 0x20 || c == 0x7F {
					fmt.sbprintf(b, "\\u%04x", c)
				} else {
					strings.write_byte(b, c)
				}
			}
		}
		strings.write_byte(b, '"')
	}

	@(private = "file")
	jkv_s :: proc(b: ^strings.Builder, k, v: string, comma := true) {
		if comma {strings.write_byte(b, ',')}
		jstr(b, k)
		strings.write_byte(b, ':')
		jstr(b, v)
	}

	@(private = "file")
	jkv :: proc(b: ^strings.Builder, k: string, v: any, comma := true) {
		if comma {strings.write_byte(b, ',')}
		jstr(b, k)
		fmt.sbprintf(b, ":%v", v)
	}

	@(private = "file")
	lower_v :: proc(v: any) -> string {return strings.to_lower(fmt.tprintf("%v", v), context.temp_allocator)}

	@(private = "file")
	drive_hello_json :: proc(b: ^strings.Builder, d: ^Driver, rc: ^Render_Ctx) {
		w := rc.window
		fmt.sbprintf(b, ",\"protocol\":%d", DRIVE_PROTOCOL)
		jkv_s(b, "version", NEWTPAD_VERSION)
		jkv(b, "pid", plat.drive_pid())
		jkv_s(b, "ns", d.args.ns)
		jkv_s(b, "pipe", d.pipe_name)
		jkv_s(b, "session_dir", d.session_dir)
		fmt.sbprintf(b, ",\"stalled_clients\":%d,\"dialogs_pending\":%d", d.pipe.stalled, plat.drive_dialog_pending())
		x, y, _, _ := plat.window_screen_rect(w)
		fmt.sbprintf(b, ",\"window\":{{\"x\":%d,\"y\":%d,\"w\":%d,\"h\":%d,\"dpi\":%d,\"visible\":%v,\"hidden\":%v}}", x, y, w.width, w.height, w.dpi, plat.window_is_visible(w), plat.drive_is_hidden())
	}

	// The state dump: read from the producers the frame itself uses (spec §4).
	drive_state_json :: proc(b: ^strings.Builder, rc: ^Render_Ctx, f: Drive_Frame, secs: bit_set[Drive_Section]) {
		app, w, text := rc.app, rc.window, rc.text
		doc := app_active(app)
		W, H := f32(w.width), f32(w.height)

		if .Window in secs {
			x, y, _, _ := plat.window_screen_rect(w)
			px, py := plat.window_cursor_client(w)
			mc, ms, ma := plat.drive_mods_held()
			fmt.sbprintf(b, ",\"window\":{{\"x\":%d,\"y\":%d,\"w\":%d,\"h\":%d,\"dpi\":%d,\"scale\":%v", x, y, w.width, w.height, w.dpi, plat.window_scale(w))
			fmt.sbprintf(b, ",\"visible\":%v,\"maximized\":%v,\"active\":%v,\"kbd_nav\":%v", plat.window_is_visible(w), w.maximized, w.active, w.kbd_nav)
			jkv_s(b, "cursor", fmt.tprintf("%v", w.cursor))
			fmt.sbprintf(b, ",\"pointer\":[%d,%d],\"mods\":{{\"ctrl\":%v,\"shift\":%v,\"alt\":%v}},\"mouse_down\":%v", px, py, mc, ms, ma, w.mouse_down)
			jkv_s(b, "title", plat.window_get_title(w))
			strings.write_byte(b, '}')
		}

		if .Tabs in secs {
			strings.write_string(b, ",\"tabs\":[")
			L := tabs_layout(app, w, text, W)
			for r, i in L.tabs {
				d := app.docs[r.slot]
				if i > 0 {strings.write_byte(b, ',')}
				fmt.sbprintf(b, "{{\"slot\":%d", r.slot)
				jkv_s(b, "label", tab_label(app, d))
				jkv_s(b, "path", d.path)
				fmt.sbprintf(b, ",\"dirty\":%v,\"active\":%v", d.modified, r.slot == app.active)
				jkv_s(b, "kind", lower_v(d.kind))
				fmt.sbprintf(b, ",\"drawn\":%v}}", r.drawn)
			}
			strings.write_byte(b, ']')
		}

		if .Doc in secs && doc != nil {
			fmt.sbprintf(b, ",\"doc\":{{\"slot\":%d", app.active)
			jkv_s(b, "kind", lower_v(doc.kind))
			jkv_s(b, "enc", enc_name(doc.enc))
			jkv_s(b, "eol", fmt.tprintf("%v", doc.eol))
			fmt.sbprintf(b, ",\"bytes\":%d,\"lines\":%d,\"lines_exact\":%v", doc.pt.length, doc_line_count(doc), doc_index_done(doc))
			// The status bar's own producers, under their own caps: a caret past
			// STATUS_LINE_CAP has NO line number, and saying 0 would be the
			// bounded-scan-reports-a-confident-wrong-answer bug (Shape A).
			line := doc_cursor_line(doc)
			col := doc_cursor_col(doc, text)
			fmt.sbprintf(b, ",\"caret\":{{\"offset\":%d,\"line\":", doc.cursor)
			if line > 0 {fmt.sbprintf(b, "%d", line)} else {strings.write_string(b, "null")}
			strings.write_string(b, ",\"col\":")
			if col > 0 {fmt.sbprintf(b, "%d", col)} else {strings.write_string(b, "null")}
			fmt.sbprintf(b, ",\"line_capped\":%v}}", line == 0)
			fmt.sbprintf(b, ",\"anchor\":{{\"offset\":%d,\"line\":", doc.anchor)
			if al := doc_line_at(doc, doc.anchor); al > 0 {fmt.sbprintf(b, "%d", al)} else {strings.write_string(b, "null")}
			strings.write_byte(b, '}')
			lo, hi := doc_sel_range(doc)
			SEL_TEXT_CAP :: 4096
			n := min(hi - lo, SEL_TEXT_CAP)
			sel := make([]u8, max(n, 0), context.temp_allocator)
			if n > 0 {base.pt_read(&doc.pt, lo, sel)}
			fmt.sbprintf(b, ",\"selection\":{{\"start\":%d,\"end\":%d", lo, hi)
			jkv_s(b, "text", string(sel))
			fmt.sbprintf(b, ",\"truncated\":%v}}", hi - lo > SEL_TEXT_CAP)
			fmt.sbprintf(b, ",\"top_offset\":%d,\"h_scroll\":%d,\"wrap\":%v", doc.top, doc.h_scroll, doc.wrap)
			view := "text"
			if doc.kind != .Text {
				view = lower_v(doc.kind)
			} else if doc.filter {
				view = "filter"
			} else if doc.table {
				view = "table"
			} else if doc.md_mode != .Off {
				view = lower_v(doc.md_mode)
			}
			jkv_s(b, "view", view)
			jkv_s(b, "md_mode", lower_v(doc.md_mode))
			fmt.sbprintf(b, ",\"table\":%v,\"table_editing\":%v,\"filter\":%v,\"read_only_view\":%v", doc.table, doc.table_editing, doc.filter, doc_read_only_view(doc))
			fmt.sbprintf(b, ",\"modified\":%v,\"disk_changed\":%v,\"disk_gone\":%v,\"recovered\":%v}}", doc.modified, doc.disk_changed, doc.disk_gone, doc.recovered)
		}

		if .Overlay in secs {
			m := &app.menu
			fmt.sbprintf(b, ",\"overlay\":{{\"menu\":{{\"active\":%v,\"mode\":%v,\"open\":%d,\"item\":%d,\"ctx\":%v,\"revealed\":%v}}", menu_is_active(app), m.mode, m.open, m.item, m.ctx, m.revealed)
			p := &app.palette
			fmt.sbprintf(b, ",\"palette\":{{\"active\":%v", p.active)
			jkv_s(b, "mode", fmt.tprintf("%v", p.mode))
			jkv_s(b, "query", string(p.query[:]))
			fmt.sbprintf(b, ",\"selected\":%d,\"results\":%d}}", p.selected, len(p.results))
			if doc != nil {
				fd := &doc.find
				fmt.sbprintf(b, ",\"find\":{{\"active\":%v,\"replace_mode\":%v,\"field\":%d", fd.active, fd.replace_mode, fd.field)
				jkv_s(b, "query", string(fd.query[:]))
				jkv_s(b, "replace", string(fd.replace[:]))
				fmt.sbprintf(b, ",\"regex\":%v,\"case\":%v,\"word\":%v,\"matches\":%d,\"current\":%d,\"truncated\":%v,\"dirty\":%v}}", fd.regex, fd.case_sens, fd.whole_word, len(fd.matches), fd.current, fd.truncated, fd.dirty)
			}
			fmt.sbprintf(b, ",\"history\":{{\"open\":%v}}}}", app.history.open)
		}

		if .Status in secs && doc != nil {
			// The bar's one producer, with the cell width the draw computes
			// (render_frame's status block). A shared helper that both call is owed
			// to T4 (`status_bar_layout_frame`); until then this mirrors the draw's
			// two inputs, and the T2 selftest checks a label against them.
			cw := plat.text_char_width(text, UI_SMALL_PX)
			cbuf: [STATUS_CELL_MAX]ui.Button
			L := status_bar_layout(app, doc, text, W, H, cw, &cbuf)
			strings.write_string(b, ",\"status\":{\"error\":")
			if L.err != "" {jstr(b, L.err)} else {strings.write_string(b, "null")}
			strings.write_string(b, ",\"cells\":[")
			for cell, i in L.cells {
				if i > 0 {strings.write_byte(b, ',')}
				jstr(b, strings.trim_space(cell.label))
			}
			strings.write_byte(b, ']')
			jkv_s(b, "msg", strings.trim_space(L.msg))
			fmt.sbprintf(b, ",\"warn\":%v}}", L.warn)
		}

		if .Notice in secs {
			strings.write_string(b, ",\"notice\":{")
			jkv_s(b, "text", app.notice, false)
			jkv_s(b, "kind", fmt.tprintf("%v", app.notice_kind))
			fmt.sbprintf(b, ",\"info_active\":%v,\"saved_active\":%v,\"error_active\":%v}}", app_notice_active(app), app_saved_active(app), app_error_active(app))
		}

		if .Settings in secs {
			strings.write_string(b, ",\"settings\":")
			if data, err := json.marshal(app.settings, {}, context.temp_allocator); err == nil {
				strings.write_string(b, string(data))
			} else {
				strings.write_string(b, "{")
				jkv_s(b, "theme_name", app.settings.theme_name, false)
				strings.write_string(b, "}")
			}
		}

		if .Jobs in secs {
			fmt.sbprintf(b, ",\"jobs\":{{\"session_dirty\":%v,\"update_running\":%v", f.session_dirty, update_running(&app.update))
			if doc != nil {
				fmt.sbprintf(b, ",\"index_done\":%v,\"index_progress\":%v,\"lex_index_done\":%v,\"search_running\":%v", doc_index_done(doc), doc_index_progress(doc), lex_index_done(doc), search_running(doc))
			}
			strings.write_byte(b, '}')
		}

		// The filter view's own state (HANDOFF §6dl): the list, its caret and
		// selection, and the Ctrl+L return. Every value is the product's -- the
		// row model, filter_sel_range, filter_sel_text, filter_status_pos -- so a
		// driven run asserts the selection directly instead of through the
		// clipboard.
		if .Filter in secs && doc != nil && doc.kind == .Text {
			fs := &doc.fsel
			fmt.sbprintf(b, ",\"filter\":{{\"owns\":%v,\"list_has_keys\":%v,\"rows\":%d,\"top_ri\":%d,\"top_off\":%d,\"gen\":%d", filter_list_owns(doc), find_list_has_keys(doc), filter_row_count(doc), doc.filter_top, doc.filter_top_off, doc.filter_gen)
			jkv_s(b, "banner", filter_banner_text(doc) if doc.filter && doc.find.active else "")
			by, bh := filter_banner_band(doc)
			fmt.sbprintf(b, ",\"banner_y\":%v,\"banner_h\":%v", by, bh)
			line_of :: proc(b: ^strings.Builder, doc: ^Document, k: string, off: int) {
				fmt.sbprintf(b, ",\"%s\":", k)
				if ri, ok := filter_row_of(doc, off); ok && filter_row_holds(doc, ri, off) {
					r, _ := filter_row_at(doc, ri)
					fmt.sbprintf(b, "%d", r.line_no)
				} else {
					strings.write_string(b, "null")
				}
			}
			live := filter_sel_live(doc)
			fmt.sbprintf(b, ",\"sel\":{{\"live\":%v,\"focus\":%v,\"all\":%v,\"anchor\":%d,\"caret\":%d", live, fs.focus, fs.all, fs.anchor, fs.caret)
			line_of(b, doc, "anchor_line", fs.anchor)
			line_of(b, doc, "caret_line", fs.caret)
			_, ccol := filter_status_pos(doc, text)
			strings.write_string(b, ",\"caret_col\":")
			if live && ccol > 0 {fmt.sbprintf(b, "%d", ccol)} else {strings.write_string(b, "null")}
			lo, hi, ok := filter_sel_range(doc)
			if !ok {lo, hi = 0, 0}
			fmt.sbprintf(b, ",\"lo\":%d,\"hi\":%d", lo, hi)
			FILTER_TEXT_CAP :: 4096
			st, res, nlines := filter_sel_text(doc, FILTER_COPY_MAX, context.temp_allocator)
			jkv_s(b, "text", st[:min(len(st), FILTER_TEXT_CAP)])
			jkv_s(b, "copy", lower_v(res))
			fmt.sbprintf(b, ",\"lines\":%d,\"truncated\":%v}}", nlines, len(st) > FILTER_TEXT_CAP || res == .Too_Large)
			r := &doc.filter_return
			fmt.sbprintf(b, ",\"return\":{{\"valid\":%v,\"pending\":%v,\"top_line\":%d}}}}", r.valid, r.pending, r.top_line)
		}
	}
}
