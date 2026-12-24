#+build-project-name !product
// Layer: program -- the live driver: `newtpad drive --pipe <ns> ...`. DEBUG ONLY:
// the whole file is inside `when NEWTPAD_TESTS`, so a release exe has none of it
// (main.odin's release arm refuses `drive` with exit code 3 instead).
//
// the design notes is the design. In one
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
import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:hash"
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
                     [--idle-exit SECONDS] [--parent-pid PID]
                    [--system-theme light|dark] [--high-contrast] [--dpi N]
                    [--cmdline PATH] [FILE...]

  A DEBUG-build instance driven over \\.\pipe\newtpad-drive-<ns>. <ns> is
  [a-z0-9-]{1,32}. NEWTPAD_SESSION_DIR must be set, and must not be (or be
  inside) %APPDATA%\Newtpad. --pos defaults to 2560,32; --idle-exit to 900
  (0 = never). Use tools\drive\newtpad_drive.py rather than starting this by
  hand: it copies the exe, hides the console and cleans up. --system-theme is
  Windows' app mode as Follow Windows sees it (default dark); a driven instance
  never reads the real one, and {"cmd":"system_theme","light":B} flips it live.
  --high-contrast and {"cmd":"high_contrast","on":B} do the same for Windows'
  high contrast, with the Night sky colors.
  --dpi pins the window's DPI (96..960) whatever monitor it is on, for pictures
  at a scale this machine's monitors do not have; --size stays physical pixels.
  --cmdline is one path exactly as a person's command line gives it (a relative
  one stays relative to the current folder), opened by main's own code; each FILE
  is made absolute here and handed over as a second instance hands one over.`

	Drive_Args :: struct {
		ns:          string,
		hidden:      bool,
		x, y, w, h:  i32,
		idle_exit_s: int,
		parent_pid:  u32,
		// Follow Windows' answer for this instance. Never read from
		// the registry in a driven instance, so a run does not depend on the machine.
		system_light: bool,
		// Windows' high contrast on, with Night sky's colors. Never
		// read from the system in a driven instance either.
		high_contrast: bool,
		// A pinned DPI (Hearth batch 2's 150% picture), 0 = the monitor's.
		dpi:         u32,
		cmdline:     string, // `newtpad <path>`'s path, as typed (main.odin opens it)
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
			case "--system-theme":
				switch val {
				case "light": a.system_light = true
				case "dark": a.system_light = false
				case: return a, true, fmt.tprintf("drive: bad --system-theme %q\n%s", val, DRIVE_USAGE)
				}
				i += 2
			case "--high-contrast":
				a.high_contrast = true
				i += 1
			case "--cmdline":
				if val == "" {return a, true, fmt.tprintf("drive: --cmdline needs a path\n%s", DRIVE_USAGE)}
				a.cmdline = val
				i += 2
			case "--dpi":
				n, ok := parse_i64(val)
				if !ok || n < 96 || n > 960 {return a, true, fmt.tprintf("drive: bad --dpi %q\n%s", val, DRIVE_USAGE)}
				a.dpi = u32(n)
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
	// `C:\Users\name~1\...` are caught as well. Returns the root it hit.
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
		Pointer, // move the virtual pointer to x, y
		Button, // button down/up at x, y
		Wheel, // one step of the wheel at x, y: `delta`, 120 for a notch
		Clock_Tick, // 1 ms of the click clock, between the presses of one multi-click
	}

	Drive_Act :: struct {
		kind:             Drive_Act_Kind,
		frame:            int, // which injection frame of the command this belongs to
		key:              plat.Key,
		ctrl, shift, alt: bool,
		r:                rune,
		mod:              plat.Drive_Mod,
		active:           bool,
		x, y:             i32, // client px, for the mouse kinds
		button:           plat.Drive_Button,
		down:             bool,
		delta:            i32,
		horizontal:       bool,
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
		Question, // the question dialog shown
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
		layout_name: string, // owned: `layout`'s optional single-widget filter
		texts_max:   int, // `texts`: no checksum for a text longer than this
		texts_dump:  bool, // ...and each text in a file of its own
		// `answer`: answer the question shown, by role or by button.
		answer_role:   Question_Answer,
		answer_button: int,
		answer_close:  bool, // `answer`'s then_close
		// `wait`: real time (ms) or idle, after any frames. Pending while set.
		wait_ms:   i64,
		wait_idle: bool,
		posting:   bool, // `post`: a thread posts keys while real frames run
		frame_ms:  i64, // `post`: each frame takes at least this long (a 60 Hz screen: 16)
		frame_t0:  time.Tick,
		frames:    int, // `post`: frames it took
		timeout:   i64, // ms, for wait idle
		wait_t0:   time.Tick, // real time the wait began
		wait_v0:   i64, // vclock_ms when it began (wait ms moves the clock with it)
		waiting:   bool, // the wait has not been satisfied yet
	}

	// What the frame loop knows that the driver cannot reach from App: locals of
	// main(). Built at the hook.
	Drive_Frame :: struct {
		session_dirty: bool,
		// The gesture latches main() holds as locals, as of the end of the frame.
		drags:         Drag_Latches,
		sel_dragging:  bool, // a text-selection drag has begun (moved past DRAG_SLOP)
		block_alt:     bool, // the gesture latched Alt at its press (block_drag.alt)
		// The frame's row budgets for the active document (frame_doc_resync):
		// `drawn` is what the draw and the editor hit-test use, `trows` the grid's.
		drawn, trows:  int,
	}

	// A command the frame loop dispatched while a driven command was in flight,
	// recorded at frame_command -- the one route every dispatch in the loop takes
	// (stalefocustest checks the source for that). A palette pick also records
	// what it picked, read before the dispatch closes the palette.
	Drive_Dispatch :: struct {
		cmd:       Command_Id,
		pick_cmd:  Command_Id,
		pick_slot: int,
		picked:    bool,
	}

	// The caret quad render_frame drew last (or would have, in the blink's off
	// phase): the only place a text position becomes a pixel, so the only honest
	// source for `layout caret`. Written from main.odin's render_frame.
	Drive_Caret :: struct {
		x, y, w, h: f32,
		on:         bool, // the view draws a caret at all
	}
	g_drive_caret: Drive_Caret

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
		unattended:  bool, // closing because nobody drives it any more
		window:      ^plat.Window,
		gfx:         ^plat.Gfx, // for the screenshot capture; set at the first frame_end
		shot_path:   string, // the last screenshot's raw file (owned)
		shot_w:      i32,
		shot_h:      i32,
		// The virtual clock (app_now): the real tick at drive start plus vclock_ms,
		// which moves only when a command advances it.
		epoch:       time.Tick,
		vclock_ms:   i64,
		real_from:   time.Tick, // `clock real`: since then the real time is added
		// The last presented frame's context, for resolving `on:` names at accept
		// time against what the agent last saw. rc is main()'s Render_Ctx, which
		// lives for the whole loop.
		rc:          ^Render_Ctx,
		last_f:      Drive_Frame,
		dispatched:  [dynamic]Drive_Dispatch,
	}

	g_driver: Driver

	// main.odin's frame_command hook. Only while a driven command is in flight.
	drive_note_command :: proc(d: ^Driver, app: ^App, cmd: Command_Id) {
		if d.cur == nil || cmd == .None {return}
		e := Drive_Dispatch{cmd = cmd, pick_slot = -1}
		p := &app.palette
		if cmd == .Palette_Confirm && p.active && p.selected >= 0 && p.selected < len(p.results) {
			e.picked = true
			r := p.results[p.selected]
			if p.mode == .Tabs {e.pick_slot = r.slot} else {e.pick_cmd = r.cmd}
		}
		append(&d.dispatched, e)
	}

	// main()'s hook, before anything else reads the command line or the session
	// store. Exits the process on a bad line rather than returning: a drive line
	// that cannot run must never fall through to the GUI (spec, the fall-through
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
		// `--cmdline` is the one path it reads, where a person's would be.
		os.args = os.args[:1]
		if a.cmdline != "" {
			argv := make([]string, 2)
			argv[0], argv[1] = os.args[0], a.cmdline
			os.args = argv
		}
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
		// A driven instance never reaches the network for an HTML page's images: the
		// one hop is ALWAYS drive_fake_html_hop here (debug builds, a driven
		// instance), whatever the test does with the placeholder. Since the reader
		// shipped (T9) a driven .html opens in it like any other, so this is not
		// behind the NEWTPAD_DRIVE_HTML_READER variable the dark build used.
		plat.g_http_hop = drive_fake_html_hop
		// Nor for a network path: the zone of a server is drive_fake_zone's
		// answer, never the security manager's, and a picture on an allowed server is
		// drive_fake_share's bytes, never a read of the share.
		plat.g_zone_fake = test_zone_fake
		md_img_net_fake = drive_fake_share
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

	// The driven HTML reader's network: `img.example.com` answers every path with a
	// fixture PNG; every other host fails as a refused connect. Recorded, like every
	// other side channel. Nothing leaves the process.
	@(private = "file")
	DRIVE_FAKE_PNG := #load("../../tools/obsidian-ref/fixtures/img-small.png", []u8)

	@(private = "file")
	drive_fake_html_hop :: proc(r: plat.Http_Request, allocator: runtime.Allocator) -> plat.Http_Hop {
		h := plat.Http_Hop {
			res     = .Network,
			peer_ok = true,
		}
		if r.host == "img.example.com" {
			h.status, h.res = 200, .Ok
			h.body = make([]u8, len(DRIVE_FAKE_PNG), allocator)
			copy(h.body, DRIVE_FAKE_PNG)
		}
		plat.drive_event(.Network, "html_fake_hop", strings.concatenate({r.host, r.path}, context.temp_allocator), "fixture" if h.res == .Ok else "refused")
		return h
	}

	// The driven share: any file on a server under `.test` answers with the fixture
	// PNG; any other server is "not there" (ERROR_BAD_NETPATH). Recorded as a
	// network event, so a test counts what reached the share. Called on the network
	// image worker.
	drive_fake_share :: proc(path: string) -> (data: []u8, ok: bool, err: u32) {
		buf: [plat.SERVER_BUF]u8
		host, _ := plat.path_net_server(path, buf[:])
		if strings.has_suffix(host, ".test") {
			data = make([]u8, len(DRIVE_FAKE_PNG))
			copy(data, DRIVE_FAKE_PNG)
			ok = true
		} else {
			err = 53 // ERROR_BAD_NETPATH
		}
		plat.drive_event(.Network, "share_fake", path, "fixture" if ok else "refused")
		return
	}

	// Spin (skip the idle wait) while a command is in flight.
	drive_wants_frame :: proc(d: ^Driver) -> bool {return d.on && d.cur != nil}

	// The virtual clock's reading, for app_now.
	drive_now :: proc(d: ^Driver) -> time.Tick {
		now := time.tick_add(d.epoch, time.Duration(d.vclock_ms) * time.Millisecond)
		return time.tick_add(now, time.tick_since(d.real_from)) if d.real_from != {} else now
	}

	// After the pump, before the frame reads its input: take a request off the
	// pipe, and inject this frame's step of the one in flight.
	drive_frame_begin :: proc(d: ^Driver, w: ^plat.Window, app: ^App, text: ^plat.Text) {
		d.window = w
		if d.closing && app.closing {
			// The close asked about a tab (window_close_request) and the window stays.
			// With nobody to answer, a hidden process would stay for good.
			if d.unattended {
				fmt.println("drive: unsaved text and nobody to ask -- ending")
				plat.process_exit_hard(5)
			}
			d.closing = false // the two checks below go on
		}
		if !d.closing {
			if plat.drive_parent_gone() {
				fmt.println("drive: parent process exited -- closing")
				d.unattended = true
				drive_close_window(d, w)
			} else if d.cur == nil && d.args.idle_exit_s > 0 && time.duration_seconds(time.tick_since(d.last_cmd)) > f64(d.args.idle_exit_s) {
				fmt.printfln("drive: no command for %d s -- closing (--idle-exit)", d.args.idle_exit_s)
				d.unattended = true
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
				// `ask`: ask the active tab's close question now, as
				// its close button would -- the one way to put a question over the
				// Settings sheet, which takes every key and press that could.
				if c := d.cur; c != nil && c.err_code == "" && c.name == "ask" {
					// Never on a clean tab: there the close button just closes it.
					if ad := app_active(app); ad == nil || !doc_unsaved(ad) {
						drive_fail(c, "no_question", "the active tab has nothing to ask about (no unsaved text)")
					} else {
						request_close_tab(app, app.active, w)
					}
				}
				if c := d.cur; c != nil && c.err_code == "" && c.name == "answer" {
					if q := question_head(app); q == nil {
						drive_fail(c, "no_question", "no question is shown")
					} else if c.answer_button >= 0 {
						v := question_view(app, q)
						if c.answer_button >= v.n {
							drive_fail(c, "bad_args", fmt.tprintf("this question has %d buttons", v.n))
						} else {
							question_answer(app, v.answers[c.answer_button])
						}
					} else {
						question_answer(app, c.answer_role)
					}
					// `then_close`: a WM_CLOSE in the same frame as the answer, as when
					// the close and the key arrive in one message batch.
					if c.err_code == "" && c.answer_close {
						d.closing = true
						plat.drive_close_now(w)
					}
				}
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
			// Of the tab in front: another tab searches again when it is.
			if d.find.dirty && (d.find.active || d.filter) && i == app.active {append(&out, fmt.tprintf("doc[%d].find", i))}
		}
		if len(app.later.jobs) > 0 && !start_careful() {append(&out, "tabs not read yet")}
		if update_running(&app.update) {append(&out, "update")}
		if save_run_work() {append(&out, "save")}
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
		case .Pointer:
			plat.drive_pointer(w, a.x, a.y)
		case .Button:
			// Refusals are decided at accept time (drive_mouse_accept), so a step
			// that is not delivered here is a release of a button nobody held --
			// which is nothing to deliver.
			_, _ = plat.drive_button(w, a.button, a.down, a.x, a.y)
		case .Wheel:
			plat.drive_wheel(w, a.delta, a.horizontal, a.x, a.y)
		case .Clock_Tick:
			plat.drive_clock_tick(1)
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
	// Refused: what would start DefWindowProc's system-menu modal loop (Alt+Space),
	// which takes the keyboard. F10 does not: wnd_proc keeps it.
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
		if !ok {
			// Name every valid key: a script that sent "escape" (the name is "esc")
			// once went on as if the key had been pressed, and a flyout it meant to
			// close stayed open under the next click.
			sb := strings.builder_make(context.temp_allocator)
			for name, kk in key_names {
				if kk == .None || name == "" {continue}
				if strings.builder_len(sb) > 0 {strings.write_string(&sb, " ")}
				strings.write_string(&sb, name)
			}
			return a, "bad_chord", fmt.tprintf("unknown key %q in %q; the key names are: space %s", rest, s, strings.to_string(sb))
		}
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
			// "eager": the caller keeps the pipe open and sends one request after another.
			d.pipe.eager, _ = jbool(obj, "eager", d.pipe.eager)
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
		case "post":
			// Keys and characters POSTED by another thread at a chosen pace while the
			// real frames run (platform/drive_post.odin): what a text expander does.
			//   {"text":..., "form":"chars"|"keys"|"unicode", "gap_us":N, "frame_ms":N,
			//    "x":N, "y":N}
			// or {"form":"raw", "msgs":[[gap_us, message, wParam, lParam], ...], "open":path}.
			// "one_a_frame": true handles one event in each frame, as after a slow save.
			// The reply comes after the frame that handled the last of them.
			text, tok := jstring(obj, "text")
			fname, fok := jstring(obj, "form")
			gap, gok := jint(obj, "gap_us", 0)
			fms, mok := jint(obj, "frame_ms", 0)
			px, xok := jint(obj, "x", 0)
			py, yok := jint(obj, "y", 0)
			if (!tok && fname != "raw") || !gok || !mok || !xok || !yok || gap < 0 || gap > 1_000_000 || fms < 0 || fms > 1000 {
				drive_fail(c, "bad_args", "post needs \"text\"; gap_us 0..1000000, frame_ms 0..1000")
				break
			}
			form := plat.Drive_Post_Form.Chars
			switch fname {
			case "keys":
				form = .Keys
			case "unicode":
				form = .Unicode
			case "raw":
				form = .Raw
			case "chars":
			case:
				if fok {drive_fail(c, "bad_args", "form is chars, keys, unicode or raw")}
			}
			msgs := make([dynamic]plat.Drive_Post_Msg, context.temp_allocator)
			if mv, hm := jget(obj, "msgs"); hm {
				rows, rok := mv.(json.Array)
				for row in rows {
					v, vok := row.(json.Array)
					n: [4]i64
					for i in 0 ..< min(len(v), 4) {
						#partial switch x in v[i] {
						case json.Integer:
							n[i] = i64(x)
						case json.Float:
							n[i] = i64(x)
						case:
							vok = false
						}
					}
					if !vok || len(v) != 4 {rok = false;break}
					append(&msgs, plat.Drive_Post_Msg{n[0], u32(n[1]), uintptr(n[2]), int(n[3])})
				}
				if !rok {drive_fail(c, "bad_args", "msgs is a list of [gap_us, message, wParam, lParam]")}
			}
			open, _ := jstring(obj, "open")
			if c.err_code != "" {break}
			if !plat.drive_post_start(w, text, form, gap, i32(px), i32(py), msgs[:], open) {
				drive_fail(c, "refused", "post needs a hidden instance with no post running")
				break
			}
			if v, ho := jget(obj, "one_a_frame"); ho {
				if on, _ := v.(json.Boolean); on {input_budget = 0}
			}
			c.posting, c.waiting = true, true
			c.frame_ms, c.frame_t0 = fms, time.tick_now()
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
		case "open":
			// A file handed over by a second instance (or dropped): queued exactly
			// where WM_COPYDATA queues it, so the frame loop takes it the same way --
			// and, while a question shows, waits. The client checks
			// the path is inside the instance's scratch (newtpad_drive.dialog_path).
			p, has := jstring(obj, "path")
			if !has || p == "" {
				drive_fail(c, "bad_args", "open needs a \"path\"")
			} else if !plat.window_open_push(w, transmute([]u8)p) {
				drive_fail(c, "refused", "the open queue did not take it")
			}
		case "answer":
			// Answer the in-app question shown -- the driver's
			// stand-in for a click on one of its buttons: {"role": "primary" |
			// "other" | "cancel"} or {"button": k}. Applied in drive_frame_begin, run
			// by this frame's question_pump.
			c.answer_button = -1
			if tc, has := jget(obj, "then_close"); has {
				b, isb := tc.(json.Boolean)
				c.answer_close = isb && bool(b)
			}
			if role, has := jstring(obj, "role"); has {
				switch role {
				case "primary":
					c.answer_role = .Primary
				case "other":
					c.answer_role = .Other
				case "cancel":
					c.answer_role = .Cancel
				case:
					drive_fail(c, "bad_args", "role is primary, other or cancel")
				}
			} else if bv, ok := jint(obj, "button", -1); ok && bv >= 0 && bv < 3 {
				c.answer_button = int(bv)
			} else {
				drive_fail(c, "bad_args", "answer needs \"role\" or \"button\": 0..2")
			}
		case "ask": // handled in drive_frame_begin, beside `answer`
		case "endsession":
			// What Windows sends at logoff, through the real window procedure:
			// {"phase": "query"} is WM_QUERYENDSESSION, {"phase": "end"} is
			// WM_ENDSESSION(TRUE). The reply carries the query's answer.
			phase, _ := jstring(obj, "phase")
			if phase != "query" && phase != "end" {drive_fail(c, "bad_args", "endsession needs \"phase\": query or end");break}
			yes := plat.drive_end_session(w, phase == "end")
			c.extra = fmt.aprintf(",\"answered\":%v", yes)
		case "crash":
			// A real access violation on the main thread, through the real crash
			// filter (storeclaimtest.py: the crash journal of a main or a window
			// store). No reply: the process ends. Windows' own crash box is off,
			// and the filter is silent in a driven run.
			plat.crash_no_error_box_for_test()
			p := cast(^int)(uintptr(0))
			intrinsics.volatile_store(p, 42)
		case "clock":
			// Advance the virtual clock (app_now). The frame this command is
			// answered after already runs on the new time: an autosave debounce,
			// a notice's expiry, a caret phase. {"real":true}: it runs with the real one
			// from now on, for input whose own time counts (question.odin).
			if rv, hr := jget(obj, "real"); hr {
				if on, _ := rv.(json.Boolean); on {d.real_from = time.tick_now()}
				break
			}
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
		case "mouse":
			drive_mouse_accept(d, c, obj, w)
		case "wheel_settings":
			// Windows' lines and characters for a notch, as WM_SETTINGCHANGE would bring
			// them; lines -1 is "one screen at a time". A driven instance never reads the
			// machine's.
			lines, lok := jint(obj, "lines", 3)
			chars, cok := jint(obj, "chars", 3)
			if !lok || !cok || lines < plat.WHEEL_PAGE || chars < 0 || lines > 100 || chars > 100 {drive_fail(c, "bad_args", "lines -1..100, chars 0..100");break}
			w.wheel.lines, w.wheel.chars = int(lines), int(chars)
		case "size":
			// The window dragged to another size ({"w":N,"h":N}, client pixels).
			sw, wok := jint(obj, "w", 0)
			sh, hok := jint(obj, "h", 0)
			if !wok || !hok || sw < 100 || sh < 100 || sw > 4000 || sh > 4000 {drive_fail(c, "bad_args", "size needs \"w\" and \"h\": 100..4000");break}
			if !plat.drive_resize(w, i32(sw), i32(sh)) {drive_fail(c, "refused", "only a hidden instance is resized")}
		case "system_theme":
			// Windows' light/dark app mode changed: what
			// WM_SETTINGCHANGE "ImmersiveColorSet" does in a real instance, with the
			// answer given instead of read from the registry.
			_, has := jget(obj, "light")
			light, ok := jbool(obj, "light", false)
			if !has || !ok {drive_fail(c, "bad_args", "system_theme needs \"light\": true|false");break}
			g_system_light = light
			w.theme_changed = true
		case "high_contrast":
			// Windows' high contrast switched, with Night sky's
			// colors: what WM_SETTINGCHANGE does in a real instance.
			_, has := jget(obj, "on")
			on, ok := jbool(obj, "on", false)
			if !has || !ok {drive_fail(c, "bad_args", "high_contrast needs \"on\": true|false");break}
			g_high_contrast, g_hc_colors = on, HC_NIGHT_SKY
			w.contrast_changed = true
		case "gfx_lost":
			// The graphics device lost: the
			// next `n` presents report DXGI_ERROR_DEVICE_REMOVED, as a driver update
			// or a TDR makes Present answer. "recover": false turns recovery off, so
			// the loss takes the save-and-close path (the torn-off window's case).
			n, ok := jint(obj, "n", 1)
			if !ok || n < 1 || n > 10 {drive_fail(c, "bad_args", "gfx_lost \"n\" must be 1..10");break}
			rec, rok := jbool(obj, "recover", true)
			if !rok {drive_fail(c, "bad_args", "recover must be a bool");break}
			plat.g_test_present_lost = int(n)
			g_test_no_recover = !rec
		case "preview":
			// The preview's block tree; computed at frame_end like `layout`.
		case "layout":
			// Computed at frame_end, from the frame the reply is sent after.
			if _, has := jget(obj, "name"); has {
				n, ok := jstring(obj, "name")
				if !ok {drive_fail(c, "bad_args", "name must be a string");break}
				c.layout_name = strings.clone(n)
			}
		case "texts":
			// Every tab's text as the program holds it, and what a save would write
			// (drive_texts_json). Computed at frame_end like `layout`.
			n, ok := jint(obj, "max", 1 << 20)
			dump, dok := jbool(obj, "dump", false)
			if !ok || !dok || n < 0 {drive_fail(c, "bad_args", "texts takes \"max\": bytes and \"dump\": bool");break}
			c.texts_max, c.texts_dump = int(n), dump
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
			case "key", "type", "mods", "focus", "mouse":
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
		delete(c.layout_name)
		delete(c.acts)
		free(c)
	}

	// --- the mouse (T4) ---------------------------------------------------------------

	// {"cmd":"mouse","op":..., point, ...}. The point is "x"/"y" (client px), or
	// "on":"<layout name>" (the center of that widget's rect, from the same table
	// `layout` returns), or neither (the virtual pointer where it is). "at":{line,
	// col} is declined: see below.
	//
	//   move                         the pointer only
	//   press / release              one button edge; modifiers are NOT touched
	//                                (hold them with `mods` across commands)
	//   click  [clicks 1-3] [mods]   press/release pairs a frame apart, the click
	//                                clock 1 ms between them; mods held throughout
	//   drag   to:[x,y] | to_on      press, `steps` interpolated moves (one per
	//          [steps] [mods]        frame), release at the destination
	//   wheel  dy | dx [mods]        one notch per frame; dy > 0 is away from the
	//                                user (scroll up), dx > 0 is a tilt right
	//
	// "button" is left (default), right or middle. A press the non-client
	// hit-test puts on the caption, a border, minimize or maximize is refused
	// before anything is sent (platform drive_press_allowed); close goes in as the
	// real WM_NCLBUTTONDOWN.
	@(private = "file")
	drive_mouse_accept :: proc(d: ^Driver, c: ^Drive_Cmd, obj: json.Object, w: ^plat.Window) {
		op, _ := jstring(obj, "op")
		if op == "" {op = "click"}
		switch op {
		case "move", "press", "release", "click", "drag", "wheel":
		case:
			drive_fail(c, "bad_args", fmt.tprintf("mouse op %q is not move, press, release, click, drag or wheel", op))
			return
		}
		x, y, target, ok := drive_mouse_point(d, c, obj, "x", "y", "on", "at")
		if !ok {return}

		button := plat.Drive_Button.Left
		bn, _ := jstring(obj, "button")
		switch bn {
		case "", "left":
		case "right":
			button = .Right
		case "middle":
			button = .Middle
		case:
			drive_fail(c, "bad_args", fmt.tprintf("button %q is not left, right or middle", bn))
			return
		}
		clicks, cok := jint(obj, "clicks", 1)
		// A click's button stays down for the press frame plus `hold` more frames
		// before the release, as a real mouse's does (a human click is ~100 ms, six
		// frames). 0 is the old shape -- the release before the very next frame --
		// which every chrome test used until an earlier change and which hid a footer that no
		// held press could reach.
		hold, hok := jint(obj, "hold", 1)
		steps, sok := jint(obj, "steps", 8)
		dy, dyok := jint(obj, "dy", 0)
		dx, dxok := jint(obj, "dx", 0)
		if !cok || clicks < 1 || clicks > 3 {drive_fail(c, "bad_args", "clicks must be 1..3");return}
		if !hok || hold < 0 || hold > 120 {drive_fail(c, "bad_args", "hold must be 0..120 frames");return}
		if !sok || steps < 1 || steps > 200 {drive_fail(c, "bad_args", "steps must be 1..200");return}
		if !dyok || !dxok || abs(dy) > 100 || abs(dx) > 100 {drive_fail(c, "bad_args", "dy and dx must be -100..100 notches");return}
		if op == "wheel" && dy == 0 && dx == 0 {drive_fail(c, "bad_args", "wheel needs dy or dx");return}
		// A touchpad's step is a part of a notch; `together` puts every step in one frame.
		delta, dok := jint(obj, "delta", plat.WHEEL_NOTCH)
		together, tgok := jbool(obj, "together", false)
		if !dok || !tgok || delta < 1 || delta > 1200 {drive_fail(c, "bad_args", "delta must be 1..1200, together a bool");return}

		mods: [dynamic]plat.Drive_Mod
		mods.allocator = context.temp_allocator
		if mv, has := jget(obj, "mods"); has {
			arr, aok := mv.(json.Array)
			if !aok {drive_fail(c, "bad_args", "mods must be an array");return}
			if op != "click" && op != "drag" && op != "wheel" {drive_fail(c, "bad_args", "mods apply to click, drag and wheel; hold them with the mods command for press/release");return}
			for e in arr {
				s, sk := e.(json.String)
				m, mk := mod_from_name(string(s))
				if !sk || !mk {drive_fail(c, "bad_args", fmt.tprintf("unknown modifier %v (ctrl, shift, alt)", e));return}
				append(&mods, m)
			}
		}

		// The refusals, decided here so no step is ever half-delivered.
		hit := plat.drive_nc_hit(w, x, y)
		if op == "press" || op == "click" || op == "drag" {
			if !plat.drive_press_allowed(button, hit) {
				drive_fail(c, "refused_nonclient", fmt.tprintf("a %v press at (%d,%d) lands on the window's %s; caption and border presses enter the OS move/size loop (which tracks the real pointer); maximize waits on risk R1, and minimize on measuring where a window with no taskbar button is parked", button, x, y, plat.drive_hit_name(hit)))
				return
			}
			if op == "drag" && hit != plat.HT_CLIENT {
				drive_fail(c, "refused_nonclient", fmt.tprintf("a drag must start in the client area, not the %s", plat.drive_hit_name(hit)))
				return
			}
		}
		x1, y1 := x, y
		to_target := ""
		if op == "drag" {
			_, hto := jget(obj, "to")
			_, hton := jget(obj, "to_on")
			tav, htat := jget(obj, "to_at")
			if int(hto) + int(hton) + int(htat) != 1 {drive_fail(c, "bad_args", "drag needs exactly one of to:[x,y], to_on:\"name\" or to_at:{offset} / {line,col}");return}
			if htat {
				tx, ty, tdesc, tok := drive_text_point(d, c, tav, "to_at")
				if !tok {return}
				x1, y1 = tx, ty
				to_target = tdesc
			} else if hto {
				arr, aok := obj["to"].(json.Array)
				if !aok || len(arr) != 2 {drive_fail(c, "bad_args", "to must be [x, y]");return}
				pt: [2]i32
				for e, i in arr {
					#partial switch n in e {
					case json.Integer:
						pt[i] = i32(n)
					case json.Float:
						pt[i] = i32(n)
					case:
						drive_fail(c, "bad_args", "to must be [x, y] numbers")
						return
					}
				}
				x1, y1 = pt[0], pt[1]
			} else {
				name, _ := jstring(obj, "to_on")
				r, found := drive_layout_find(d, name)
				if !found {drive_fail(c, "unknown_widget", fmt.tprintf("no widget %q in the current layout (see the layout command)", name));return}
				x1, y1 = drive_rect_center(r)
				to_target = name
			}
		}

		// A new mouse COMMAND can never be the second half of a double-click.
		plat.drive_mouse_command_begin()
		f := 0
		for m in mods {append(&c.acts, Drive_Act{kind = .Mod_Down, mod = m, frame = 0})}
		switch op {
		case "move":
			append(&c.acts, Drive_Act{kind = .Pointer, x = x, y = y, frame = 0})
		case "press", "release":
			append(&c.acts, Drive_Act{kind = .Pointer, x = x, y = y, frame = 0})
			append(&c.acts, Drive_Act{kind = .Button, button = button, down = op == "press", x = x, y = y, frame = 0})
		case "click":
			append(&c.acts, Drive_Act{kind = .Pointer, x = x, y = y, frame = 0})
			for k in 0 ..< int(clicks) {
				if k > 0 {append(&c.acts, Drive_Act{kind = .Clock_Tick, frame = f})}
				append(&c.acts, Drive_Act{kind = .Button, button = button, down = true, x = x, y = y, frame = f})
				append(&c.acts, Drive_Act{kind = .Button, button = button, down = false, x = x, y = y, frame = f + 1 + int(hold)})
				f += 2 + int(hold)
			}
			f -= 1
		case "drag":
			append(&c.acts, Drive_Act{kind = .Pointer, x = x, y = y, frame = 0})
			append(&c.acts, Drive_Act{kind = .Button, button = button, down = true, x = x, y = y, frame = 0})
			for i in 1 ..= int(steps) {
				t := f32(i) / f32(steps)
				ix := x + i32(f32(x1 - x) * t)
				iy := y + i32(f32(y1 - y) * t)
				append(&c.acts, Drive_Act{kind = .Pointer, x = ix, y = iy, frame = i})
			}
			f = int(steps) + 1
			append(&c.acts, Drive_Act{kind = .Button, button = button, down = false, x = x1, y = y1, frame = f})
		case "wheel":
			append(&c.acts, Drive_Act{kind = .Pointer, x = x, y = y, frame = 0})
			for i in 0 ..< int(abs(dy)) {
				append(&c.acts, Drive_Act{kind = .Wheel, delta = i32(delta if dy > 0 else -delta), x = x, y = y, frame = f})
				if !together {f += 1}
			}
			for i in 0 ..< int(abs(dx)) {
				append(&c.acts, Drive_Act{kind = .Wheel, delta = i32(delta if dx > 0 else -delta), horizontal = true, x = x, y = y, frame = f})
				if !together {f += 1}
			}
			if !together {f -= 1}
		}
		for m in mods {append(&c.acts, Drive_Act{kind = .Mod_Up, mod = m, frame = f + 1})}

		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, ",\"op\":")
		jstr(&b, op)
		fmt.sbprintf(&b, ",\"at\":[%d,%d]", x, y)
		jkv_s(&b, "hit", plat.drive_hit_name(hit))
		strings.write_string(&b, ",\"target\":")
		if target != "" {jstr(&b, target)} else {strings.write_string(&b, "null")}
		if op == "click" {fmt.sbprintf(&b, ",\"hold\":%d", hold)}
		if op == "drag" {
			fmt.sbprintf(&b, ",\"to\":[%d,%d]", x1, y1)
			if to_target != "" {jkv_s(&b, "to_target", to_target)}
		}
		c.extra = strings.clone(strings.to_string(b))
	}

	// The command's point: x/y, or the center of `on`'s widget, or the text
	// position `at` names, or the virtual pointer as it stands.
	@(private = "file")
	drive_mouse_point :: proc(d: ^Driver, c: ^Drive_Cmd, obj: json.Object, kx, ky, kon, kat: string) -> (x, y: i32, target: string, ok: bool) {
		_, hx := jget(obj, kx)
		_, hy := jget(obj, ky)
		_, hon := jget(obj, kon)
		atv, hat := jget(obj, kat)
		if int(hon) + int(hat) + int(hx || hy) > 1 {drive_fail(c, "bad_args", "give one of x/y, on or at");return}
		if hat {
			return drive_text_point(d, c, atv, kat)
		}
		if hon {
			name, _ := jstring(obj, kon)
			r, found := drive_layout_find(d, name)
			if !found {drive_fail(c, "unknown_widget", fmt.tprintf("no widget %q in the current layout (see the layout command)", name));return}
			x, y = drive_rect_center(r)
			return x, y, name, true
		}
		if hx != hy {drive_fail(c, "bad_args", "x and y go together");return}
		if hx {
			xv, xok := jint(obj, kx, 0)
			yv, yok := jint(obj, ky, 0)
			if !xok || !yok || abs(xv) > 100_000 || abs(yv) > 100_000 {drive_fail(c, "bad_args", "x and y must be integers");return}
			return i32(xv), i32(yv), "", true
		}
		px, py := plat.window_cursor_client(d.window)
		if px == -1 && py == -1 {drive_fail(c, "bad_args", "no point given and the pointer has not been placed yet");return}
		return px, py, "", true
	}

	drive_rect_center :: proc(r: Drive_Rect) -> (x, y: i32) {
		return i32(r.x + r.w * 0.5), i32(r.y + r.h * 0.5)
	}

	// `at:{"offset":N}` or `at:{"line":L,"col":C}` (both as state.doc.caret states
	// them): a client point whose press puts the caret exactly there.
	//
	// NOT a second layout. The editor's press resolves a pixel through
	// doc_pos_at (main.odin), and that is the only producer asked here: each drawn
	// row's ends are probed, and inside the row that brackets the target a binary
	// search over x finds the first pixel doc_pos_at answers with it -- so the
	// point returned is one the click itself was shown to reach, never a pixel
	// derived from a formula that could drift from it (spec, Shape B). The
	// offset->pixel direction stays where it was: doc_draw, inline, for the caret.
	//
	// Line and column are compared the way the state dump computes them
	// (doc_line_at, and the column doc_cursor_col caches), so `at` a position and
	// then `state` reads that same position back -- the seam test checks it.
	//
	// Declined when something other than the editor would take the press (an
	// overlay, the grid, the filter view, a full Preview), when the target is on
	// no drawn row (scroll there first), and when no pixel reaches it (a column
	// inside a tab, past the panned edge).
	drive_text_point :: proc(d: ^Driver, c: ^Drive_Cmd, v: json.Value, key: string) -> (x, y: i32, desc: string, ok: bool) {
		obj, isobj := v.(json.Object)
		if !isobj {drive_fail(c, "bad_args", fmt.tprintf("%s must be {\"offset\":N} or {\"line\":L,\"col\":C}", key));return}
		want_off, want_line, want_col := -1, -1, -1
		if _, has := obj["offset"]; has {
			n, nok := jint(obj, "offset", -1)
			if !nok || n < 0 {drive_fail(c, "bad_args", fmt.tprintf("%s.offset must be an integer >= 0", key));return}
			want_off = int(n)
			desc = fmt.tprintf("offset %d", want_off)
		} else {
			l, lok := jint(obj, "line", -1)
			cc, cok := jint(obj, "col", -1)
			if !lok || !cok || l < 1 || cc < 1 {drive_fail(c, "bad_args", fmt.tprintf("%s needs offset, or line and col (both 1-based)", key));return}
			want_line, want_col = int(l), int(cc)
			desc = fmt.tprintf("line %d col %d", want_line, want_col)
		}
		rc := d.rc
		if rc == nil {drive_fail(c, "not_ready", "no frame has been presented yet");return}
		app, text := rc.app, rc.text
		doc := app_active(app)
		why := ""
		switch {
		case doc == nil || doc.kind != .Text:
			why = "the active tab is not a text document"
		case app.palette.active || app.menu.open >= 0 || app.menu.ctx || app.history.open:
			why = "an overlay (palette, menu or history) would take the press"
		case doc.table:
			why = "the grid takes no caret (use table.cell[r][c])"
		case doc.filter:
			why = "the filter view's caret is a row position in the filtered list, not a document offset doc_pos_at resolves (frame_filter_select owns the press)"
		case doc.md_mode == .Preview:
			why = "a full Preview has no editor pane"
		}
		if why != "" {drive_fail(c, "not_exposed", fmt.tprintf("%s: %s", key, why));return}

		W, H := f32(rc.window.width), f32(rc.window.height)
		px, char_w := rc.px, rc.char_w
		drawn := d.last_f.drawn
		ed_right := doc_editor_right(doc, W, app.settings.split_frac)
		ctop, cbot := doc_content_box(doc, H)
		xr := ed_right
		if doc.pt.length > 0 {xr, _ = editor_scrollbar_hit_x(doc, ed_right)}
		xl_i, xr_i := i32(GUTTER.clip_x + 0.999), i32(xr) - 1
		if xr_i < xl_i {drive_fail(c, "not_exposed", fmt.tprintf("%s: the editor has no width", key));return}
		lh := line_height(px)

		// The comparison key along one row: the offset itself, or its column.
		key_of :: proc(doc: ^Document, t: ^plat.Text, off: int, by_col: bool) -> int {
			if !by_col {return off}
			ls, exact := base.pt_line_start_cap(&doc.pt, off, STATUS_COL_CAP)
			return line_cell_col(doc, t, ls, off) + 1 if exact else -1
		}
		by_col := want_off < 0
		target := want_col if by_col else want_off
		line, prev := 0, -1
		for r in 0 ..< drawn {
			yc := row_rect_y(px, r) + lh * 0.5
			if yc < ctop || yc >= cbot || row_at_y(px, yc) != r {continue}
			yi := i32(yc)
			lo := doc_pos_at(doc, text, xl_i, yi, px, char_w, drawn)
			hi := doc_pos_at(doc, text, xr_i, yi, px, char_w, drawn)
			if by_col {
				// The row's line, carried forward from the first row rather than
				// recounted from byte 0 on every row.
				// Every row is either a line's first row (the byte before it is a
				// newline) or a wrapped continuation of the row above.
				if prev < 0 {
					// Only an EXACT line can be aimed at; an estimate is "not exposed".
					if l, ex := doc_line_at(doc, lo); ex {line = l}
				} else if line > 0 && lo > prev {
					nl: [1]u8
					if base.pt_read(&doc.pt, lo - 1, nl[:]) == 1 && nl[0] == '\n' {line += 1}
				}
				prev = lo
				if line == 0 {drive_fail(c, "not_exposed", fmt.tprintf("%s: the line index has not reached the view yet, so its line number is not exact; use offset or wait idle", key));return}
				if line != want_line {continue}
			}
			klo, khi := key_of(doc, text, lo, by_col), key_of(doc, text, hi, by_col)
			if target < klo || target > khi {continue}
			// The first x whose answer reaches the target; doc_pos_at is
			// non-decreasing along a row.
			a, b := xl_i, xr_i
			for a < b {
				m := a + (b - a) / 2
				if key_of(doc, text, doc_pos_at(doc, text, m, yi, px, char_w, drawn), by_col) >= target {b = m} else {a = m + 1}
			}
			if key_of(doc, text, doc_pos_at(doc, text, a, yi, px, char_w, drawn), by_col) == target {
				return a, yi, desc, true
			}
		}
		drive_fail(c, "not_visible", fmt.tprintf("%s: no drawn pixel puts the caret at %s -- scroll it into view first (it may also sit inside a tab, or past the panned edge)", key, desc))
		return
	}

	@(private = "file")
	drive_layout_find :: proc(d: ^Driver, name: string) -> (Drive_Rect, bool) {
		if d.rc == nil {return {}, false}
		for r in drive_layout(d.rc, d.last_f) {
			if r.name == name {return r, true}
		}
		return {}, false
	}

	// --- the layout table (T4) ---------------------------------------------------------
	//
	// Every named widget a click can land on, each rect FROM THE PRODUCER the frame
	// itself hit-tests against -- title_bar, palette_layout,
	// find_controls, status_bar_layout and so on. Nothing here computes a rect of
	// its own; where the product has no rect producer but does have a hit-test
	// predicate (a dropdown's rows, the history panel, the caption buttons), the
	// predicate is PROBED along a line and its runs become the rects, so the table
	// can only ever say what a click would actually reach. Where neither exists the
	// widget is listed in DRIVE_NOT_EXPOSED with the reason instead of being
	// invented. Order is hit precedence: overlays, then more specific rects before
	// the ones that contain them, so `hover` is the first match.

	Drive_Rect :: Control // the product's own list (controls.odin)

	DRIVE_NOT_EXPOSED := [?][2]string {
		{"settings.ctl[k] (clipped)", "a Settings control partly scrolled out of the sheet's body is not listed: the chrome pass has no scissor, so the sheet draws only controls wholly inside the body, and the hit-test reaches only those (ui.Sheet_Part.inside). Scroll first"},
		{"preview text", "not clickable widgets: the preview's glyph rects are listed by the `preview` command (md_preview_dump, from md_pass's own placement), not here. Drag across md.pane"},
		{"preview links", "md_preview_link_at is pixel->link only; no list of link rects is produced (the HTML reader's placeholder actions are the exception: `preview.allow[k]`)"},
		{"table.edge[c]", "the resize grab zone is a predicate (table_edge_at, +-4px around a boundary) with no rect; drag from a header boundary by coordinates"},
		{"vscroll.*.track", "only the thumb is exposed: a track press jumps by vbar_grab_at, whose landing depends on the thumb, so the track has no single effect"},
		{"menu.vbar", "a BAR dropdown never overflows a usable window; a context menu's bar (the column filter's, past MENU_MAX_ROWS values) is `ctxmenu.vbar`, menu_layout's thumb"},
		{"filter rows", "filter_press_route / frame_filter_select resolve a press in the filter list; it is exposed as `editor` with effect filter_caret (a click places the filter view's caret, a double click jumps), with no per-row rect"},
	}

	// What a click can reach (controls.odin), without the texts and the parts that hold others.
	drive_layout :: proc(rc: ^Render_Ctx, f: Drive_Frame) -> [dynamic]Drive_Rect {
		out := make([dynamic]Drive_Rect, context.temp_allocator)
		for c in controls_shown(rc, f.trows, f.drawn) {if !c.passive {append(&out, c)}}
		return out
	}
	@(private = "file")
	drive_layout_json :: proc(b: ^strings.Builder, rc: ^Render_Ctx, f: Drive_Frame, only: string) {
		L := drive_layout(rc, f)
		strings.write_string(b, ",\"widgets\":[")
		n := 0
		for r in L {
			if only != "" && r.name != only {continue}
			if n > 0 {strings.write_byte(b, ',')}
			n += 1
			strings.write_string(b, "{\"name\":")
			jstr(b, r.name)
			cx, cy := drive_rect_center(r)
			fmt.sbprintf(b, ",\"x\":%v,\"y\":%v,\"w\":%v,\"h\":%v,\"center\":[%d,%d]", r.x, r.y, r.w, r.h, cx, cy)
			jkv_s(b, "effect", r.effect)
			if r.cmd != .None {jkv_s(b, "cmd", fmt.tprintf("%v", r.cmd))}
			if r.slot >= 0 {fmt.sbprintf(b, ",\"slot\":%d", r.slot)}
			if r.label != "" {jkv_s(b, "label", r.label)}
			if r.menu_row {
				fmt.sbprintf(b, ",\"enabled\":%v,\"hover\":%v,\"kbd\":%v", r.enabled, r.hover, r.kbd)
				if r.sep {strings.write_string(b, ",\"sep\":true")}
			} else if !r.enabled {strings.write_string(b, ",\"enabled\":false")}
			if r.pick_cmd != .None {jkv_s(b, "pick_cmd", fmt.tprintf("%v", r.pick_cmd))}
			if r.pick_slot >= 0 {fmt.sbprintf(b, ",\"pick_slot\":%d", r.pick_slot)}
			strings.write_byte(b, '}')
		}
		strings.write_byte(b, ']')
		if only == "" {
			strings.write_string(b, ",\"not_exposed\":[")
			for ne, i in DRIVE_NOT_EXPOSED {
				if i > 0 {strings.write_byte(b, ',')}
				strings.write_string(b, "{\"name\":")
				jstr(b, ne[0])
				jkv_s(b, "why", ne[1])
				strings.write_byte(b, '}')
			}
			strings.write_byte(b, ']')
		}
		// `ctxmenu.target`: what an open context menu acts on -- not a
		// rect, so a key of the reply rather than a widget.
		if rc.app.menu.ctx && (only == "" || only == "ctxmenu.target") {
			tg := rc.app.menu.target
			fmt.sbprintf(b, ",\"ctxmenu.target\":{{\"surface\":\"%v\",\"doc_gen\":%d,\"has_link\":%v}}", tg.surface, tg.doc_gen, tg.has_link)
			if only == "ctxmenu.target" {n += 1}
		}
		if only != "" && n == 0 {
			strings.write_string(b, ",\"missing\":")
			jstr(b, only)
		}
	}


	// --- replies -------------------------------------------------------------------

	// After render_frame and present, before the frame's temp memory goes: open the
	// pipe on the first frame (so "connectable" means "a frame is on screen"), and
	// answer the command in flight once its last step has been drawn.
	drive_frame_end :: proc(d: ^Driver, rc: ^Render_Ctx, f: Drive_Frame) {
		d.frame += 1
		d.gfx = rc.gfx
		d.rc = rc
		d.last_f = f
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
		if c != nil && c.err_code == "" && c.posting {
			c.frames += 1
			if c.frame_ms > 0 {
				el := i64(time.duration_milliseconds(time.tick_since(c.frame_t0)))
				if el < c.frame_ms {time.sleep(time.Duration(c.frame_ms - el) * time.Millisecond)}
				c.frame_t0 = time.tick_now()
			}
			if !plat.drive_posting() && !plat.window_input_waiting(rc.window) {
				c.posting, c.waiting = false, false
				input_budget = INPUT_BUDGET
				c.extra = fmt.aprintf(",\"frames\":%d,\"posted\":%d", c.frames, plat.drive_posted())
			}
		}
		if c == nil || (c.err_code == "" && (c.next < c.n_frames || c.waiting)) {return}
		// A burst over the frame's input budget: the reply is for the frame that handled
		// the last of it.
		if c.err_code == "" && plat.window_input_pending(rc.window) {return}

		if c.err_code == "" && c.name == "preview" {
			// The preview's box tree from the REAL pass (md_preview_dump rides md_pass);
			// nothing here computes a coordinate. The project notes.
			pb := strings.builder_make(context.temp_allocator)
			doc := app_active(rc.app)
			if doc == nil {
				drive_fail(c, "no_doc", "no active document")
			} else if ok, why := md_preview_dump(rc.gfx, rc.text, md_pdoc(doc), rc.px, f32(rc.window.width), f32(rc.window.height), rc.app.settings.split_frac, &pb); !ok {
				drive_fail(c, "not_exposed", why)
			} else {
				delete(c.extra)
				c.extra = strings.clone(strings.to_string(pb))
			}
		}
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
			case "layout":
				drive_layout_json(&b, rc, f, c.layout_name)
			case "texts":
				drive_texts_json(&b, d, rc.app, c.texts_max, c.texts_dump)
			case "key", "type", "mouse", "mods", "focus":
				// What the frame loop dispatched while this command ran.
				strings.write_string(&b, ",\"dispatched\":[")
				for e, i in d.dispatched {
					if i > 0 {strings.write_byte(&b, ',')}
					strings.write_string(&b, "{\"cmd\":")
					jstr(&b, fmt.tprintf("%v", e.cmd))
					if e.picked {
						if e.pick_slot >= 0 {
							fmt.sbprintf(&b, ",\"pick_slot\":%d", e.pick_slot)
						} else {
							strings.write_string(&b, ",\"pick_cmd\":")
							jstr(&b, fmt.tprintf("%v", e.pick_cmd))
						}
					}
					strings.write_byte(&b, '}')
				}
				strings.write_byte(&b, ']')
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
		clear(&d.dispatched)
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
		// Which store this process writes: the main one, a window's own
		// (torn off, or Newtpad open in another Windows session), or none.
		jkv_s(b, "store", "main" if plat.main_lock_held() else ("window" if session_owns_window_store() else "none"))
		sd, _ := session_dir()
		jkv_s(b, "store_dir", sd)
		jkv_s(b, "notice", rc.app.notice)
		fmt.sbprintf(b, ",\"stalled_clients\":%d,\"dialogs_pending\":%d", d.pipe.stalled, plat.drive_dialog_pending())
		x, y, _, _ := plat.window_screen_rect(w)
		fmt.sbprintf(b, ",\"window\":{{\"x\":%d,\"y\":%d,\"w\":%d,\"h\":%d,\"dpi\":%d,\"visible\":%v,\"hidden\":%v}}", x, y, w.width, w.height, w.dpi, plat.window_is_visible(w), plat.drive_is_hidden())
	}

	// Every tab's text, for a test that must know it whole (randomuser.py): its length and
	// CRC-32, and the same two for the bytes that a save would write now (save_pieces, the
	// one maker of them). With `state`, the number of the text (Document.state_id), a test
	// can say that a number always means the same text. `near` is the text around the caret
	// and the anchor, in hex: is each of them between two whole characters? A read that is
	// refused gives no checksum, and leaves no mark on the document.
	@(private = "file")
	drive_texts_json :: proc(b: ^strings.Builder, d: ^Driver, app: ^App, max_bytes: int, dump: bool) {
		Sink :: struct {
			text, file: u32,
			wrote:      i64,
			h:          ^os.File,
		}
		strings.write_string(b, ",\"texts\":[")
		first := true
		for doc, slot in app.docs {
			if doc == nil {continue}
			if !first {strings.write_byte(b, ',')}
			first = false
			fmt.sbprintf(b, "{{\"slot\":%d,\"gen\":%d,\"active\":%v,\"bytes\":%d,\"later\":%v", slot, doc.gen, slot == app.active, doc.pt.length, doc.later != nil)
			jkv_s(b, "path", doc.path)
			jkv_s(b, "enc", enc_name(doc.enc))
			jkv_s(b, "eol", fmt.tprintf("%v", doc.eol))
			fmt.sbprintf(b, ",\"bom\":%v,\"state\":%d,\"saved_state\":%d,\"undo\":%d,\"redo\":%d", doc.had_bom, doc.state_id, doc.saved_id, len(doc.undo), len(doc.redo))
			fmt.sbprintf(b, ",\"absorbed\":%d,\"revision\":%d,\"unsaved\":%v,\"modified\":%v", len(doc.absorbed), doc.revision, doc_unsaved(doc), doc.modified)
			fmt.sbprintf(b, ",\"disk_changed\":%v,\"disk_gone\":%v,\"cell_open\":%v,\"saving\":%v,\"recovered\":%v", doc.disk_changed, doc.disk_gone, doc.table_editing, save_run_of(doc) != nil, doc.recovered || doc.recovered_file != "")
			fmt.sbprintf(b, ",\"read_only\":%v", doc_read_only_view(doc))
			fmt.sbprintf(b, ",\"about\":%v,\"cursor\":%d,\"anchor\":%d,\"top\":%d", about_tab(doc), doc.cursor, doc.anchor, doc.top)
			had := doc.pt.fault
			doc.pt.fault = false
			strings.write_string(b, ",\"near\":[")
			for at, i in ([2]int{doc.cursor, doc.anchor}) {
				near: [32]u8
				lo := clamp(at - 16, 0, doc.pt.length)
				n := base.pt_read(&doc.pt, lo, near[:clamp(doc.pt.length - lo, 0, 32)])
				if i > 0 {strings.write_byte(b, ',')}
				fmt.sbprintf(b, "[%d,\"", at - lo)
				for c in near[:n] {fmt.sbprintf(b, "%02x", c)}
				strings.write_string(b, "\"]")
			}
			strings.write_byte(b, ']')
			if doc.pt.length <= max_bytes && doc.later == nil {
				sink: Sink
				path := fmt.tprintf("%s\\drive\\text-%d.txt", d.session_dir, doc.gen)
				if dump {sink.h, _ = os.open(path, os.File_Flags{.Write, .Create, .Trunc})}
				bufs := save_bufs_make(doc.enc)
				_, out := save_pieces(&bufs, save_form(doc), doc.pt.length, doc, proc(src: rawptr, at: int, dst: []u8) -> int {
						return base.pt_read_ex(&(^Document)(src).pt, at, dst, true)
					}, &sink, proc(to: rawptr, text, bytes: []u8) -> bool {
						s := (^Sink)(to)
						s.text, s.file = hash.crc32(text, s.text), hash.crc32(bytes, s.file)
						s.wrote += i64(len(bytes))
						if s.h != nil {os.write(s.h, text)}
						return true
					})
				save_bufs_free(&bufs)
				if sink.h != nil {
					os.close(sink.h)
					jkv_s(b, "dump", path)
				}
				if out.err == .None && !doc.pt.fault {fmt.sbprintf(b, ",\"crc\":%d,\"file_crc\":%d,\"file_bytes\":%d", sink.text, sink.file, sink.wrote)}
			}
			doc.pt.fault = had
			strings.write_byte(b, '}')
		}
		strings.write_byte(b, ']')
	}

	// The state dump: read from the producers the frame itself uses.
	// The table's current cell, by the byte its row begins at, and the block around it.
	@(private = "file")
	drive_table_cell :: proc(b: ^strings.Builder, doc: ^Document, rows: int) {
		c, ok := table_cur(doc)
		if !ok {
			fmt.sbprint(b, ",\"cell\":null")
			return
		}
		slot := table_slot(doc, c, rows)
		fmt.sbprintf(b, ",\"cell\":{{\"row_offset\":%d,\"slot\":%d,\"col\":%d,\"head\":%v,\"below\":%v,\"goes_on\":%v,\"text\":", c.p, slot, c.col, c.head, c.below, doc.table_cur.resume)
		jstr(b, table_shown_cell(doc, c.p, c.col))
		// The numbers that are drawn beside the rows, from the top, and how they come there.
		fmt.sbprintf(b, ",\"headerless\":%v,\"hidden\":%d,\"rows\":[", doc.table_headerless, table_hidden_rows(doc))
		for n, i in table_abs_rows(doc, rows) {
			if n == TABLE_ABS_NONE {break}
			fmt.sbprintf(b, "%s%d", "," if i > 0 else "", n + 1)
		}
		fmt.sbprint(b, "],\"sort\":[")
		for k, i in doc.table_sort.keys[:doc.table_sort.nkeys] {fmt.sbprintf(b, "%s[%d,%v,%v]", "," if i > 0 else "", k.col, k.desc, k.numeric)}
		fmt.sbprint(b, "]}")
		if doc.table_editing {jkv_s(b, "cell_edit", string(doc.table_edit_buf[:]))}
		if bl, bok := table_block(doc); bok && bl.many {fmt.sbprintf(b, ",\"cells\":[%d,%d,%d,%d]", bl.p0, bl.p1, bl.c0, bl.c1)}
	}

	drive_state_json :: proc(b: ^strings.Builder, rc: ^Render_Ctx, f: Drive_Frame, secs: bit_set[Drive_Section]) {
		app, w, text := rc.app, rc.window, rc.text
		doc := app_active(app)
		W, H := f32(w.width), f32(w.height)

		if .Window in secs {
			x, y, _, _ := plat.window_screen_rect(w)
			px, py := plat.window_cursor_client(w)
			mc, ms, ma := plat.drive_mods_held()
			fmt.sbprintf(b, ",\"window\":{{\"x\":%d,\"y\":%d,\"w\":%d,\"h\":%d,\"dpi\":%d,\"scale\":%v", x, y, w.width, w.height, w.dpi, plat.window_scale(w))
			fmt.sbprintf(b, ",\"frames\":%d,\"visible\":%v,\"maximized\":%v,\"active\":%v,\"kbd_nav\":%v", plat.g_frames_shown, plat.window_is_visible(w), w.maximized, w.active, w.kbd_nav)
			mx, my, mw, mh := plat.window_monitor_rect(w)
			fmt.sbprintf(b, ",\"full_screen\":%v,\"monitor\":[%d,%d,%d,%d]", w.full.on, mx, my, mw, mh)
			jkv_s(b, "cursor", fmt.tprintf("%v", w.cursor))
			fmt.sbprintf(b, ",\"pointer\":[%d,%d],\"mods\":{{\"ctrl\":%v,\"shift\":%v,\"alt\":%v}},\"mouse_down\":%v", px, py, mc, ms, ma, w.mouse_down)
			// T4: what the pointer is over (the first `layout` widget containing it,
			// overlays first), the buttons the driver holds, and every gesture latch.
			strings.write_string(b, ",\"hover\":")
			hover := ""
			for r in drive_layout(rc, f) {
				if f32(px) >= r.x && f32(px) < r.x + r.w && f32(py) >= r.y && f32(py) < r.y + r.h {hover = r.name;break}
			}
			if hover != "" {jstr(b, hover)} else {strings.write_string(b, "null")}
			bl, br, bm := plat.drive_buttons_held()
			fmt.sbprintf(b, ",\"buttons\":{{\"left\":%v,\"right\":%v,\"middle\":%v}}", bl, br, bm)
			dr := f.drags
			#assert(size_of(Drag_Latches) == 8, "a new Drag_Latches field must be reported in state.window.drags")
			// sel_dragging and block_drag.alt are re-armed at the NEXT press, not
			// cleared at the release -- harmless, because every reader also needs
			// mouse_down -- so they are reported live only while the button is held.
			fmt.sbprintf(b, ",\"drags\":{{\"vscroll\":%v,\"hscroll\":%v,\"preview\":%v,\"divider\":%v,\"col_resize\":%v,\"menu_scroll\":%v,\"md_sel\":%v,\"filter_sel\":%v,\"tab\":%v,\"select\":%v,\"block_alt\":%v}}", dr.vscroll, dr.hscroll, dr.preview, dr.divider, dr.col_resize, dr.menu_scroll, dr.md_sel, dr.filter_sel, app.tab_drag, f.sel_dragging && w.mouse_down, f.block_alt && w.mouse_down)
			fmt.sbprintf(b, ",\"click_count\":%d", w.mouse_count)
			fmt.sbprintf(b, ",\"recover_redraws\":%d", g_test_recover_redraws)
			jkv_s(b, "title", plat.window_get_title(w))
			jkv_s(b, "tooltip", tooltip_view(app, doc, text, w).tip.text if doc != nil else "") // the whole text, not as cut
			strings.write_byte(b, '}')
		}

		if .Tabs in secs {
			strings.write_string(b, ",\"tabs\":[")
			B := title_bar(app, w, text, W)
			i := 0
			for d, slot in app.docs {
				if d == nil {continue}
				drawn := false
				for v in B.views {if v.slot == slot {drawn = true}}
				if i > 0 {strings.write_byte(b, ',')}
				i += 1
				fmt.sbprintf(b, "{{\"slot\":%d", slot)
				jkv_s(b, "label", tab_label(app, d))
				jkv_s(b, "path", d.path)
				fmt.sbprintf(b, ",\"dirty\":%v,\"active\":%v", doc_unsaved(d), slot == app.active)
				jkv_s(b, "kind", lower_v(d.kind))
				fmt.sbprintf(b, ",\"drawn\":%v}}", drawn)
			}
			strings.write_byte(b, ']')
		}

		if .Doc in secs && doc != nil {
			fmt.sbprintf(b, ",\"doc\":{{\"slot\":%d", app.active)
			jkv_s(b, "kind", lower_v(doc.kind))
			jkv_s(b, "enc", enc_name(doc.enc))
			jkv_s(b, "eol", fmt.tprintf("%v", doc_eol_shown(doc)))
			fmt.sbprintf(b, ",\"bytes\":%d,\"lines\":%d,\"lines_exact\":%v", doc.pt.length, doc_line_count(doc), doc_index_done(doc))
			// The status bar's own producer (doc_line_at): `line` is the number the
			// cell shows, `line_exact` false when the cell shows it as `~N` (the
			// line index has not reached the caret). null only when there is
			// nothing to say yet. `line_capped` is kept for older scripts: true
			// whenever the number is not exact.
			line, lex := doc_cursor_line(doc)
			col := doc_cursor_col(doc, text)
			fmt.sbprintf(b, ",\"caret\":{{\"offset\":%d,\"line\":", doc.cursor)
			if line > 0 {fmt.sbprintf(b, "%d", line)} else {strings.write_string(b, "null")}
			strings.write_string(b, ",\"col\":")
			if col > 0 {fmt.sbprintf(b, "%d", col)} else {strings.write_string(b, "null")}
			fmt.sbprintf(b, ",\"line_exact\":%v,\"line_capped\":%v}}", line > 0 && lex, line == 0 || !lex)
			fmt.sbprintf(b, ",\"anchor\":{{\"offset\":%d,\"line\":", doc.anchor)
			if al, aex := doc_line_at(doc, doc.anchor); al > 0 {fmt.sbprintf(b, "%d,\"line_exact\":%v", al, aex)} else {strings.write_string(b, "null")}
			strings.write_byte(b, '}')
			// All of them in the order of the text, [caret, other end], the first 500.
			fmt.sbprintf(b, ",\"caret_count\":%d,\"carets\":[", carets_count(doc))
			for c, i in carets_all(doc) {
				if i == 500 {break}
				fmt.sbprintf(b, "%s[%d,%d]", "," if i > 0 else "", c.cursor, c.anchor)
			}
			strings.write_byte(b, ']')
			lo, hi := doc_sel_range(doc)
			SEL_TEXT_CAP :: 4096
			n := min(hi - lo, SEL_TEXT_CAP)
			sel := make([]u8, max(n, 0), context.temp_allocator)
			if n > 0 {base.pt_read(&doc.pt, lo, sel)}
			fmt.sbprintf(b, ",\"selection\":{{\"start\":%d,\"end\":%d", lo, hi)
			jkv_s(b, "text", string(sel))
			fmt.sbprintf(b, ",\"truncated\":%v}}", hi - lo > SEL_TEXT_CAP)
			fmt.sbprintf(b, ",\"top_offset\":%d,\"h_scroll\":%d,\"wrap\":%v", doc.top, doc.h_scroll, doc.wrap)
			// Field wrap: on/off, and where the splits come from --
			// a definition's id, "auto-log"/"auto-tab"/"auto-pipe"/"auto-bracketed", or "".
			fmt.sbprintf(b, ",\"field_wrap\":%v,\"fields\":", doc.field_wrap)
			jstr(b, field_source_name(doc))
			// ...and the status bar's own words for it, from the producer the status
			// bar draws (field_wrap_label), so a driven test can read what the user
			// reads -- including "no fields found" (an earlier change owed).
			jkv_s(b, "field_wrap_label", strings.trim_space(field_wrap_label(doc)))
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
			if doc.find.all.on {view = "all tabs"} // over any of them
			jkv_s(b, "view", view)
			jkv_s(b, "md_mode", lower_v(doc.md_mode))
			fmt.sbprintf(b, ",\"table\":%v,\"table_editing\":%v,\"filter\":%v,\"read_only_view\":%v", doc.table, doc.table_editing, doc.filter, doc_read_only_view(doc))
			if doc.table_editing {fmt.sbprintf(b, ",\"table_edit\":[%d,%d]", doc.table_edit_row, doc.table_edit_col)}
			if doc.table {drive_table_cell(b, doc, f.trows)}
			fmt.sbprintf(b, ",\"block\":%v", doc.block)
			if doc.block {
				fmt.sbprintf(b, ",\"block_cells\":[%d,%d]", doc.block_anchor_cell, doc.block_cursor_cell)
				// The two corners' rows, by the offset of each row's first byte.
				fmt.sbprintf(b, ",\"block_rows\":[%d,%d]", doc.block_anchor_line_start, doc.block_cursor_line_start)
			}
			// Whole rows on screen: the text's, and the grid's.
			fmt.sbprintf(b, ",\"view_rows\":%d,\"grid_rows\":%d", doc.view_rows, f.trows)
			pd := md_pdoc(doc) // the preview's Document: the HTML reader's shadow, or doc
			fmt.sbprintf(b, ",\"md_top\":[%d,%.1f]", pd.md_top.block, pd.md_top.px)
			fmt.sbprintf(b, ",\"md_sel\":{{\"on\":%v,\"drag\":%v", pd.md_sel_on, pd.md_sel_drag)
			jkv_s(b, "a", fmt.tprintf("%v", pd.md_sel_a))
			jkv_s(b, "b", fmt.tprintf("%v", pd.md_sel_b))
			// What Ctrl+C would copy: the clipboard's own call.
			if st, sok := md_preview_sel_text(rc.gfx, text, pd, rc.px, W, H, rc.app.settings.split_frac); sok {
				jkv_s(b, "text", st[:min(len(st), 4096)])
			}
			strings.write_byte(b, '}')
			fmt.sbprintf(b, ",\"md_column\":%d,\"split_frac\":%v", int(rc.app.settings.md_column), rc.app.settings.split_frac)
			fmt.sbprintf(b, ",\"table_sorted\":%v,\"table_making\":%v,\"table_landed\":%d", table_sorted(doc), table_run_on(doc), table_run_landed)
			// The live sort's key columns, primary first -- so a header click is
			// checked for WHICH column it sorted, not just that something sorted.
			strings.write_string(b, ",\"table_sort_cols\":[")
			if table_sorted(doc) {
				for i in 0 ..< doc.table_sort.nkeys {
					if i > 0 {strings.write_byte(b, ',')}
					fmt.sbprintf(b, "%d", doc.table_sort.keys[i].col)
				}
			}
			strings.write_byte(b, ']')
			fmt.sbprintf(b, ",\"modified\":%v,\"disk_changed\":%v,\"disk_gone\":%v,\"recovered\":%v}}", doc.modified, doc.disk_changed, doc.disk_gone, doc.recovered)
		}

		if .Overlay in secs {
			m := &app.menu
			fmt.sbprintf(b, ",\"overlay\":{{\"menu\":{{\"active\":%v,\"mode\":%v,\"open\":%d,\"item\":%d,\"ctx\":%v,\"own_row\":%v}}", menu_is_active(app), m.mode, m.open, m.item, m.ctx, MENU_ROW_SHOWN)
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
				// The words beside the text and whether they are red (find_bar_count, what
				// the draw shows), and the search field's caret and selection.
				count, danger := find_bar_count(app, doc)
				jkv_s(b, "count", count)
				fmt.sbprintf(b, ",\"danger\":%v,\"field_caret\":%d,\"field_anchor\":%d", danger, fd.fstate[0].caret, fd.fstate[0].anchor)
				fmt.sbprintf(b, ",\"regex\":%v,\"case\":%v,\"word\":%v,\"matches\":%d,\"current\":%d,\"truncated\":%v,\"dirty\":%v}}", fd.regex, fd.case_sens, fd.whole_word, find_total(doc), fd.current, fd.truncated, fd.dirty)
			}
			fmt.sbprintf(b, ",\"history\":{{\"open\":%v}}}}", app.history.open)
		}

		if .Status in secs && doc != nil {
			// The bar's one producer, with the same inputs the draw hands it
			// (render_frame's status block; the cell width it took is gone since
			// Hearth batch 2 measured the cells).
			F := doc_footer_layout(app, doc, text, W, H)
			// "error": the Error notice showing (the card since Hearth batch 7; it
			// held the bar before), kept so scripts that read it still can.
			strings.write_string(b, ",\"status\":{\"error\":")
			if app_error_active(app) {jstr(b, app.notice)} else {strings.write_string(b, "null")}
			strings.write_string(b, ",\"cells\":[")
			for c, i in footer_cells_by_x(&F) {
				if i > 0 {strings.write_byte(b, ',')}
				// The slots pad with FIGURE SPACE; the driver reports the text. A
				// switch reports its current segment.
				jstr(b, strings.trim(c.segs[c.seg_on] if c.nseg > 0 else c.label, "  "))
			}
			strings.write_byte(b, ']')
			jkv_s(b, "msg", strings.trim_space(F.msg))
			// `focus` is the footer's own; `region` is where the keyboard is (F6,
			// focus.odin) and `region_index` the stop in the title row or the band.
			// The message rows that show above the footer (tab_note.odin).
			strings.write_string(b, ",\"tab_notes\":[")
			TV := tab_note_view(app, doc, text, W, H)
			for r in 0 ..< TV.n {
				if r > 0 {strings.write_byte(b, ',')}
				jstr(b, TV.notes[r].text)
			}
			// ...and `stop`, the control of Find that Tab reached.
			stop: ui.Find_Hit
			if app.focus.region == .Find && doc != nil && doc.find.active {stop = find_focus_hit(find_card(doc, text, W, find_env(app, doc)), app.focus.index)}
			fmt.sbprintf(b, "],\"revealed\":%v,\"focus\":%v,\"region\":\"%v\",\"region_index\":%d,\"stop\":\"%v %d\"}}", F.revealed, app.footer.focus, focus_current(app, doc), app.focus.index, stop.kind, stop.index)
		}

		if .Notice in secs {
			strings.write_string(b, ",\"notice\":{")
			jkv_s(b, "text", app.notice, false)
			jkv_s(b, "kind", fmt.tprintf("%v", app.notice_kind))
			jkv_s(b, "id", fmt.tprintf("%v", app.notice_id))
			strings.write_string(b, ",\"actions\":[")
			for k in 0 ..< app.notice_n_acts {
				if k > 0 {strings.write_byte(b, ',')}
				jstr(b, app.notice_acts[k].label)
			}
			fmt.sbprintf(b, "],\"waiting\":%d", len(app.notice_wait))
			fmt.sbprintf(b, ",\"info_active\":%v,\"saved_active\":%v,\"error_active\":%v}}", app_notice_active(app), app_saved_active(app), app_error_active(app))
		}

		// The question shown: its id (the kind), the oracle name it
		// answers to, its words, its buttons, the default and the focused one, and
		// how many wait behind it. null when none shows.
		if .Question in secs {
			strings.write_string(b, ",\"question\":")
			if q := question_head(app); q != nil {
				v := question_view(app, q)
				strings.write_string(b, "{")
				jkv_s(b, "id", fmt.tprintf("%v", q.kind), false)
				jkv_s(b, "oracle", v.oracle)
				jkv_s(b, "title", v.title)
				jkv_s(b, "body", v.body)
				strings.write_string(b, ",\"buttons\":[")
				for k in 0 ..< v.n {
					if k > 0 {strings.write_byte(b, ',')}
					jstr(b, v.labels[k])
				}
				fmt.sbprintf(b, "],\"default\":%d,\"focus\":%d,\"esc\":\"%v\",\"queued\":%d,\"gen\":%d}}", v.focus, app.question.focus, v.esc, len(app.question.queue), q.gen)
			} else {
				strings.write_string(b, "null")
			}
			fmt.sbprintf(b, ",\"questions\":{{\"asked\":%d,\"answered\":%d,\"last\":\"%v\",\"last_answer\":\"%v\"}}", app.question.asked, app.question.answered, app.question.last_kind, app.question.last_answer)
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
			// The sheet itself: open, which page, the keyboard's
			// control and the body's scroll.
			st := &app.sheet
			fmt.sbprintf(b, ",\"sheet\":{{\"open\":%v,\"section\":\"%v\",\"font\":%v,\"focus\":\"%v\",\"kbd\":%v,\"scroll\":%.0f,\"select_open\":%v}}", st.open, st.section, st.font, st.focus, st.kbd, st.scroll, sheet_menu_open(app))
		}

		if .Jobs in secs {
			fmt.sbprintf(b, ",\"jobs\":{{\"session_dirty\":%v,\"update_running\":%v", f.session_dirty, update_running(&app.update))
			// A screen reader (platform/uia.odin): did one ask, what does it hold, and which
			// part was it told to have the keyboard. Windows passes that event on only for the
			// window in front, so a hidden one shows it here.
			on, live, calls, focused, fkey, longest := plat.uia_counts()
			fmt.sbprintf(b, ",\"reader\":{{\"on\":%v,\"live\":%d,\"calls\":%d,\"focus_events\":%d,\"focus\":\"%v\",\"longest_ms\":%.1f", on, live, calls, focused, fkey.kind, time.duration_milliseconds(longest))
			// Who has the keyboard, told apart from the ring that a person sees (focus.odin).
			name, or := a11y_focus_name(rc)
			jkv_s(b, "place", name)
			jkv_s(b, "place_or", or)
			jkv_s(b, "told", a11y_name_of(fkey))
			// The kinds of things that a control can act on, for the test that has a row for each.
			strings.write_string(b, ",\"things\":[")
			for t in Thing {
				if t != Thing(0) {strings.write_byte(b, ',')}
				jstr(b, fmt.tprintf("%v", t))
			}
			strings.write_byte(b, ']')
			if r, _, _, _, ok, _ := focus_ring(app, doc, rc.text, rc.window, f32(rc.window.width), f32(rc.window.height), true); ok {fmt.sbprintf(b, ",\"ring\":[%v,%v,%v,%v]", r.x, r.y, r.w, r.h)}
			strings.write_byte(b, '}')
			if doc != nil {
				fmt.sbprintf(b, ",\"index_done\":%v,\"index_progress\":%v,\"lex_index_done\":%v,\"search_running\":%v", doc_index_done(doc), doc_index_progress(doc), lex_index_done(doc), search_running(doc))
			}
			strings.write_byte(b, '}')
		}

		// The filter view's own state: the list, its caret and
		// selection, and the Ctrl+L return. Every value is the product's -- the
		// row model, filter_sel_range, filter_sel_text, filter_status_pos -- so a
		// driven run asserts the selection directly instead of through the
		// clipboard.
		if .Filter in secs && doc != nil && doc.kind == .Text {
			fs := &doc.fsel
			fmt.sbprintf(b, ",\"filter\":{{\"owns\":%v,\"list_has_keys\":%v,\"rows\":%d,\"top_ri\":%d,\"top_off\":%d,\"gen\":%d", filter_list_owns(doc), find_list_has_keys(doc), filter_row_count(doc), doc.filter_top, doc.filter_top_off, doc.filter_gen)
			jkv_s(b, "banner", filter_banner_text(doc) if doc.filter && doc.find.active else "")
			jkv_s(b, "empty", filter_empty_text(doc))
			strings.write_string(b, ",\"hidden\":[")
			for text, i in doc.find.hide.texts {
				if i > 0 {strings.write_byte(b, ',')}
				jstr(b, text)
			}
			fmt.sbprintf(b, "],\"hide_row\":%v", doc.find.hide.row)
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
			// Context lines: the switch, and the kinds of the rows
			// from the top down, one screenful -- what a driven run needs to see
			// dim rows and gaps without reading pixels.
			fmt.sbprintf(b, ",\"context\":%v,\"top_rows\":[", doc.find.show_context)
			for k in 0 ..< max(1, doc.view_rows) {
				r, rok := filter_row_at(doc, doc.filter_top + k)
				if !rok {break}
				if k > 0 {strings.write_byte(b, ',')}
				kind := "match" if r.kind == .Match else ("context" if r.kind == .Context else ("gap" if r.gap == .Hidden else "unread"))
				fmt.sbprintf(b, "{{\"kind\":\"%s\",\"line\":%d,\"hidden\":%d}}", kind, r.line_no, r.hidden)
			}
			strings.write_byte(b, ']')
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
			if doc.find.all.on { // the list of all tabs
				h, a := &doc.find.all, &app.all
				fmt.sbprintf(b, ",\"all\":{{\"rows\":%d,\"top\":%d,\"fit\":%d,\"lines\":%d,\"tabs\":%d,\"matches\":%d,\"final\":%v,\"take\":%d,\"take_tabs\":%d,\"stays\":%d", h.rows, a.top_i, a.fit, h.lines, h.tabs, h.matches, h.final, h.take, h.take_tabs, h.stays)
				label, ready := all_replace_label(doc)
				jkv_s(b, "button", label)
				segs, _ := all_segs(app, doc)
				i, on := all_at_row(app, doc, segs)
				strings.write_string(b, ",\"out\":[") // the tabs that are left out as a whole
				first := true
				for d in app.docs {
					if d == nil {continue}
					if o := all_out(app, doc, d); o == nil || !o.all || len(o.lines) > 0 {continue}
					fmt.sbprintf(b, "%s%d", "" if first else ",", d.gen)
					first = false
				}
				strings.write_string(b, "]")
				fmt.sbprintf(b, ",\"ready\":%v,\"at\":%d,\"at_line\":%d,\"at_head\":%v,\"at_tab\":%d,\"at_m\":%d}}", ready, i if on else -1, a.at.no, a.at.head, a.at.gen, a.at.m)
			}
			r := &doc.filter_return
			fmt.sbprintf(b, ",\"return\":{{\"valid\":%v,\"pending\":%v,\"top_line\":%d}}}}", r.valid, r.pending, r.top_line)
		}
	}
}
