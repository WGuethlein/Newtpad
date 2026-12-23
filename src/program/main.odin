// Layer: program — wires the layers together and owns the frame loop. The main
// thread builds UI and handles input only: drain events, update the document,
// draw the viewport, present. Headless argv test modes live in test_modes.odin.
package main

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:time"
import base "src:base"
import plat "src:platform"
import rd "src:renderer"
import ui "src:ui"

// The command line, resolved: which file to open, whether this is a torn-off
// window, and where to put it.
//
// Its own procedure so it can be tested -- `main` cannot be, and this is parsing
// with a real edge in it (a `--detach` with too few arguments must not consume
// the switch as a filename and try to open a file called "--detach").
//
// Every number falls back rather than refusing the launch: these four are a
// window's position and size, and a torn-off tab arriving at the default place is
// a far better outcome than one that does not arrive.
parse_args :: proc(args: []string) -> (path: string, detach: bool, x, y, w, h: i32) {
	x, y = plat.WINDOW_POS_DEFAULT, plat.WINDOW_POS_DEFAULT
	w, h = 1280, 720
	if len(args) <= 1 {return}
	if args[1] == "--detach" {
		// Too few arguments is NOT a fallback to "open a file named --detach": a
		// malformed detach is a bug in the spawner, and opening the switch as a
		// path would put a file-not-found box on screen instead of saying so.
		if len(args) < 7 {return "", false, x, y, w, h}
		return args[6], true, arg_i32(args[2], x), arg_i32(args[3], y), arg_i32(args[4], w), arg_i32(args[5], h)
	}
	return args[1], false, x, y, w, h
}

// Claim the single-instance mutex -- unless this is a torn-off window (08-05).
//
// The ORDER is the fix. `instance_claim() && !detach` claimed first, so every
// torn-off window also opened the named mutex and held it for its whole life; a
// named mutex lives while any handle does, so once the main window closed every
// new launch saw ERROR_ALREADY_EXISTS, handed its file to a torn-off window, and
// the main session could not be reached until every torn-off window was closed.
// A detached window never touches the mutex now, so it dies with the primary.
// Its own proc so `instancetest` runs the very expression main runs.
instance_startup_claim :: proc(detach: bool) -> bool {
	return !detach && plat.instance_claim()
}

// Is a blinking caret on screen right now?
//
// ONE predicate, asked by the frame loop's sleep AND by the draw, because a sleep
// that does not wake for a blink the draw performs gives a caret that changes
// phase only when something else happens to wake the app -- and the reverse gives
// a process that wakes twice a second to draw a caret that never moves. The two
// have to agree, so they ask the same question.
//
// A document with no caret (the grid, a full Preview) is the common case that
// keeps this cheap: doc_takes_caret is the same test the draw uses to decide
// whether to place one at all.
@(private = "file")
caret_blinking :: proc(app: ^App, win: ^plat.Window) -> bool {
	if app == nil || !app.settings.caret_blink {return false}
	if win != nil && !win.active {return false} // inactive: solid, and no timer
	d := app_active(app)
	// doc_read_only_view is the existing producer of "this view draws no caret" --
	// its own comment says so in as many words -- so the blink asks it rather than
	// restating which views have one.
	// A field of Find has the keyboard: its caret does not blink, and the text has none.
	return d != nil && !doc_read_only_view(d) && !find_field_has_keys(d) && !focus_in_chrome(app)
}

// One integer from the command line, or `fallback` when it is not one.
//
// Falls back rather than refusing the whole launch: these four numbers are only a
// window's position and size, and a torn-off tab arriving at the default place is
// a far better outcome than a torn-off tab that does not arrive.
@(private = "file")
arg_i32 :: proc(s: string, fallback: i32) -> i32 {
	n, ok := strconv.parse_int(s)
	if !ok {return fallback}
	return i32(n)
}

// Drain a batch of paths handed over by another instance or dropped onto the
// window: open each as a tab (app_open_path activates an existing tab if the
// file is already open, so re-opening one just focuses it), leave out what
// is no file, and focus the FIRST successfully opened tab rather
// than the last — the natural read order for a multi-file Explorer drop.
// Exported as its own proc (not inlined in the frame loop) so droptest drives
// the exact code the frame loop runs, rather than a parallel copy of it.
app_consume_open_requests :: proc(a: ^App, paths: []string) {
	first := -1
	for p in paths {
		// What does not open, a folder too, is said at the end of the frame, all of it in
		// one card (open_fails_say).
		if app_open_path(a, p) && first < 0 {first = a.active}
	}
	if first >= 0 {app_activate(a, first)} // focus the first, not the last
}

@(optimization_mode = "favor_size")
main :: proc() {
	// TEMPORARY (see perf.odin): NEWTPAD_PERF names a file to write the
	// startup/shutdown timeline to. First defer, so LIFO runs it last -- after
	// every teardown proc below.
	//
	// The shutdown marks below are registered as `defer` IMMEDIATELY AFTER the
	// teardown defer they bound, because defers run LIFO: a mark registered
	// after X runs just BEFORE X, so it timestamps the moment X's predecessor
	// finished. Each such mark is therefore named for the phase that has just
	// ENDED, not the one about to start.
	//
	// THE HARD EXIT, registered before every other defer so it runs after all of
	// them -- after diag_shutdown, after perf_dump. The GUI run does not return
	// from main: it ends the process itself (plat.process_exit_hard), which skips
	// the C runtime's exit and every DLL detach ON PURPOSE. That phase hung for 21
	// hours on the owner's machine after a clean close, and the hidden process
	// then took every later launch's hand-over. Nothing there is
	// needed: the session is saved and the log is closed by now. `gui_run` is set
	// after diag_init, so --version and the headless modes still return normally.
	gui_run := false
	gui_exit_code := 0 // 0 but for a start with no graphics (STARTUP_GFX_EXIT)
	defer if gui_run {plat.process_exit_hard(u32(gui_exit_code))}
	perf_init()
	defer perf_dump()

	// The command line in UTF-8, before anything reads it: `os.args` is the C
	// runtime's ANSI argv, where a path like `тест.txt` arrives as `????.txt`
	// (platform/args.odin). Everything below -- the hand-over, the driver, the
	// test modes -- reads os.args, so this one assignment covers them all.
	os.args = plat.command_line_args()

	if len(os.args) > 1 && (os.args[1] == "--version" || os.args[1] == "-v" || os.args[1] == "version") {
		fmt.println("Newtpad", NEWTPAD_VERSION) // console builds only; the GUI shows it in Settings
		return
	}

	// `newtpad.exe --uninstall`: Settings > Apps runs it (install.odin). Before the
	// test modes and the instance claim: it opens no window and claims nothing, and
	// it refuses unless this exe IS the installed one.
	if len(os.args) == 2 && os.args[1] == INSTALL_UNINSTALL_ARG {
		os.exit(uninstall_main())
	}
	// `newtpad.exe --install`: install.ps1 runs it (one installer). No window,
	// no question: the exit code is the answer (install_cli_main).
	if len(os.args) == 2 && os.args[1] == INSTALL_INSTALL_ARG {
		os.exit(install_cli_main())
	}

	if test_mode_dispatch() {return} // headless argv modes (see test_modes.odin)

	// `newtpad drive ...`, the live driver (drive.odin). A release exe has none, and
	// must not fall through: parse_args would take "drive" as a file and hand it to
	// the owner's running instance.
	if len(os.args) > 1 && os.args[1] == "drive" {
		when NEWTPAD_TESTS {drive_main_args()} else {os.exit(3)}
	}

	// Logging + crash handling, armed before the window so an init-time fault is
	// still caught. The assertion proc is set on this context so it propagates to
	// the whole frame loop (Odin context flows down the call tree).
	diag_init()
	context = diag_context() // the hook propagates down the whole frame loop from here
	defer diag_shutdown()
	gui_run = true // from here every way out of main ends in the hard exit above
	defer perf_mark("exit: keymap_reset done")
	perf_mark("start: diag_init")

	// Open the file given on the command line; with no argument, start empty.
	//
	// `--detach <x> <y> <w> <h> <path>` is the tab tear-off's own launch, and the
	// ONLY thing it changes is that this process does not hand its file to the
	// running instance below. Without it a torn-off tab would be sent straight back
	// to the window it was just dragged out of -- the single-instance hand-off
	// doing exactly its job, at the one moment it is not wanted.
	//
	// Not a general "new window" switch, and deliberately undocumented in --help:
	// a second instance does not own the session store (see `primary` below), so
	// its tabs are outside hot-exit and crash recovery. The tear-off is allowed to
	// produce one only because it refuses to tear off anything unsaved.
	path, detach, dx, dy, dw, dh := parse_args(os.args)
	when NEWTPAD_TESTS {if g_driver.on {dx, dy, dw, dh = g_driver.args.x, g_driver.args.y, g_driver.args.w, g_driver.args.h}}

	// One instance per user: a second launch hands its file to the running window
	// and exits, so only one process owns the session file and backups. If the
	// hand-off fails (owner starting up or shutting down) we run normally rather
	// than lose the file — see the primary check on session save below.
	//
	// A DETACHED WINDOW IS NEVER PRIMARY, stated here rather than left to fall out
	// of the mutex. In practice the process that spawned it still holds the mutex
	// so the claim fails anyway; the `&& !detach` covers the case where it does
	// not -- a parent that died between spawning us and our claim -- where a torn
	// -off tab would otherwise restore the whole previous session into itself and
	// then start writing it back.
	primary := instance_startup_claim(detach)
	// A driven launch that is not the primary of its namespace stops HERE: the
	// hand-off below would SW_RESTORE + SetForegroundWindow the driven window
	// that already owns the namespace. Same-namespace hand-off is T6 work.
	when NEWTPAD_TESTS {if g_driver.on && !primary {drive_refuse_second()}}
	if !primary && !detach && plat.instance_send_open(path) {
		return
	}
	// The store this process writes, before anything reads session_dir() -- the
	// sweep and the restore both do. The main store goes to the primary that also
	// takes its lock; a torn-off window, a second launch whose hand-off failed, and
	// a primary in another Windows session of this account each keep a store of
	// their own (session_take_store), so two live processes never write one.
	main_store, other_session := session_take_store(primary, detach)
	perf_mark("start: instance_claim")

	window := plat.window_create("Newtpad", dw, dh, dx, dy)
	// A driven instance can pin its DPI (`--dpi`): pictures at a scale no monitor
	// here has. Before anything measures; a hidden window gets no WM_DPICHANGED.
	when NEWTPAD_TESTS {if g_driver.on && g_driver.args.dpi > 0 {window.dpi = g_driver.args.dpi}}
	// The window a second launch hands its file to (08-05): torn-off windows share
	// the class, so the class alone cannot name the primary.
	if primary {plat.instance_mark_primary(window)}
	perf_mark("start: window_create")

	// The device (hardware, else the software one), the swap chain and both
	// pipelines. No graphics at all is a message box and exit code 4, never a
	// silent exit (startup_gfx.odin). Before any session is read or written.
	gfx, text, quad_pipe, gfx_fail := startup_graphics(window)
	if gfx_fail.step != .None {
		gui_exit_code = startup_graphics_fail(gfx_fail)
		return
	}
	// The preview's image decoder refuses this thread (markdown_images.odin).
	plat.image_set_main_thread()

	// Clear orphan atomic-write temp files from a prior crash: in this process's
	// own store only. With none, session_dir() is the main store, whose temp files
	// are its owner's, being written now.
	session_sweep_own_tmp(main_store)
	perf_mark("start: session_sweep_tmp")

	// Restore the session FIRST, then open any file from the command line as an
	// extra tab. Opening a file used to skip the restore entirely, and the exit
	// save then deleted every backup the (single-tab) session didn't reference —
	// so launching Newtpad on a file destroyed unsaved scratch buffers. The
	// single-instance hand-off already appends a tab rather than replacing the
	// session, so this also makes both launch paths behave the same.
	app: App
	menu_init(&app.menu) // before any frame: the zero value means "File is open"
	app.settings = settings_load()
	// The preview's column state is a global for the reason UI_SCALE is -- md_metrics
	// is the one place a pass samples the world -- so the saved value has to reach it
	// before any frame builds metrics. Seeded here and written at the one click site;
	// there is no third assignment, which is what keeps a global honest.
	g_md_column = app.settings.md_column
	perf_mark("start: settings_load")
	// The user keymap overlay, before any frame can resolve a key. A missing or
	// unreadable keys.txt leaves the defaults in force (keymap.odin).
	keymap_load()
	defer keymap_reset()
	defer perf_mark("exit: rules_reset done")
	// The color rules, before any frame can draw a row. A missing or unreadable
	// rules.txt leaves no rules active (rules.odin).
	rules_load()
	defer rules_reset()
	// Language definitions, before any document resolves its type (langs.odin).
	langs_startup(&app)
	defer langs_destroy()
	defer perf_mark("exit: app_destroy done")
	perf_mark("start: keymap+rules_load")
	// Restore, adopt dead torn-off windows, rescue the backups no tab took, and
	// reopen the Recovered folder (session_start_restore says why each, in this
	// order). Only the main store's owner: any other store is a window's own. Note the
	// sweep guard below still protects the backups when restore is off: they
	// belong to tabs we chose not to adopt, so turning restore off hides the old
	// session rather than destroying it.
	start: Start_Restore
	if main_store {start = session_start_restore(&app, app.settings.restore_session)}
	// Newtpad is also open in another Windows session of this account (D8). This
	// window adopts the stores of windows that are gone (its own earlier one, after
	// a close or a crash), as the main store's owner does: unsaved work, whatever
	// the Restore setting says.
	if other_session {
		crash: Emerg_Adopt
		// Counted in `start`: an adopted tab is in memory only (its old store is
		// gone), so the first autosave must not wait for input (session_dirty).
		start.adopted = session_adopt_orphans(&app, &crash)
		note := OTHER_COMPUTER_NOTE if session_other_computer else OTHER_SESSION_NOTE
		// This window does not reopen the shared Recovered folder (emergency_note
		// says why): a text sent there is named, with the way to it.
		if cn := emergency_note(crash, false); cn != "" {note = fmt.tprintf("%s %s", cn, note)}
		if crash.outcome == .Stale {
			notice_post(&app, note, .Info, .Other_Session, {{"Open folder", .Open_Recovered_Folder, ""}})
		} else {
			notice_post(&app, note, .Info, .Other_Session)
		}
	}
	had_session, restored := start.had_session, start.restored
	perf_mark("start: session_restore")
	// A session we couldn't load still owns its backups; don't sweep them.
	session_can_sweep := !had_session || restored
	// The crash handler saves the user's work (the crash journal of this
	// process's store); give it the App and the same sweep policy the exit save
	// uses. A window store is backed up like the main one: the unsaved work that
	// was just dragged into a torn-off window, or typed into a second session's.
	// Every process owns a store now (session_take_store); `main_store` says
	// which kind.
	owns_store := main_store || session_owns_window_store()
	// No store could be locked (session_use_window_store): nothing backs this
	// window's tabs up, so it says so rather than lose them at the close.
	if !owns_store {notice_error(&app, NO_STORE_NOTE, .No_Store)}
	diag_bind_app(&app, owns_store, session_can_sweep)
	// A torn-off tab is in memory only: handover_read has deleted the file it
	// came in. Its first backup is written on the first frame, not ~2 s later.
	handed_over := false
	if detach {
		// A torn-off tab: the whole document arrived in a file, because it may be
		// dirty or untitled and a path alone could not carry it. `path` is the
		// HANDOVER's path here, not the document's -- the document's own path is
		// inside it, and is empty for an untitled buffer.
		//
		// Failure is silent on purpose. There is nothing useful to say: the tab is
		// already gone from the window that sent it, and an error box on an empty
		// new window would be the first thing the user saw. It cannot happen
		// without the sending process having written the file and the spawn having
		// succeeded, so it is a disk fault, not a state a user reaches.
		if h, hok := handover_read(path); hok {
			// One construction, shared with savechangedtest (doc_from_handover says
			// what a clean, a dirty and a vanished tab each become).
			d := new(Document)
			doc_from_handover(d, &h)
			L := d.pt.length
			d.cursor, d.anchor, d.top = clamp(h.cursor, 0, L), clamp(h.cursor, 0, L), clamp(h.top, 0, L)
			app_apply_view_defaults(&app, d)
			app_activate(&app, app_add(&app, d))
			handed_over = true
		}
	} else if path != "" {
		// Absolute before anything keeps it, as the hand-over to a running window
		// does: the session records the tab's path, and the next start runs in
		// another folder, where a relative one is no file, or another one.
		if !app_open_path(&app, plat.path_absolute(path)) {
			fmt.eprintfln("Newtpad: could not open %q", path)
		}
	}
	when NEWTPAD_TESTS {if g_driver.on {app_consume_open_requests(&app, g_driver.args.files[:])}}
	if app_live_count(&app) == 0 {
		app_new_scratch(&app) // never fail to a closed window
	}
	defer app_destroy(&app)
	// The HTML reader's download workers: told to stop and joined (bounded) before
	// the tabs go. Inside the teardown watchdog; a worker still blocked in WinHTTP
	// is ended by the hard exit at the top of main.
	defer html_net_stop()
	defer perf_mark("exit: watcher_stop done")
	perf_mark("start: cmdline open + scratch")

	// Load the saved theme choice. The zero-initialized Theme is transparent
	// black, making every themed surface invisible without this assignment --
	// theme_resolve always returns a fully-populated theme, falling back to
	// theme_dark() for "Dark", an empty/corrupt settings.txt, or any name
	// settings_load already rejected as unrecognized (see its "theme_name"
	// case), so this can never leave g_theme at the zero value.
	//
	// Follow Windows reads Windows' app mode once, here, and again
	// only when WM_SETTINGCHANGE names "ImmersiveColorSet" (the loop below). A
	// driven instance never reads it: the driver says what it is.
	system_theme_live := true
	when NEWTPAD_TESTS {if g_driver.on {system_theme_live, g_system_light = false, g_driver.args.system_light}}
	if system_theme_live {g_system_light = plat.system_apps_use_light()}
	// High contrast likewise: read here and on a setting or system
	// color change; a driven instance gets it from `--high-contrast` only.
	if system_theme_live {g_high_contrast, g_hc_colors = plat.system_high_contrast()}
	if system_theme_live {g_motion = plat.system_client_animation()} // tooltip.odin: the 50 ms fade
	when NEWTPAD_TESTS {if g_driver.on && g_driver.args.high_contrast {g_high_contrast, g_hc_colors = true, HC_NIGHT_SKY}}
	g_theme = theme_resolve(app.settings.theme_name)
	// The DWM frame (border, snap preview, system menu) follows the theme's base.
	dark_frame := !theme_is_light(&g_theme)
	plat.window_set_dark_frame(window, dark_frame)

	// The renderer is reusable so the WM_SIZE handler can repaint live during a
	// window resize (the OS runs a modal loop that otherwise freezes this one).
	rc := Render_Ctx{&gfx, &text, &quad_pipe, &app, window, 0, 0, 0, true}
	active_render_ctx = &rc
	BASE_PX = f32(clamp(app.settings.font_size, FONT_SIZE_MIN, FONT_SIZE_MAX))
	// Before the first frame: text_load_faces left the platform default (4) in
	// place, and nothing else reads the saved value on this path -- settings_apply
	// only runs when a setting is CHANGED.
	plat.text_set_tab_width(&text, app.settings.tab_width)
	// Apply the saved font before the first frame. A family that is no longer
	// installed leaves the default in place rather than failing to start.
	if app.settings.font_family != "" && app.settings.font_family != "Consolas" {
		plat.text_load_family(&text, app.settings.font_family, app.settings.font_style)
	} else if app.settings.font_style != .Regular {
		plat.text_load_family(&text, "Consolas", app.settings.font_style)
	}
	// The chrome's family is not read from settings any more (the UI design, the design:
	// the Interface font setting is removed). text_load_faces loaded Segoe UI
	// Variable Text, or its fallback, and `ui_font_family` is ignored on load.
	// The preview's body face. Same shape and same failure rule as the two
	// above, and needed here for the same reason the comment at tab_width gives:
	// text_load_faces ran back at text_init, BEFORE settings were read, so the
	// saved preference has never been seen. settings_apply_preview_font only runs
	// when the row is changed. An empty preference, or a family that is no longer
	// installed, leaves text_load_body_face's curated order in place.
	if app.settings.preview_font != "" {
		text.body_pref = app.settings.preview_font
		plat.text_load_body_face(&text)
	}
	metrics_recompute(&rc)
	perf_mark("start: theme+fonts+metrics")
	window.on_resize = on_resize
	window.resize_user = &rc
	// Both callbacks take rc: a DPI change has to update the layout metrics and
	// re-rasterize glyphs BEFORE the window resizes, because that resize sends a
	// nested WM_SIZE which repaints through on_resize.
	window.on_dpi = on_dpi
	window.dpi_user = &rc
	end_session := End_Session_Ctx{app = &app, owns = owns_store, can_sweep = session_can_sweep}
	window.on_end_session = on_end_session
	window.end_session_user = &end_session
	// (metrics_recompute above already set window.titlebar_h, which the NC
	// hit-test needs valid before the first render.)

	// Watch open files for external changes (see watch.odin).
	watcher: Watcher
	watcher_start(&watcher)
	defer watcher_stop(&watcher)
	defer perf_mark("exit: defers begin")
	perf_mark("start: watcher_start")
	disk_changes: [dynamic]Watch_Entry
	defer delete(disk_changes)

	// Debounced session autosave: save ~2s after input settles (crash safety).
	// Dirty from the start when tabs came back that only memory holds: reopened
	// Recovered texts (their file goes once their backup is written) and adopted
	// torn-off tabs (their old store is already gone).
	session_dirty := start.opened > 0 || start.adopted > 0 || handed_over
	save_now := handed_over // the first pass runs at once, whatever the input
	last_input := app_now()
	// The forced snapshot while typing never settles (see the autosave below).
	dirty_tracked := false
	dirty_since := app_now()
	last_snapshot_s := 0.0
	// When the autosave runs only for a retry, or not at all (autosave_due).
	sched: Autosave_Sched
	scrollbar_drag := false
	hscrollbar_drag := false
	md_preview_drag := false
	divider_drag := false // dragging the Markdown Split divider (md_divider_rect)
	// Dragging a table column's header edge. -1 when idle. The
	// grab is the pointer's offset from the edge at the press, so the edge does
	// not jump to the cursor on the first frame of the drag -- the same thing
	// hscroll_grab does for the horizontal thumb.
	table_resize_col := -1
	table_resize_grab := f32(0)
	sel_dragging := false // a text-selection drag has begun (pointer moved since press)
	press_x, press_y: i32 // client pos of the press that may become a drag
	// Column-select drag (Alt+drag). Four inline latches until the
	// whole-branch review's LOW 7 folded them into one struct next to the two
	// procedures that consume them -- see Block_Drag (block.odin) for what
	// each field latches and why. Behavior is unchanged; this is the same
	// three assignments at the press and the same one call per drag frame.
	block_drag: Block_Drag

	// The window is created hidden (platform/window.odin) and shown after the
	// first present, so the user never sees the empty frame. Two consequences
	// the loop below has to honor, and the first one is not obvious:
	//
	//  1. A HIDDEN window is sent no WM_PAINT, and nothing else is queued at
	//     this point either -- so the idle wait at the top of the loop would
	//     block for its full timeout before the first frame was ever drawn,
	//     turning a 220 ms startup into a 1220 ms one. The first iteration
	//     therefore skips the wait entirely.
	//  2. The show has to happen after render_frame's present, not before it,
	//     or the flash is exactly back.
	first_frame := true
	// A device recovered this frame (device_recover): draw the next one without
	// waiting for input. gfx_losses bounds how often (gfx_loss_decide).
	redraw_now := false
	gfx_losses: Gfx_Losses

	// The updater and the installer at start, the primary only: the old exe a previous update left, one quiet
	// check a day, and the offer to install when this copy is not the installed
	// one. Both of the last two are no-ops in a test build.
	// The license key and the first run (license.odin), every window's process:
	// About and the reminder read it.
	license_start(&app)
	if primary {
		update_cleanup()
		update_start_auto(&app)
		install_offer_at_start(&app)
	}

	for {
		// THE ONE PLACE A CLOSE ENDS THE LOOP, at its top and not after the pump: a
		// close can also arrive inside the frame (a sign-out while a file dialog is
		// open), and what the frame typed after it must be judged too. The gate says
		// whether the window may go; when it asked instead, the question is drawn now.
		asked := false
		if window.should_close {
			if !window_close_request(&app, window, owns_store, session_can_sweep) {break}
			asked = true
		}
		// Sleep when idle instead of spinning at vsync (which pinned a core the whole
		// time the app was open). Keep spinning only for the one thing that needs a
		// frame with no incoming message: a held drag auto-scrolling past an edge.
		// Otherwise block on the message queue — waking instantly on any input — with
		// a short timeout while a worker is publishing (so indexing/search/autosave
		// still tick), and a long one when there is nothing to poll (so a file changed
		// on disk still surfaces within the watcher's own ~1 s cadence).
		drive_busy := false // a driven command in flight spins like a held drag
		when NEWTPAD_TESTS {drive_busy = drive_wants_frame(&g_driver)}
		if !first_frame && !redraw_now && !asked && !(window.mouse_down || app.tab_drag) && !drive_busy {
			d0 := app_active(&app)
			// update_running is in here so a finished check is picked up within
			// 200 ms rather than sitting until the next keypress -- the app is
			// idle by definition while the user waits for the answer.
			// A session kept dirty only to retry a failed backup does not poll: the
			// 1 s wait still reaches the retry, and 5 wakes a second for the length
			// of a full disk would be a cost of its own.
			polling := (session_dirty && sched.txt_hold == {}) || !doc_index_done(d0) || lex_index_pending(d0) || !find_settled(d0) || find_all_running(&app) || scrollbar_drag || hscrollbar_drag || app.menu.scroll_drag || update_running(&app.update) || md_images_pending()
			idle := 200 if polling else 1000
			// A search that is really running publishes in milliseconds, and until its
			// matches are merged the field says "Searching…" and an edited text shows no
			// marks. (find_settled is over when the last match is merged, so this ends.)
			if !find_settled(d0) {idle = min(idle, 33)}
			// The caret blink is the ONE timer in this app, so it
			// shortens this sleep to the next phase change and to nothing else --
			// wake, flip the caret, sleep again. Only while a caret is actually
			// drawn: the grid and a full Preview have none, an inactive window
			// draws a solid one, and the setting turns it off. Each of those means
			// this wait is exactly what it was before the blink existed.
			if caret_blinking(&app, window) {
				idle = caret_blink_wait_ms(time.duration_milliseconds(app_since(last_input)), true, idle)
			}
			// A submenu waiting on the pointer's 120 ms rest: a resting pointer sends
			// no messages, so wake for it.
			if ms, ok := menu_sub_wait_ms(&app); ok {idle = min(idle, ms)}
			// The footer's 1 s linger after the pointer leaves.
			if ms, ok := footer_wait_ms(&app); ok {idle = min(idle, ms)}
			// A tooltip due after the pointer's 500 ms rest.
			if ms, ok := tooltip_wait_ms(&app); ok {idle = min(idle, ms)}
			// The HTML reader's job, its debounce, its downloads and its typing
			// throttle: no message arrives when any of them ends.
			if ms, ok := html_view_wait_ms(d0, app_now()); ok {idle = min(idle, ms)}
			plat.window_wait_message(window, u32(max(1, idle)))
		} else {
			// gfxlosttest: the wait was skipped for the recovery and nothing else.
			when NEWTPAD_TESTS {if redraw_now && !first_frame && !asked && !(window.mouse_down || app.tab_drag) && !drive_busy {g_test_recover_redraws += 1}}
		}
		redraw_now = false
		plat.window_pump_events(window)
		// Decoded preview images become textures here, once per frame, before any draw.
		md_images_merge(&gfx)
		// Trusted servers: the safe list, the zone answers, the network image
		// watchdog; pictures and links that depended on a server's answer refresh.
		trust_frame(&app, window)
		when NEWTPAD_TESTS {if g_driver.on {drive_frame_begin(&g_driver, window, &app, &text)}}

		// Re-read the layout metrics every frame: a DPI change rewrites them via
		// on_dpi, and the whole frame -- hit-testing included -- must use the new
		// values, not ones captured before the loop.
		px, char_w, line_h := rc.px, rc.char_w, rc.line_h
		// An open menu was laid out at the old scale and anchored in the old
		// pixel space: close it rather than rescale an anchor that no longer
		// names the point that was clicked.
		if window.dpi_changed {menu_close(&app)}
		window.dpi_changed = false
		// Windows switched between light and dark apps: re-read it, and re-theme
		// at once if the theme follows it (no restart, no animation -- spec 1.6).
		theme_follow_system(&app, window, system_theme_live)
		theme_contrast_sync(&app, window, system_theme_live)
		// Whatever changed the theme this frame (the line above, the Settings row,
		// a theme file saved), the DWM frame follows its base.
		theme_frame_sync(window, &dark_frame)

		// Read before anything drains the queues: a key, a press or the wheel
		// hides the tooltip (tooltip_update, below).
		tip_input := window.char_count > 0 || window.key_count > 0 || window.mouse_pressed || window.mouse_middle_pressed || window.mouse_right_pressed || window.scroll_delta != 0
		if window.char_count > 0 || window.key_count > 0 || window.mouse_pressed || window.mouse_middle_pressed || window.mouse_right_pressed {
			session_dirty = true
			last_input = app_now()
		}

		// Files handed over by other launches (Explorer double-click) or dropped
		// onto the window (WM_DROPFILES; see platform/window.odin) share this one
		// queue. app_consume_open_requests is also called directly by droptest —
		// same code path, not a parallel copy — so that mode actually exercises
		// what the frame loop runs.
		//
		// NOT while a question shows: the open waits in the
		// window's queue until the last question is answered, as it waited in the
		// message box's modal loop -- a tab must not open, and take the active slot,
		// under a dialog about another one.
		if window.open_count > 0 && !question_active(&app) {
			reqs: [plat.OPEN_QUEUE]string
			app_consume_open_requests(&app, reqs[:plat.window_open_requests(window, reqs[:])])
			plat.window_clear_open_requests(window)
			session_dirty = true
		}

		if window.resized {
			plat.gfx_resize(&gfx, window.width, window.height)
			window.resized = false
		}
		doc := app_active(&app)
		// The row budgets and the per-document updates (top inset, gutter,
		// view_cols, the h_scroll clamp) -- see frame_doc_resync. Re-run after
		// every phase below that can change the active document, so the rest of
		// the frame never hit-tests the new tab with the old tab's numbers.
		fdoc: Frame_Doc
		rows, drawn, trows, srows := frame_doc_resync(&fdoc, &app, &text, window, doc, line_h, px, char_w)
		// Unconditionally, and here, while mouse_pressed is still the platform's
		// own: see frame_sel_settle.
		frame_sel_settle(window, doc)
		// Re-center on the caret only when it actually moves on THIS tab — never
		// after a wheel/page scroll (which leaves the caret put) or a tab switch.
		active_before := app.active
		cursor_before := doc.cursor
		fcaret_before := doc.fsel.caret // the filter caret's twin of cursor_before

		// (An error used to be dismissed here by the next keystroke, because it held
		// the whole status bar. It is a card since Hearth batch 7 and, per spec, stays until it is closed or acted on: it covers nothing you type.)
		//
		// THE QUESTION DIALOG IS MODAL (Hearth batch 7, question.odin): while one
		// shows it takes every key, character and press this frame collected, and
		// zeroes them, so nothing below dispatches a command, types, or clicks
		// behind the scrim. Workers, the watcher and the autosave below still run.
		question_take_input(&app, window, &text)
		// THE SETTINGS SHEET IS MODAL TOO (Hearth batch 8, settings_sheet.odin), and
		// below the question: it takes what the question left (nothing, while one
		// shows). A button that opens a tab (Edit…) comes back as a command, run
		// here through frame_command like every other dispatch in this loop.
		if scmd := sheet_take_input(&app, window, &text); scmd != .None {
			doc = frame_command(scmd, {}, &app, window, &text, srows)
			rows, drawn, trows, srows = frame_doc_resync(&fdoc, &app, &text, window, doc, line_h, px, char_w)
		}
		// Drain input once per frame: typed characters route to the find field or
		// the document; key chords resolve to a command in the active context.
		for i in 0 ..< window.char_count {
			// A question queued by an earlier key this frame owns the rest of them.
			if question_active(&app) {
				question_char(&app, window.chars[i], false, (window.char_repeat >> u64(i)) & 1 != 0)
				continue
			}
			// A FILTER DROPDOWN TAKES TYPING FIRST. *"there should also be a search
			// bar of sorts in this menu of the column choices... it's annoying to
			// scroll to find the one you need"*. It is checked
			// ahead of every other consumer because the dropdown is on top of all of
			// them and, unlike a bar menu, it has a field to type into.
			if menu_filter_query_rune(&app, window.chars[i]) {
				continue
			}
			// ...and any other CONTEXT menu swallows typing. It is on top of the
			// document, and a character typed at a menu must not edit the text (or
			// the find query) behind it -- which is what this loop did before.
			if app.menu.ctx {
				menu_type_ahead(&app, window.chars[i])
				continue
			}
			// ...and so does an open bar menu: a letter moves its keyboard row to the
			// next row starting with it instead of typing behind it.
			if menu_type_ahead(&app, window.chars[i]) {
				continue
			}
			if app.palette.active {
				palette_input_rune(&app, window.chars[i])
			} else if app.footer.focus || focus_chrome(&app, doc) {
				// The footer, the title row or the band has the keyboard (F6): none
				// is a field, and a character typed at it must not edit the text
				// behind it. Space opens the focused control, as Enter does (the design;
				// VK_SPACE has no Key, so it arrives here and not as a chord).
				if window.chars[i] == ' ' {
					doc = frame_command(.Footer_Activate if app.footer.focus else .Region_Activate, {}, &app, window, &text, srows)
				}
			} else if doc.find.active && !find_text_has_keys(doc) {
				find_input_rune(doc, window.chars[i])
			} else if doc_read_only_view(doc) {
				// A rendered view, not an editable one. Table view is read-only
				// text; typing only does something once a cell is being edited
				// (click a cell to start), and then it feeds the in-cell field, not
				// the underlying document. Markdown Preview has no field at all --
				// markdown_draw replaces the text pass, so there is not even a caret
				// on screen -- so every character is swallowed.
				//
				// Preview reached this loop unguarded until 2026-07-28: `doc.table`
				// was open-coded here, so typing in the rendered view ran
				// editor_input_rune and edited the file blind, with nothing drawn to
				// show where. The owner, live use. The keys that edit without producing a
				// character (Backspace, Enter, Paste, Undo) come through
				// command_dispatch and are stopped by the guard there.
				if doc.table && doc.table_editing {table_edit_rune(doc, window.chars[i])}
			} else {
				// Typing goes to the DOCUMENT, so the rail no longer holds focus.
				app.kbd_tab_focus = false
				// Not doc_insert_rune directly: with a column rectangle live
				// one keystroke is an edit on every row it spans.
				editor_input_rune(&app, doc, &text, window.chars[i])
			}
		}
		window.char_count = 0

		// Losing activation closes transient UI — otherwise Alt+Tab leaves a
		// dropdown drawn and the app in menu mode over another window.
		if window.focus_lost {
			window.focus_lost = false
			menu_close(&app)
		}
		// A bare Alt tap toggles menu-bar keyboard mode (no dropdown), matching
		// Windows. Alt+<key> sets alt_used in the platform layer, so Alt+Z never
		// reaches here.
		if window.alt_tapped {
			window.alt_tapped = false
			if menu_is_active(&app) {
				menu_close(&app)
			} else {
				app.menu.mode = true
			}
		}
		// Every hit-test below this point reads CHROME_TOP, and the menu row's
		// setting can have changed since the last frame. Apply before them.
		menu_bar_apply(&app, f32(window.width))
		// Alt+<char> mnemonics, matched on the layout-translated character.
		// Explicit Alt bindings (Alt+Z) already consumed their press via the key
		// path, so this only sees letters no binding claimed -- Shift+Alt ones
		// included (Shift+Alt+F is Format Document, not the File menu).
		for i in 0 ..< window.sys_char_count {
			r := window.sys_chars[i]
			if alt_char_claimed(char_key(r), window.key_events[:window.key_count]) {continue} // an explicit binding owns it
			for m, mi in menus {
				if lower_rune(r) == m.mnemonic {
					menu_open_at(&app, mi)
					break
				}
			}
		}
		window.sys_char_count = 0

		for i in 0 ..< window.key_count {
			ev := window.key_events[i]
			// The cell-edit intercept, the context priority, resolve_key and both
			// menu_close rules all live in key_route (commands.odin) as of
			// 2026-08-05 -- see the comment there for why they moved. The short
			// version: none of it could be reached from a headless mode while it sat
			// inline here, and an earlier change's stuck Alt reveal was a bug in exactly that
			// wiring. This loop now decides only whether to dispatch.
			//
			// PER ITERATION, and that is a use-after-free fix, not tidiness. `doc` is
			// captured once per frame and was re-read only AFTER this loop, while
			// command_dispatch derives its own (`doc := app_active(app)`) and never
			// touches this one -- so key_route was the single consumer of a pointer a
			// command run one keystroke earlier may have freed. Ctrl+W reaches
			// app_close, which does `free(a.docs[slot])`; the next event in the SAME
			// frame then hit `doc.table` on that box, and if the freed bytes read true
			// with an unmodified key, table_edit_commit WROTE through it. Two events in
			// one frame is ordinary -- holding Ctrl+W on auto-repeat is enough.
			// Pre-existing and unchanged by the extraction; found by the review of it,
			// because moving the deref into one named proc is what made it visible.
			doc = app_active(&app)
			// A question queued by an earlier key this frame (Ctrl+W on a dirty
			// tab) owns the keys after it: a second Ctrl+W, or a typed Enter, goes
			// to the dialog, never to the document behind it.
			if question_active(&app) {
				question_key(&app, ev, (window.key_repeat >> u64(i)) & 1 != 0)
				continue
			}
			r := key_route(&app, doc, ev, trows)
			// The cell editor took it. Defensive rather than load-bearing as things
			// stand -- command_dispatch(.None, ...) is a no-op today, every one of its
			// prologue's side effects being gated on `cmd != .None` -- but the first
			// unconditional statement added to that prologue makes this line matter
			// overnight, so it stays and this note explains what it is protecting.
			if r.consumed {continue}
			// srows, not rows: .Page_Up/.Page_Down (commands.odin) scroll by
			// `rows - 1` and clamp against doc_max_top(rows) -- the vertical
			// SCROLL MODEL's count, which is the grid's own budget in a grid and
			// the editor's everywhere else (see doc_scroll_rows). Passing the
			// editor's `rows` here reaches the grid every time a page key is
			// pressed, which is the one route batch 18's srows split did not
			// cover: the wheel and the scrollbar already went through
			// doc_scroll_rows, and this call site still had the old rows.
			doc = frame_command(r.cmd, ev, &app, window, &text, srows)
			// Ctrl+Tab then Page Down in one frame: the second key pages the new
			// tab, so it needs the new tab's srows/trows.
			rows, drawn, trows, srows = frame_doc_resync(&fdoc, &app, &text, window, doc, line_h, px, char_w)
		}
		window.key_count = 0
		// ...and a press in the same frame as the key that queued a question is the
		// question's too (it is on screen from this frame's draw on).
		if question_active(&app) {question_mouse(&app, window, &text)}

		// The palette is modal: clicking a result runs it, clicking elsewhere
		// dismisses, and either way the click is consumed so it never reaches the
		// tabs or the caret. It used to only ever dismiss, so its results looked
		// clickable and were not.
		palette_hover(&app, window, f32(window.width), f32(window.height))
		// The footer's reveal: the pointer over it (and the linger after).
		footer_hover_update(&app, window)
		// The tooltip's timer: which control the pointer rests on (tooltip.odin).
		link_tip_update(&app, &gfx, &text, window, doc, px)
		tooltip_update(&app, doc, &text, window, tip_input)
		// A press anywhere gives the keyboard back from the footer; a press on a
		// footer cell runs the cell below, as a click and not as keyboard focus.
		// (A right press does the same in frame_context_press, its one reader.)
		if window.mouse_pressed {app.footer.focus, app.focus = false, {}}
		// A press in the QUERY FIELD places the caret, and holding
		// the button drag-selects. Ahead of palette_click, which would swallow it
		// as "inside the box, not a row"; mouse_down is kept so the drag can run.
		if app.palette.active && window.mouse_pressed {
			if cf := palette_query_field(&app, &text, f32(window.width), f32(window.height)); ui.field_hit(cf.f, f32(window.mouse_x), f32(window.mouse_y)) {
				palette_field_press(&app, &text, f32(window.width), f32(window.height), f32(window.mouse_x), window.mouse_shift)
				g_field_drag = .Palette
				window.mouse_pressed = false
			}
		}
		if g_field_drag == .Palette {
			if !window.mouse_down || !app.palette.active {
				g_field_drag = .None
			} else {
				palette_field_press(&app, &text, f32(window.width), f32(window.height), f32(window.mouse_x), true)
			}
		}
		if app.palette.active && (window.mouse_pressed || window.mouse_middle_pressed) {
			chose, consumed := palette_click(&app, f32(window.mouse_x), f32(window.mouse_y), f32(window.width), f32(window.height))
			if consumed {
				window.mouse_pressed = false
				window.mouse_middle_pressed = false
				window.mouse_down = false
			}
			if chose {
				// srows: the command palette can run Page Up/Down like any other
				// command (see the keyboard dispatch above). Through the same
				// command Enter runs, so a click and the key share one route and
				// one guard -- and through frame_command, like every dispatch in
				// this loop (stalefocustest checks the source for a raw one).
				doc = frame_command(.Palette_Confirm, {}, &app, window, &text, srows)
			}
		}

		// With a dropdown open, sliding across the bar switches menus and moving
		// down the list highlights rows — before any click is considered.
		menu_hover_update(&app, &text, window)
		menu_hover_item(&app, &text, window)
		history_hover_update(&app, window, f32(window.width))
		// The dropdown's scroll resolution, here in the input phase -- after the
		// keys moved the highlight, before anything hit-tests or draws the rows.
		menu_settle(&text, &app, f32(window.width), f32(window.height))

		// The dropdown's OWN scrollbar, ahead of its rows: a press in the bar's lane
		// has to start a drag rather than be swallowed as dead space inside the
		// dropdown, which is what menu_hit_test would otherwise correctly do with
		// it. It also owns the pointer for as long as the button is held, which is
		// why it is a latch and not a per-frame hit-test.
		// The menu claims clicks first: its bar sits above the scrollbar gutter's
		// top edge, and an open dropdown overlaps the content.
		// A RIGHT press over an open menu or the palette is theirs first: inside a
		// menu it is ignored, outside it closes the menu and goes on to open a new
		// one at the new point (frame_context_press); over the palette it dismisses
		// it and opens nothing.
		menu_right_press_overlays(&app, &text, window, f32(window.width), f32(window.height))
		if !menu_scroll_mouse(&app, &text, window, f32(window.width), f32(window.height)) {
			if mit, consumed := menu_hit_test(&app, &text, window, f32(window.width), f32(window.height)); consumed {
				if mit.cmd != .None {
					doc = frame_menu_command(mit, &app, window, &text, srows)
				}
			}
		}
		// Under the Settings sheet nothing takes a press, the wheel or a held
		// button: sheet_take_input left only what a select's open panel reads, and
		// menu_hit_test above has had it. (This replaces the Settings and Font
		// pages' own zeroing, which sat below the tab strip.)
		sheet_after_menus(&app, window)

		// THE NOTICE CARD (Hearth batch 7, notice.odin) floats over the text above
		// the footer: a press on it is its own (close, an action, or eaten), never
		// the text's under it. Its action runs as a command, on its tab.
		// (A RIGHT press on it is frame_context_press's to refuse: it treats the
		// card as an overlay, as it does the find card.)
		if ncmd, eaten := notice_press(&app, window, &text); eaten {
			window.mouse_pressed = false
			window.mouse_middle_pressed = false
			window.mouse_down = false
			if ncmd != .None {doc = frame_command(ncmd, {}, &app, window, &text, srows)}
		}

		// The history panel overlaps the content, so it claims clicks too.
		if app.history.open && window.mouse_pressed {
			if r := history_row_at(&app, f32(window.mouse_x), f32(window.mouse_y), f32(window.width)); r >= 0 {
				app.history.sel = r
				// .History_Jump, the command Enter runs on the panel, rather than
				// history_activate directly: the direct call skipped
				// command_dispatch's read-only guard, so a CLICK on a history row
				// rewrote the buffer under the table grid (and an open cell edit)
				// that the key was already refused for.
				doc = frame_command(.History_Jump, {}, &app, window, &text, srows)
			}
			if history_row_at(&app, f32(window.mouse_x), f32(window.mouse_y), f32(window.width)) >= 0 ||
			   f32(window.mouse_x) >= f32(window.width) - HISTORY_W - SCROLLBAR_W {
				window.mouse_pressed = false
				window.mouse_down = false
			}
		}

		// The tab strip claims clicks in its region before the caret sees them. It
		// can close or tear off the ACTIVE tab, so it hands back the document the
		// rest of the frame must use -- see frame_tab_strip.
		doc = frame_tab_strip(&app, window, &text)
		// One resync covers everything above that can switch tabs with the mouse:
		// the palette, a menu command, the history panel and the strip itself.
		rows, drawn, trows, srows = frame_doc_resync(&fdoc, &app, &text, window, doc, line_h, px, char_w)

		// THE FIND CARD AND THE BAND take their presses before anything under them. The card floats over the editor's text, so every
		// content handler below -- the scrollbars, the grid's cells, the preview,
		// the filter list, the caret -- would otherwise read a press on it as a press
		// on the text it covers. The card eats exactly its own box
		// (ui.find_card_eats): one pixel outside it is the text's.
		frame_find_press(&app, window, &text, &doc, srows)
		// THE FOOTER takes its strip next, ahead of every content handler: the
		// read-only swallow of a table grid, a full Preview and Split's preview half
		// had no bottom bound and ate every press on the footer there.
		doc = frame_footer_press(&app, window, &text, doc, srows)
		rows, drawn, trows, srows = frame_doc_resync(&fdoc, &app, &text, window, doc, line_h, px, char_w)
		ed_right := doc_editor_right(doc, f32(window.width), app.settings.split_frac)
		// Editor scrollbar: a press in its gutter starts a byte-proportional drag. In
		// Markdown Split it sits at the divider (ed_right), not the window edge, where
		// the preview's own scrollbar lives. (Otherwise the gutter would be live where
		// no bar exists — empty buffer, filter view — swallowing last-column clicks.)
		//
		// Hearth batch 9c: WHICH bar a press is on is bar_at's answer
		// (scrollbars.odin), from the lanes ui.scrollbar_layout and
		// ui.split_layout are given. The pointer shape and the hover color ask
		// the same procedure. The rules the comments below record (the divider's
		// band ceded by the editor's bar, no editor bar in Preview, nothing below
		// the content box) are in the lanes now.
		bar_pressed := Bar_Id.None
		if window.mouse_pressed {
			bar_pressed = bar_at(doc, &text, f32(window.width), f32(window.height), app.settings.split_frac, char_w, f32(window.mouse_x), f32(window.mouse_y))
		}
		// A press that nothing above took and that is on no bar is a press in the
		// content -- the text, a cell, the reader: the keyboard goes there from Find, and
		// the card stays open (find_keys.odin). The filter's list has its own rule.
		if window.mouse_pressed && bar_pressed == .None && f32(window.mouse_y) >= CHROME_TOP {find_give_text_keys(doc)}
		// In full Preview there IS no editor pane, so the one bar at the window
		// edge belongs to the preview and is handled by the branch below. Without
		// this the same pixels would start a byte-model drag on doc.top, and the
		// preview would then be dragged around by the sync in row steps -- the
		// model this task replaces, reachable through the bar alone.
		// ...and ABOVE the status bar. This had a top bound and no bottom one, so
		// the bar's rightmost SCROLLBAR_W pixels started a jump-scroll instead of
		// reaching the bar -- and it consumes mouse_pressed here, hundreds of lines
		// before the status cells are hit-tested. Harmless while the last cell's
		// box stopped 12px short of the window edge; the design's cells are flush to it, so
		// that strip became the `Tab 4` cell's own padding and the error bar's
		// dismissal target. The scrollbar has never had any business in that row.
		if bar_pressed == .V_Editor {
			scrollbar_drag = true
			vscroll_grab = vbar_grab_at(g_vbar_editor, f32(window.mouse_y))
			window.mouse_pressed = false
		}
		if scrollbar_drag {
			if window.mouse_down {
				vbar_drag_to(doc, &text, g_vbar_editor, f32(window.mouse_y), vscroll_grab, srows)
			} else {
				scrollbar_drag = false
			}
		}
		// Preview scrollbar, at the window edge. In Split it is the second bar (the
		// editor's sits at the divider); in Preview it is the only one.
		if bar_pressed == .V_Preview {
			md_preview_drag = true
			preview_grab = vbar_grab_at(g_vbar_preview, f32(window.mouse_y))
			window.mouse_pressed = false
		}
		if md_preview_drag {
			if window.mouse_down {
				// The PREVIEW's own model: a fraction of md_max_anchor's range,
				// inverted back to a pixel anchor. md_preview_scroll then carries
				// the editor along by block (9.4).
				if c, ok := md_scroll_ctx(&gfx, &text, md_pdoc(doc), px, f32(window.width), f32(window.height), app.settings.split_frac); ok {
					f := vbar_frac_at(g_vbar_preview, f32(window.mouse_y), preview_grab)
					md_preview_scroll(doc, &c, &text, md_scroll_to_fraction(&c, f), rows)
				}
			} else {
				md_preview_drag = false
			}
		}

		// Markdown Split's divider. Checked before the text-selection drag below
		// (sel_dragging), or a press here would fall through and start selecting
		// the preview/editor text instead of resizing. After the scrollbar checks
		// above, though: MD_DIVIDER_W straddles ed_right, and editor_scrollbar_hit_x
		// already ceded the divider's left half back to it, so the two no longer
		// compete over the same pixels.
		if bar_pressed == .Divider {
			if window.mouse_count >= 2 {
				// A double-click puts the divider back in the middle.
				app.settings.split_frac = 0.5
				settings_save(app.settings)
				window.mouse_down = false
			} else {
				divider_drag = true
			}
			window.mouse_pressed = false
		}
		if divider_drag {
			if window.mouse_down {
				// Live during the drag so both panes track the pointer; settings_save
				// runs on release only below -- per-WM_MOUSEMOVE saves would be
				// hundreds of file writes for one drag.
				app.settings.split_frac = split_frac_at(f32(window.mouse_x), f32(window.width))
			} else {
				divider_drag = false
				settings_save(app.settings)
			}
		}

		// Horizontal scrollbar: a press on its track starts a drag mapping the
		// pointer's x to the scroll offset (same geometry the bar is drawn from).
		{
			hm := hscroll_model(doc, &text, ed_right, char_w)
			// Scope the bar to the editor half in Markdown Split (ed_right), so it
			// doesn't run across the preview pane; full width otherwise.
			hb := hscrollbar_geo(doc, ed_right, f32(window.height), hm)
			if bar_pressed == .H && hb.shown {
				hscrollbar_drag = true
				// On the thumb: hold it where it was taken. On the bare rail:
				// half the thumb, which reproduces the center-on-the-cursor jump
				// this bar has always made -- once, at the press, instead of on
				// every frame of the drag.
				hscroll_grab = ui.scrollbar_grab(hb.S, f32(window.mouse_x), hb.thumb_w * 0.5)
				window.mouse_pressed = false
			}
			if hscrollbar_drag {
				if window.mouse_down && hb.shown {
					hscroll_set(doc, hm, hscrollbar_pos_at(hb, f32(window.mouse_x) - hscroll_grab, hm))
				} else {
					hscrollbar_drag = false
				}
			}
		}
		// Which bar is held, for the draw (the dragged color, the divider's line).
		g_bar_drag = .V_Editor if scrollbar_drag else .V_Preview if md_preview_drag else .Divider if divider_drag else .H if hscrollbar_drag else .None

		// Ctrl+click a link inside a table cell. Cells sit at arbitrary column x's,
		// not the uniform text grid, so this uses pixel hit-testing. Runs before the
		// read-only consume below so the click reaches the link first; consumes
		// either way (the grid takes no caret).
		if doc.table && doc.kind == .Text && window.mouse_pressed && plat.key_ctrl_down() {
			if tl, found := table_link_hit(table_links(doc, &text, px, char_w, trows, f32(window.width)), f32(window.mouse_x), f32(window.mouse_y), px, table_row_h(px)); found {
				// Not resolution-gated the way the document view now is: table_links
				// decorates whatever links_scan finds in a cell, so a dead target here
				// still underlines. link_follow at least says so instead of doing
				// nothing. (Gating the table's decoration too is the project notes work.)
				doc = frame_link_follow(&app, &text, window, doc, tl.text, tl.link)
				rows, drawn, trows, srows = frame_doc_resync(&fdoc, &app, &text, window, doc, line_h, px, char_w)
				window.mouse_pressed = false
				window.mouse_down = false
			}
		}

		// Dragging a table column's header edge, and double-clicking it to fit. Before the cell-edit branch below, which is gated on the whole
		// content area including the header band -- an edge press has to be taken
		// here or it falls through to a hit-test that refuses it and then to the
		// read-only swallow, which is what "click does nothing" looks like.
		//
		// table_edge_at is the single producer of the grab zone, so the pixels that
		// show the resize cursor further down are the pixels that start this drag.
		if doc.table && doc.kind == .Text {
			if window.mouse_pressed && !plat.key_ctrl_down() {
				if c, on_edge := table_edge_at(doc, char_w, f32(window.width), f32(window.mouse_x), f32(window.mouse_y), px); on_edge {
					if window.mouse_count >= 2 {
						table_col_fit(doc, c) // double-click: back to the measured width
					} else {
						table_resize_col = c
						for k in table_cols_layout(doc, char_w, f32(window.width)) {
							if k.c == c {table_resize_grab = f32(window.mouse_x) - (k.x + k.w);break}
						}
					}
					window.mouse_pressed = false
				} else if c, hit := table_header_at(doc, char_w, f32(window.width), f32(window.mouse_x), f32(window.mouse_y), px); hit != .None {
					// The design's "click to sort with an accent arrow", and the chevron that
					// opens the column's menu. AFTER the edge test above, never
					// before: within ±4px of a boundary the user is aiming at the
					// divider, and reordering the whole file on a slightly-off resize
					// grab is not a recoverable surprise.
					//
					// Through table_header_at rather than a rectangle assembled here,
					// which makes both that precedence and the body/chevron split part
					// of the PRODUCER instead of properties of this `else`: the hover
					// affordances (the lift, the ghost arrow and the chevron itself,
					// table_draw) come out of the same table_header_layout, so the
					// pixels that advertise a gesture are exactly the pixels that
					// perform it, and the edge zone is excluded from all of them by one
					// expression.
					//
					// The sort is not a Command_Id and not in the palette,
					// deliberately. It is a per-column gesture with no argument the
					// palette could carry, the design names the header click as its
					// affordance, and adding a palette row that needed a column would
					// be the "dispatch that silently does nothing" shape this batch
					// fixed once already. .Sort_Lines stays refused in table view: that
					// one REWRITES the buffer, so command_mutates_doc names it
					// correctly and the read-only guard needs no loosening for this.
					// The menu's six rows ARE commands, and they reach their column
					// through the menu's target alone -- see menu.odin's Menu_Target.
					switch hit {
					case .Chevron:
						menu_open_target(&app, table_header_menu_items, f32(window.mouse_x), f32(window.mouse_y), menu_header_target(&app, c))
					case .Body:
						table_sort_cycle(doc, c)
					case .None:
					}
					window.mouse_pressed = false
				}
			} else if window.mouse_pressed && plat.key_ctrl_down() {
				// Ctrl+click on a header cell composes a tie-breaker onto the live sort
				// (table_sort_toggle, batch 19 Task 3) instead of replacing it. Through
				// table_header_hover_col -- which is what table_header_at asks first in
				// the plain-click branch above -- and for the same reason: it refuses
				// inside the ±4px divider zone before this ever learns which column, so
				// the edge test is still taken first even though Ctrl routes to a
				// different sort gesture -- a Ctrl+click aimed at the divider must not
				// reorder the file either. Resizing itself stays a plain-click gesture;
				// a Ctrl-held grab on the edge does nothing here, same as before this
				// branch existed.
				//
				// The WHOLE CELL toggles, chevron included: Ctrl is the compose
				// modifier for the sort, and a Ctrl+click that opened a menu instead
				// would make the chevron a hole in the gesture the modifier exists for.
				// The menu is reachable from the same cell with a plain click on the
				// chevron and with a right-click anywhere.
				if c, on_head := table_header_hover_col(doc, char_w, f32(window.width), f32(window.mouse_x), f32(window.mouse_y), px); on_head {
					table_sort_toggle(doc, c)
					window.mouse_pressed = false
				}
			}
			// (The header's RIGHT-click menu is frame_context_press's, below.)
			if table_resize_col >= 0 {
				if window.mouse_down {
					table_col_resize(doc, table_resize_col, f32(window.mouse_x) - table_resize_grab, char_w, f32(window.width))
				} else {
					table_resize_col = -1
				}
			}
		}
		// EVERY RIGHT PRESS BELOW THE TAB STRIP, in one place: the editor, the
		// gutter, the preview and the table header each get their context menu
		// here, routed by ctx_press_route. It has to be HERE -- above the clear
		// below -- because that clear takes the right press whether or not anything
		// read it. It replaced two readers (the header's and the preview's) that
		// each re-derived "is something painted over this point" for themselves.
		frame_context_press(&app, &gfx, &text, window, doc, px, char_w, drawn, trows)

		// The right press is read at exactly ONE point per frame below the strip --
		// frame_context_press, above -- and cleared here whether or not it opened
		// anything. mouse_pressed can rely
		// on its consumers to clear it because the caret path below claims every press
		// that reaches it; a right press has no such terminal consumer, so one that
		// landed on the canvas, or in a document that is not a grid at all, would still
		// be pending on the next frame and open a menu nobody asked for.
		// Both one-shot presses, cleared whether or not anything read them. The
		// reasoning lives on the proc, which is also what a test can call --
		// nothing downstream consumes either one; the later sites only suppress
		// them, so there is no consumer past this point to starve.
		plat.window_clear_oneshot_presses(window)

		// The summary row's `sorted by ... · click to clear` run: clicking the words
		// clears the sort. The second half of the answer to "there is no discoverable
		// way to reset the sort" -- the header's hover state says a click sorts, and
		// this says, in words, what undoes it.
		//
		// AFTER the h-scrollbar block above and reading window.mouse_pressed, which
		// that block zeroes on a press it claims. The two regions no longer overlap
		// (table_bottom_band_h reserves a strip for each) but they share a boundary,
		// and this ordering is what decides the pixel on it: the bar wins. That is
		// the right way round -- a drag is a gesture in progress and losing it to a
		// sort reset would be unrecoverable mid-motion, while a missed click on the
		// summary costs one more click.
		//
		// The open cell edit is committed first, exactly as table_sort_cycle does and
		// for the same reason: the anchor is still intact at this instant, so the
		// value lands on the row the user typed it into rather than being dropped by
		// table_edit_commit's fail-closed guard once the order changes underneath it.
		if doc.table && doc.kind == .Text && window.mouse_pressed && !plat.key_ctrl_down() {
			sm := table_summary_layout(doc, &text, f32(window.height), px, char_w)
			if table_summary_clear_hit(sm, f32(window.mouse_x), f32(window.mouse_y)) {
				// No reorder on this commit: the sort it would place the row in is
				// about to stop existing, one line below.
				if doc.table_editing {table_edit_commit(doc, resort = false)}
				table_sort_clear(doc)
				// The same landing every other in-grid sort transition makes. The
				// three call sites that clear because the GRID IS BEING LEFT
				// (leave_table_view, .Toggle_Table's off-branch, doc_view_apply)
				// deliberately do not: there the reader is moving to the text view
				// and keeping their place in it is the point.
				table_sort_scroll_top(doc)
				window.mouse_pressed = false
			}
		}

		// Plain click on a table cell starts editing it in place (commit any cell
		// already being edited first). Before the read-only consume below, which
		// swallows the press for the grid. Ctrl is the link modifier, handled above.
		if doc.table && doc.kind == .Text && window.mouse_pressed && !plat.key_ctrl_down() &&
		   f32(window.mouse_y) >= CONTENT_TOP + TOP_INSET && f32(window.mouse_y) < f32(window.height) - doc_bottom_bar_h(doc) {
			if doc.table_editing {table_edit_commit(doc)}
			why: Table_Cell_Refusal
			if ok, r, col, fs, fe, val := table_cell_at(doc, f32(window.mouse_x), f32(window.mouse_y), px, char_w, trows, f32(window.width), &why); ok {
				table_edit_start(doc, r, col, fs, fe, val)
			} else if why != .None {
				app_note(&app, table_cell_refusal_note(why))
			}
			// don't consume: let the read-only block below swallow it uniformly
		}

		// The HTML reader's placeholder action: a plain click acts on the
		// release over the same action, a Ctrl+click at once. Ahead of the read-only
		// swallow below (frame_preview_select), which would eat the press: it takes
		// the press itself, so the swallow, the Ctrl+click link path and the caret
		// never see it, and its latch keeps the held button alive until the release.
		// Outside the content gate, so a release over the tab strip still ends it.
		// (tools/drive/htmlconsenttest.py is the check: placed after the swallow, the
		// proc's own test still passed and no click ever reached it.)
		if !doc.filter && !doc.table && (g_html_act.on || !app_content_overlay_active(&app)) {
			html_action_frame(&gfx, &text, window, doc, px, app.settings.split_frac, plat.key_ctrl_down())
		}

		// A Ctrl+click on a link in the preview, ahead of the read-only swallow below.
		if d, taken := frame_preview_link_click(&app, &gfx, &text, window, doc, px, app.settings.split_frac, rows); taken {
			doc = d
			rows, drawn, trows, srows = frame_doc_resync(&fdoc, &app, &text, window, doc, line_h, px, char_w)
		}

		// Read-only content: the table grid, a full preview, and the preview half of
		// a split take no caret. Swallow any press the scrollbars above did not claim
		// (so the wheel still scrolls, and the bars still drag). After the scrollbars,
		// so a press on either bar reaches it first.
		if doc.kind == .Text && window.mouse_y >= i32(CHROME_TOP) {
			// app.menu.scroll_drag belongs here for the reason this struct exists at
			// all, and it was missed in v0.52.0: the GRID is a read-only surface, so
			// `ro` is true for every press in it, so mouse_down was zeroed on the frame
			// after a dropdown scrollbar was grabbed. The press landed and the drag
			// died one frame later -- *"clicking the bar works but not hold and drag"*. The filter dropdown only ever opens over the grid, so
			// this path was not an edge case for it, it was the only path.
			drags := Drag_Latches{scrollbar_drag, hscrollbar_drag, md_preview_drag, divider_drag, table_resize_col >= 0, app.menu.scroll_drag, md_pdoc(doc).md_sel_drag, doc.fsel.drag}
			// THE COLUMN CONTROL takes its click first, before the read-only swallow
			// below eats it. It is hit-tested unconditionally -- md_column_control is
			// the same producer the draw reads, and the draw's own hover gate is
			// about VISIBILITY only, so the first click on a control that has just
			// appeared under the pointer still lands.
			//
			// The setting is written and saved here rather than through a command,
			// because there is no keyboard route to it: it is a four-state control
			// with no accelerator, and routing it through the command table would
			// mean four Command_Ids that nothing else can reach.
			//
			// app_content_overlay_active for the same reason the right-click branch
			// above carries it: a menu, the palette or the history panel is painted
			// OVER the content, so hit-testing this point against a control that
			// lives under them would read a coordinate in the wrong space. In
			// practice a dropdown's own consume_click covers it, but three call
			// sites away is not where a guard belongs.
			if window.mouse_pressed && !plat.key_ctrl_down() && doc.kind == .Text && doc.md_mode != .Off && !app_content_overlay_active(&app) {
				if cx0, cx1, cytop, _, cok := md_pane_box(doc, f32(window.width), f32(window.height), app.settings.split_frac); cok {
					cm := md_metrics(&text, px)
					ccells: [4]ui.Button
					cseg := md_column_control(&cm, &text, cx0, cx1, cytop, ccells[:])
					if i := ui.segmented_cell_at(ccells[:], cseg.n, f32(window.mouse_x), f32(window.mouse_y)); i >= 0 {
						app.settings.md_column = Md_Column(i)
						g_md_column = app.settings.md_column
						settings_save(app.settings)
						// The layout cache is keyed on the WIDTH the column produces
						// (md_content_span), so it invalidates itself; nothing to
						// reset here. See md_content_span's own comment.
						window.mouse_pressed = false
						window.mouse_down = false
					}
				}
			}

			// THE DECISION IS press_route's, and nothing below re-derives any part
			// of it. See its comment for why it was lifted out of this loop.
			route := frame_press_route(window, doc, ed_right, drags)
			ro := route.ro
			// 9.1's one surviving pixel -> content mapping, wired to the gesture it
			// exists for: "click-to-sync-scroll, which only needs the nearest
			// BLOCK". SPLIT only -- it is the mode with both panes on screen, so it
			// is the only one where a block in the preview names somewhere the
			// editor could go. In full Preview a press stays inert, as it is today.
			// The press is still swallowed below; this reads it on the way past.
			// The gate itself (bounding this to the preview pane, and to the
			// DOUBLE press) is md_split_click_gate; the scroll it applies is
			// md_split_click_sync -- see their comments for why neither is inlined.
			if window.mouse_pressed && !plat.key_ctrl_down() {
				if c, ok := md_scroll_ctx(&gfx, &text, md_pdoc(doc), px, f32(window.width), f32(window.height), app.settings.split_frac); ok {
					md_split_click_sync(doc, &text, &c, ro, window.mouse_count, ed_right, f32(window.mouse_x), f32(window.mouse_y), rows)
				}
			}
			// Preview selection, read on the way past for the same
			// reason the sync gesture above is: the swallow below zeroes both
			// mouse_pressed AND mouse_down every frame over a read-only surface, so
			// a drag has to be started and extended here or it dies the frame after
			// the press -- which is precisely the an earlier change bug, one surface over.
			//
			// A SINGLE press only. The second press of a cluster is already the
			// click-to-sync-scroll gesture above, so double-click-selects-a-word
			// would be the same input meaning two things; word select is therefore
			// not offered rather than made to fight the gesture that shipped first.
			// The diagnostic runs BEFORE the gates, so a press that fails one is
			// still reported -- a log that only records the presses which worked
			// would be silent for exactly the bug it exists to find.
			if DIAG_PREVIEW && window.mouse_pressed && doc.md_mode != .Off {
				xg := f32(ed_right if doc.md_mode == .Split else 0)
				dres := false
				if _, dok := md_preview_pos_at(&gfx, &text, md_pdoc(doc), px, f32(window.width), f32(window.height), app.settings.split_frac, f32(window.mouse_x), f32(window.mouse_y)); dok {dres = true}
				diag_preview_press(
					f32(window.mouse_x), f32(window.mouse_y), CHROME_TOP, ed_right, xg,
					doc.md_mode, window.mouse_count, plat.key_ctrl_down(),
					true, ro, f32(window.mouse_x) >= xg, window.mouse_count < 2, dres, md_pdoc(doc).md_sel_on,
					drags.vscroll, drags.hscroll, drags.preview, drags.divider, drags.col_resize, drags.menu_scroll,
				)
			}
			frame_preview_select(&gfx, &text, window, doc, px, app.settings.split_frac, route)
		}

		// (The footer's press is taken above, ahead of the content handlers:
		// frame_footer_press.)

		// The same rule at the TOP: the band (and the card's headroom) inset the
		// content from above, and a press there must not reach doc_pos_at, whose
		// row_at_y goes NEGATIVE and clamps to row 0. (The card and the band took
		// their own presses in frame_find_press, before every content handler.)
		//
		// A fresh press only, exactly like the bottom: an in-progress selection
		// drag that reaches the band must keep auto-scrolling rather than dying.
		//
		// The field drag: every frame the button stays down, the caret follows the
		// pointer and the anchor stays where the press put it.
		if g_field_drag == .Find_Query || g_field_drag == .Find_Replace {
			if !window.mouse_down || !doc.find.active {
				g_field_drag = .None
			} else {
				find_field_press(doc, &text, f32(window.width), find_env(&app, doc), 0 if g_field_drag == .Find_Query else 1, f32(window.mouse_x), true)
			}
		}
		// After the status cells' and the find bar's dispatches: either can be a
		// command that switches tabs.
		rows, drawn, trows, srows = frame_doc_resync(&fdoc, &app, &text, window, doc, line_h, px, char_w)
		if f32(window.mouse_y) >= CHROME_TOP && f32(window.mouse_y) < CONTENT_TOP + TOP_INSET {
			if window.mouse_pressed || window.mouse_middle_pressed {
				window.mouse_pressed = false
				window.mouse_middle_pressed = false
				window.mouse_down = false
			}
		}

		// Divider resize cursor, then Ctrl+hover over a link: hand cursor. Uses the
		// live cursor position, not window.mouse_y, which WM_MOUSEMOVE only updates
		// while a button is held — that exact mistake is in the an earlier change bug list. The
		// same md_divider_rect the drag above hit-tests against, so the cursor
		// changes exactly where a press would grab.
		{
			want := plat.Cursor_Kind.Arrow
			cx, cy := plat.window_cursor_client(window)
			over_bar := bar_at(doc, &text, f32(window.width), f32(window.height), app.settings.split_frac, char_w, f32(cx), f32(cy))
			if k, over := question_pointer(&app, &text, f32(window.width), f32(window.height), f32(cx), f32(cy)); over {
				// The question dialog owns the whole window while it shows.
				want = k
			} else if k, over := sheet_pointer(&app, &text, f32(window.width), f32(window.height), f32(cx), f32(cy)); over {
				// ...and the Settings sheet, below it (a select's panel over the
				// sheet has rows, which take the arrow like every menu's).
				want = .Arrow if sheet_menu_open(&app) && menu_dropdown_hit(&text, &app, f32(cx), f32(cy), f32(window.width), f32(window.height)) else k
			} else if divider_drag || over_bar == .Divider {
				want = .SizeWE
			} else if notice_hovered(&app, window, &text) {
				want = .Arrow
			} else if k, over := find_pointer(&app, doc, &text, f32(window.width), f32(cx), f32(cy)); over {
				// The find card and the band: the same producers the press and the
				// draw read. Over the card the pointer is the card's (an arrow, the
				// I-beam on a field, a hand on a control), never the text's under it.
				want = k
			} else if doc.table && doc.kind == .Text && table_resize_col >= 0 {
				want = .SizeWE // mid-drag: keep it even if the pointer runs off the edge
			} else if doc.table && doc.kind == .Text && table_edge_at_cursor(doc, char_w, f32(window.width), f32(cx), f32(cy), px) {
				// The SAME producer the press above hit-tests against, so the
				// affordance appears exactly where the gesture works.
				want = .SizeWE
			} else if doc.table && doc.kind == .Text && table_chevron_at_cursor(doc, char_w, f32(window.width), f32(cx), f32(cy), px) {
				// The header's menu chevron, through the same table_header_at the
				// press resolves and out of the same table_header_layout the chevron
				// is DRAWN from -- so the pointer changes over exactly the mark the
				// user can see, and only there. AFTER the edge branch above, which is
				// where that precedence becomes visible to the user: inside the ±4px
				// divider zone the pointer stays .SizeWE even on a hovered column.
				want = .Hand
			} else if doc.table && doc.kind == .Text && table_summary_clear_hit(table_summary_layout(doc, &text, f32(window.height), px, char_w), f32(cx), f32(cy)) {
				// The summary's `click to clear` run. Same producer as the press
				// above and as the draw, so the words that say it is clickable, the
				// pixels that clear the sort and the pointer that agrees all come out
				// of one rectangle.
				want = .Hand
			} else if F := doc_footer_layout(&app, doc, &text, f32(window.width), f32(window.height)); footer_cell_acts(footer_cell_at(&F, f32(cx), f32(cy))) {
				// The footer's cells. Same producer as the draw and the click, so
				// the pointer changes over exactly the cells that act and only there
				// -- including the ones that DROPPED at this width, which is the half
				// a hardcoded row test would get wrong.
				//
				// the UI design 13: "Every cell is clickable. A status bar that only reports
				// is half a status bar." A cell that acts on click and does not change
				// the pointer is the same argument the find bar's buttons already
				// carry two branches down: nothing on screen says it can be clicked.
				want = .Hand
			} else if _, over := md_preview_allow_at(&gfx, &text, md_pdoc(doc), px, f32(window.width), f32(window.height), app.settings.split_frac, f32(cx), f32(cy)); over && !doc.filter && !doc.table {
				want = .Hand // the HTML reader's placeholder action: a plain click does it
			} else if _, _, over := md_preview_task_at(&gfx, &text, md_pdoc(doc), px, f32(window.width), f32(window.height), app.settings.split_frac, f32(cx), f32(cy)); over && !doc.filter && !doc.table {
				want = .Hand // a preview task checkbox: a click toggles it
			} else if _, over := md_preview_fold_at(&gfx, &text, md_pdoc(doc), px, f32(window.width), f32(window.height), app.settings.split_frac, f32(cx), f32(cy)); over && !doc.filter && !doc.table {
				want = .Hand // a foldable callout's title: a click folds or unfolds it
			} else if plat.key_ctrl_down() && !doc.filter {
				if doc.table && doc.kind == .Text {
					if _, over := table_link_hit(table_links(doc, &text, px, char_w, trows, f32(window.width)), f32(cx), f32(cy), px, table_row_h(px)); over {
						want = .Hand
					}
				} else if _, over := md_preview_link_at(&gfx, &text, md_pdoc(doc), px, f32(window.width), f32(window.height), app.settings.split_frac, f32(cx), f32(cy)); over {
					// The preview pane's own links: rectangles from the shaper,
					// not columns from the cell grid the preview does not have.
					// false in every mode but Preview/Split, and its rectangles
					// only ever cover the preview pane, so this cannot claim a
					// point in Split's editor half.
					//
					// md_preview_link_at, not md_link_at over md_preview_links:
					// the pane's y bound is inside it, so the hand cursor and the
					// Ctrl+click below cannot disagree about where the pane ends.
					want = .Hand
				} else if !md_pane_owns(doc, f32(window.width), f32(window.height), app.settings.split_frac, f32(cx)) {
					// The editor's grid path, and ONLY where the editor really
					// is. In Split the editor pass draws full-window width (the
					// preview repaints over it), so its Link_Hits run on into
					// the right half and would put a hand cursor over preview
					// prose that has nothing under it.
					if _, over := links_hit(links_layout(doc, &text, drawn), px, char_w, f32(cx), f32(cy)); over {
						want = .Hand
					}
				}
			}
			plat.window_set_cursor(window, want)
		}

		// A plain click on a preview task checkbox toggles it in the buffer, through
		// the command (one undo step; the read-only, table and filter refusals are
		// the command's). Resolved by the same pass the draw runs.
		if window.mouse_pressed && !plat.key_ctrl_down() && !doc.filter && !doc.table {
			if ls, done, hit := md_preview_task_at(&gfx, &text, md_pdoc(doc), px, f32(window.width), f32(window.height), app.settings.split_frac, f32(window.mouse_x), f32(window.mouse_y)); hit {
				g_md_task_click, g_md_task_done = ls, done
				doc = frame_command(.Md_Toggle_Task, {}, &app, window, &text, rows)
				window.mouse_pressed = false
				window.mouse_down = false
				rows, drawn, trows, srows = frame_doc_resync(&fdoc, &app, &text, window, doc, line_h, px, char_w)
			} else if at, fhit := md_preview_fold_at(&gfx, &text, md_pdoc(doc), px, f32(window.width), f32(window.height), app.settings.split_frac, f32(window.mouse_x), f32(window.mouse_y)); fhit {
				// A foldable callout's title: view state only, no write and no undo step.
				md_fold_toggle(md_pdoc(doc), at)
				window.mouse_pressed = false
				window.mouse_down = false
			}
		}

		// Ctrl+click a link. Checked before the caret handling below so it does not
		// also move the caret, and gated on Ctrl so a plain click still means what
		// it always meant — you can click into the middle of a URL to edit it.
		if window.mouse_pressed && plat.key_ctrl_down() && !doc.filter {
			mmx, mmy := f32(window.mouse_x), f32(window.mouse_y)
			// The editor's grid, only where the editor actually is: the preview
			// pane's links were followed above (frame_preview_link_click).
			if !md_pane_owns(doc, f32(window.width), f32(window.height), app.settings.split_frac, mmx) {
				if h, hfound := links_hit(links_layout(doc, &text, drawn), px, char_w, mmx, mmy); hfound {
					doc = frame_link_follow(&app, &text, window, doc, h.text, h.link)
					window.mouse_pressed = false
					window.mouse_down = false
				}
			}
			rows, drawn, trows, srows = frame_doc_resync(&fdoc, &app, &text, window, doc, line_h, px, char_w)
		}

		// Filter view: a read-only editor over the filtered lines. A single press places the filter caret, Shift extends, a held
		// drag selects, a DOUBLE press jumps to the line in the full document --
		// the same .Filter_Jump that Enter dispatches, through frame_command.
		// Before the editor's caret handling below, which must never see these
		// presses: the document caret is hidden and stays put.
		//
		// The decision is filter_press_route's (pure, in pressroutetest's table);
		// the action is frame_filter_select's (filterseldragtest drives it frame
		// after frame). A press in a filtering view the list does not own (no
		// find bar, a read-only view) is still consumed, as it always was.
		if filter_list_owns(doc) {
			// (An empty list has no line for a caret: a press there is consumed below, and
			// the keyboard stays in the field.)
			fact := filter_press_route(filter_list_takes_keys(doc), f32(window.mouse_x) < ed_right, f32(window.mouse_y), row_rect_y(px, 0), window.mouse_pressed, window.mouse_down, window.mouse_shift, plat.key_ctrl_down(), window.mouse_count, doc.fsel.drag)
			if frame_filter_select(&text, window, doc, px, char_w, drawn, fact) {
				doc = frame_command(.Filter_Jump, {}, &app, window, &text, srows)
				rows, drawn, trows, srows = frame_doc_resync(&fdoc, &app, &text, window, doc, line_h, px, char_w)
			}
		}
		if window.mouse_pressed && doc_filtering(doc) {
			window.mouse_pressed = false
			window.mouse_down = false
		}

		// Mouse: press places/extends the caret (double=word, triple=line); drag extends.
		if window.mouse_pressed {
			// The other half of the one-selection rule (the design selection, the owner's call
			// 2026-08-02): a press that places the editor's caret drops the
			// preview's highlight, exactly as taking a preview selection drops the
			// editor's. Whichever one is on is the one Ctrl+C copies, so two live
			// highlights must never be possible.
			md_sel_clear(md_pdoc(doc))
			mp := doc_pos_at(doc, &text, window.mouse_x, window.mouse_y, px, char_w, drawn)
			switch window.mouse_count {
			case 2:
				doc_select_word_at(doc, mp)
			case 3:
				doc_select_line_at(doc, mp)
			case:
				doc.cursor = mp
				if !window.mouse_shift {
					doc.anchor = mp
				}
				// Latch Alt now, once, for the whole gesture, clear any
				// rectangle the last gesture left, and resolve the anchor
				// corner -- all three inside block_drag_press (block.odin),
				// which owns the gesture's state. doc.cursor was just set to
				// mp above, which is the row it resolves from.
				block_drag_press(&block_drag, doc, plat.key_alt_down(), cell_at_x(char_w, f32(window.mouse_x)))
			}
			press_x, press_y = window.mouse_x, window.mouse_y
			sel_dragging = false // arm; a drag begins only once the pointer moves
			window.mouse_pressed = false
		} else if window.mouse_down && window.mouse_count == 1 && !scrollbar_drag && !hscrollbar_drag && !app.tab_drag && !divider_drag && !md_preview_drag && !app.menu.scroll_drag && !md_pdoc(doc).md_sel_drag && !doc.fsel.drag && g_field_drag == .None && !g_html_act.on {
			// g_field_drag: a drag-select inside a chrome text field holds the button too, and must not also drag-select the document.
			// doc.fsel.drag: the filter view's selection drag owns the held button
			// (frame_filter_select); the hidden document caret must not follow it.
			// doc.md_sel_drag: a preview selection drag keeps mouse_down set across
			// frames (frame_preview_select), so without this the held button would
			// ALSO drag-select the editor, resolving preview-pane pixels through
			// doc_pos_at.
			// app.menu.scroll_drag is here for the same reason, and is the one latch
			// that could not simply consume the press instead: menu_scroll_mouse
			// deliberately leaves window.mouse_down set, because clearing it is what
			// kills a drag (see Drag_Latches). So the dropdown's scrollbar has to be
			// excluded HERE or a drag on it also drag-selects the document behind it.
			// md_preview_drag belongs in this exclusion list exactly like the other
			// three drag latches beside it: window.mouse_down stays true for its
			// whole gesture (real OS state, not something any of these consumers
			// clear), so leaving it out let a preview-scrollbar drag also fall into
			// the selection branch below on every one of its frames -- re-running
			// the Alt-drag path with whatever block_drag (the Alt latch and the
			// anchor corner it resolved) was left over from an unrelated earlier
			// gesture. Finding 2 (doc_wraps'
			// filter/Split refusals) already suppresses most of the fallout since
			// Markdown Split forces wrap, but this is the actual leak.
			// A selection drag begins only once the pointer has actually moved from
			// the press point. A stationary press-and-hold must not extend the
			// selection or auto-scroll -- that was the bug where holding still lit up
			// lines and scrolled. Once dragging, the flag stays set, so holding at an
			// edge keeps auto-scrolling without needing further movement.
			DRAG_SLOP :: 3
			slop := i32(sx(DRAG_SLOP))
			if !sel_dragging && (abs(window.mouse_x - press_x) > slop || abs(window.mouse_y - press_y) > slop) {
				sel_dragging = true
			}
			if sel_dragging {
				mp := doc_pos_at(doc, &text, window.mouse_x, window.mouse_y, px, char_w, drawn)
				// block_drag_update (block.odin) now owns whether doc.cursor commits
				// to mp this frame, not just whether a rectangle gets built: always
				// for a plain drag, only on an ACCEPTED rectangle for an Alt-drag. A
				// live pass caught the previous version of this code, which set
				// doc.cursor = mp unconditionally before the refusal was even
				// checked -- so a refused Alt-drag (wrap on, filter on, Split view)
				// still tracked the pointer every frame and degraded into an
				// ordinary linear selection nobody asked for, one that outlived the
				// gesture and even outlived toggling wrap back off. See
				// block_drag_update's own comment for the fix. The column:
				// cell_at_x, the same primitive the draw and the hit-test use for
				// every other column -- not a second conversion path from mp's byte
				// offset. The wording of each note stays here because block.odin has
				// never imported the App type.
				refusal, note := block_drag_update(&block_drag, doc, &text, mp, cell_at_x(char_w, f32(window.mouse_x)))
				if note {
					if s := block_refusal_note(refusal); s != "" {app_note(&app, s)}
				}
				// Auto-scroll while the pointer is dragged above the first row or at/
				// below the last one — the edges are the content area, so entering the
				// bottom bar (or leaving the window past it) keeps scrolling instead of
				// stopping dead at the last visible line. Gated on refusal == .None:
				// a refused Alt-drag already pins the cursor and refuses to extend the
				// rectangle (block_drag_update, above) -- scrolling the view under a
				// gesture that was just refused moved the file out from under the user
				// for a drag that wasn't doing anything. A plain (non-Alt) drag is
				// never refused, so this doesn't change its behavior.
				if refusal == .None {
					if f32(window.mouse_y) < CONTENT_TOP + TOP_INSET {
						doc_scroll(doc, &text, -1, rows)
					} else if f32(window.mouse_y) >= f32(window.height) - doc_bottom_bar_h(doc) {
						doc_scroll(doc, &text, 1, rows)
					}
				}
			}
		}

		// The wheel. In a proc of its own so a headless mode can drive it with the
		// document the frame really holds at this point (stalefocustest).
		frame_wheel(&app, &gfx, &text, window, doc, px, char_w, rows, trows)

		// External changes, merged once per frame. The worker only reports; every
		// decision about what to do with a document is made here, on the thread
		// that owns it.
		watcher_publish(&watcher, &app)
		clear(&disk_changes)
		watcher_take(&watcher, &disk_changes)
		for c in disk_changes {
			defer delete(c.path)
			if c.slot < 0 || c.slot >= len(app.docs) {continue}
			d := app.docs[c.slot]
			// The slot may have been closed and reused since the stat began.
			if d == nil || d.gen != c.gen {continue}
			// Gone, back, or changed: watch_report_take and doc_take_disk_report decide
			// (watch.odin, tail.odin), and the tests drive the same procs. For a change, an open grid cell is SETTLED first
			// (committed if typed into), then the merge: modified / append / reload, plus
			// the tail-follow pin around them (doc_take_disk_change says why the cell
			// commits rather than cancels).
			//
			// Record the version we just saw in every branch. The worker re-reports
			// any file whose stamp differs from the one we publish, so a change the
			// user has not acted on used to be re-reported once a second forever --
			// and each report set session_dirty, rewriting session.txt and a full
			// backup of every dirty buffer, once a second, on an idle app.
			// disk_changed is the flag that remembers; disk_stamp only records what
			// we have already been told.
			if !watch_report_take(&app, d, c, &text) {continue}
			session_dirty = true
			if !c.stamp.ok {continue} // gone: there are no new bytes to re-read below
			// If what changed on disk was the active theme's file, re-apply it.
			// Only on a branch that actually took the new bytes: when
			// d.disk_changed is set the user's edits won.
			if !d.disk_changed {
				theme_reapply_if_active(&app, d.path)
				// And the keymap, for the same reason: editing keys.txt in another
				// editor while Newtpad has it open should take effect here too.
				keymap_reload_if_active(&app, d.path)
				// And the color rules, same reason again.
				rules_reload_if_active(&app, d.path)
				// And a language definition edited elsewhere while open here.
				langs_reload_if_active(&app, d.path)
				// And settings.txt (Settings ▸ Advanced ▸ Open settings file).
				settings_reload_if_active(&app, d.path)
			}
		}

		// Same rule as the watcher above: the update worker only reports, and
		// every decision about what to tell the user is made here, once per
		// frame, on the thread that owns the App.
		update_poll(&app, window)
		// A definition's rules that ran out of steps on a drawn line: say so once.
		langs_frame(&app)
		// THE QUESTION DIALOG'S ONE POINT PER FRAME: the answer
		// recorded this frame (a key, a click, or the driver's oracle) runs here,
		// after every input path that can ask and before the draw. Its run may
		// close or switch the active tab; `doc` is re-read on the next line.
		if question_active(&app) {
			question_pump(&app, window)
			rows, drawn, trows, srows = frame_doc_resync(&fdoc, &app, &text, window, app_active(&app), line_h, px, char_w)
		}
		window_close_settle(&app, window, owns_store)
		// The notice card's clock: the pause under the pointer, and the expiry.
		notice_tick(&app, notice_hovered(&app, window, &text))

		// Take whatever the search worker published since the last frame (and
		// restart it if an edit invalidated the results).
		doc = app_active(&app)
		tail_pin := doc.tail_follow && doc_tail_pinned(doc, &text)
		find_merge(doc)
		find_all_tick(&app) // Find in All Tabs: the other tabs' counts (find_all.odin)
		doc_tail_after_merge(doc, &text, tail_pin) // a pinned filter list follows its new rows
		// Rebuild a lex index an edit made stale, once the buffer has been still
		// for LEX_REBUILD_DEBOUNCE_MS (lex_index.odin). Never per keystroke.
		lex_index_frame(doc, app_now())
		// The HTML reader's one merge point (html_view.odin): a finished conversion
		// becomes the shadow, a first open converts its prefix, a stale one gets a
		// job. Before the scroll sync below, which places a re-derived reader.
		html_reader_frame(&app, doc, app_now(), &Html_Place{&gfx, &text, px, f32(window.width), f32(window.height), app.settings.split_frac, md_preview_drag})

		// Keep the caret on screen only when it moved on this tab this frame -- or
		// when something asked to reveal it, which a Find in All Tabs step does on
		// the tab it just switched to (find_merge's hop).
		if !doc_filtering(doc) && (app.active == active_before || doc.fsel.reveal) && (doc.cursor != cursor_before || doc.fsel.reveal) {
			doc_ensure_cursor_visible(doc, &text, rows, drawn)
		} else if filter_list_owns(doc) && app.active == active_before && (doc.fsel.caret != fcaret_before || doc.fsel.reveal) {
			// The filter view's branch: its own caret, its own rows. The
			// hidden document caret never scrolls this view.
			filter_ensure_caret_visible(doc, &text, rows, drawn)
		}
		// ...and clear of the find card (find_card_clear): after the view has
		// brought the match on screen, and only when the match moved or the card
		// changed size, so a match can still be scrolled under it by hand.
		if doc.find.active && doc.kind == .Text {
			fcv := find_card(doc, &text, f32(window.width), find_env(&app, doc))
			moved := doc.cursor != cursor_before || doc.fsel.reveal || doc.fsel.caret != fcaret_before || fcv.card != g_find_card_seen
			g_find_card_seen = fcv.card
			if moved && find_card_clear(doc, &text, fcv.card, px, char_w, f32(window.height)) {
				rows, drawn, trows, srows = frame_doc_resync(&fdoc, &app, &text, window, doc, line_h, px, char_w)
			}
		}
		doc.fsel.reveal = false
		// The one point per frame the filter's scroll position meets the layout:
		// a writer with no ^plat.Text (match auto-scroll, return, reload carry)
		// only bounds the row index loosely under wrap (doc_filter_max_top).
		filter_clamp_top(doc, &text, rows)

		// An open cell edit that has stopped sitting on its own cell commits, at
		// ONE point, after every path above that could have moved the view and
		// before the draw reads doc.table_edit_row. See table_edit_hold: the wheel
		// committed here already (and still does, inline, because it renormalizes
		// doc.top twice around its own scroll), but the scrollbar drag, the page
		// keys and a window resize did not -- the box and the caret stayed drawn
		// on a row that no longer held the bytes a commit would write.
		//
		// `trows`, the grid's own row budget, not `rows`: the resize half of the
		// check asks whether the edited row still fits under the sticky header,
		// which is exactly what table_visible_rows counts.
		//
		// Ahead of the title block below on purpose, so the dirty star appears on
		// the frame the commit happens rather than the one after it.
		//
		// TWO WAYS "once per frame, before the draw" IS NOT LITERALLY TRUE, both
		// of them one frame wide and neither able to misplace a write -- a commit
		// always targets [table_edit_s, table_edit_e), which this guard does not
		// choose. Recorded because the design rests on the phrase:
		//
		//   1. on_resize (below) calls render_frame straight from the window proc
		//      during a live resize drag, so the draw runs against its own freshly
		//      recomputed `trows` while this guard has not run at all. The next
		//      loop iteration runs it. During the drag the box can therefore be
		//      drawn one frame past the row budget that would have retired it.
		//   2. `trows` here is sampled near the top of the frame from the
		//      pre-dispatch window.height, px and active document, so a zoom, a
		//      tab switch or a bar toggle dispatched in the SAME frame hands this
		//      guard a stale budget -- again one frame, again self-correcting.
		//
		// Fixing either means moving the sample after dispatch (1) or teaching
		// on_resize the update phase (2). Neither is worth a data-safety guard's
		// complexity for a one-frame cosmetic lag; if the guard ever has to CHOOSE
		// a write target, both become real and must be fixed first.
		// The sorted grid's scroll normalization, immediately BEFORE the edit
		// guard: it can move doc.top, and the guard's whole job is to compare the
		// edited row's offset against where the view has finally settled. See
		// table_sort_snap for which routes write doc.top without knowing a
		// permutation exists.
		if doc.table && doc.kind == .Text {table_sort_snap(doc, trows)}
		if doc.table && doc.kind == .Text {table_edit_hold(doc, trows)}

		// Window title = [*]filename - Newtpad, set only when it changes.
		{
			@(static) last: [512]u8
			@(static) last_len: int
			tbuf: [512]u8
			title := fmt.bprintf(tbuf[:], "%s%s - Newtpad", "*" if doc_unsaved(doc) else "", doc_display_name(doc))
			if len(title) != last_len || string(last[:last_len]) != title {
				plat.window_set_title(window, title)
				copy(last[:], transmute([]u8)title)
				last_len = len(title)
			}
		}

		// 9.4's scroll sync, resolved at ONE point per frame, after every path
		// that could have moved either side and before the draw reads them.
		//
		// The editor is byte-anchored and the preview is pixel-anchored, so this
		// is a MAPPING, not the identity it used to be. doc.md_sync_top is the
		// doc.top the preview last mirrored: every path that moves the PREVIEW
		// writes it (md_preview_scroll), so a mismatch means the EDITOR moved --
		// a caret reveal, the page keys, its own wheel or scrollbar, a session
		// restore, or Ctrl+M turning the preview on -- and the preview re-anchors
		// to the block containing that line.
		//
		// It runs in Preview as well as Split, and that is what makes a restored
		// session, Ctrl+Home/End and the page keys all still move the preview
		// without any of them knowing it exists.
		// The blink phase for this frame, settled BEFORE the draw and from the same
		// clock reading the sleep above used, so the two cannot disagree about
		// which phase the frame is in.
		rc.caret_on = caret_blink_visible(time.duration_milliseconds(app_since(last_input)), caret_blinking(&app, window))

		md_preview_follow(&gfx, &text, doc, px, f32(window.width), f32(window.height), app.settings.split_frac)

		render_frame(&rc)
		if first_frame {
			first_frame = false
			perf_mark("start: FIRST PRESENT")
			plat.window_show(window) // see first_frame above: after the present, never before
			perf_mark("start: window_show")
			// About's Graphics line, and the one-time note when drawing is in
			// software. After the show: a note on a window
			// nobody can see yet would time out unread.
			gfx_about_set(&app, &gfx)
			gfx_software_note(&app, &gfx)
		}

		// The GPU went away (driver update, TDR, eGPU unplug, an RDP session
		// change), here or in a resize repaint. Every D3D object is invalid now.
		// Make them all again and keep going, the tabs as they are (owner decision
		// D3, device_recover); the next frame draws at once.
		if plat.gfx_is_lost(&gfx) {
			action := gfx_loss_decide(&gfx_losses, time.tick_now(), plat.gfx_software_requested())
			redraw_now = device_recover(&app, &gfx, &text, &quad_pipe, action)
		}
		// Recovery failed, or the device keeps failing: get the work onto disk
		// FIRST -- the session backups are the only copy of a dirty buffer -- then
		// say what happened, then leave. Present's result used to be discarded,
		// which left a permanently frozen window still holding every unsaved
		// buffer, with no message and no way to get the text back.
		if plat.gfx_is_lost(&gfx) {
			reason := plat.gfx_lost_reason(&gfx)
			app_settle_cell_edits(&app) // an open cell's text is unsaved work too
			// No question can be drawn, so every text that can be written is
			// (session_keep, forced), and the message looks at each tab itself
			// (device_lost_text). owns_store, as the autosave below: a torn-off window owns a
			// store of its own, and `primary` skipped its save.
			session_keep(&app, owns_store, session_can_sweep, forced = true)
			saved := owns_store && session_save(&app, session_can_sweep)
			tail := device_lost_text(&app, owns_store, saved)
			plat.message_error(window.hwnd, fmt.tprintf("Newtpad has to close because %s.\n\n%s", reason, tail))
			break
		}

		// A read of a file source may have been refused during this frame's
		// draw/search (the file changed underneath it, an I/O error): the
		// document reacts -- reload if clean, src_damaged if dirty and unpinned
		// (doc_source_fault). Next frame draws that.
		if doc_fault_pending(doc) {
			doc_recover_from_fault(doc)
			fmt.eprintln("Newtpad: file changed on disk mid-read; showing a recovered copy")
		}
		// The pin: every tab with unsaved edits over a file
		// source gets its original copied to a private spool -- background tabs
		// too. A no-op for memory documents. Never changes the tab.
		for d in app.docs {if d != nil {doc_pin_poll(d)}}

		// Autosave the session once input has settled (primary instance only) --
		// and, while typing never settles, at least every SESSION_SNAPSHOT_MAX_S
		// after the first unsaved input: a session of
		// continuous typing otherwise never snapshots, and a crash or a killed
		// process loses all of it. The interval stretches to 100x the last
		// snapshot's own cost, so a forced one never takes more than 1% of the
		// time (a 128 MB dirty buffer, the backup cap, costs ~100 ms).
		if session_dirty && !dirty_tracked {
			dirty_tracked = true
			dirty_since = app_now()
		}
		overdue := time.duration_seconds(app_since(dirty_since)) > max(SESSION_SNAPSHOT_MAX_S, 100 * last_snapshot_s)
		if owns_store && autosave_due(session_dirty, time.duration_seconds(app_since(last_input)), overdue || save_now, sched, time.tick_now()) {
			save_now = false
			t_snap := time.tick_now()
			session_retry_pinned() // a backup no tab took: moved when it can be
			// Each failing tab waits for its own retry time; every other tab is
			// written as usual.
			txt_ok := session_save(&app, session_can_sweep, now = t_snap)
			last_snapshot_s = time.duration_seconds(time.tick_since(t_snap))
			autosave_after(&sched, &app, txt_ok, time.tick_now())
			if txt_ok {
				session_dirty = false
				dirty_tracked = false
			}
		}
		if sched.txt_hold != {} {session_txt_held_flag(&app)}
		// The one card for failed backups, or its removal: every
		// frame, so a Save of the failing tab takes it down at once, not at the
		// next autosave. A loop over the tabs; no I/O.
		backup_notice_settle(&app)
		disk_remade_settle(&app)
		// Nothing failing any more (the user saved those tabs): no retry is due.
		if sched.retry_at != {} && !session_backup_failing(&app) {sched.retry_at = {}}
		when NEWTPAD_TESTS {
			if g_driver.on {
				// NAMED fields, every one: all eight are bools, so a positional
				// literal maps by order alone, and a latch inserted mid-struct but
				// appended here would read its neighbor's value and still compile.
				// A named literal silently zeroes a field it omits, so the assert
				// sits with the list -- grow Drag_Latches and this stops building
				// until the new latch is named here too.
				#assert(size_of(Drag_Latches) == 8, "a new Drag_Latches field must be named in the driver's frame-end hook")
				fdrags := Drag_Latches {
					vscroll     = scrollbar_drag,
					hscroll     = hscrollbar_drag,
					preview     = md_preview_drag,
					divider     = divider_drag,
					col_resize  = table_resize_col >= 0,
					menu_scroll = app.menu.scroll_drag,
					md_sel      = md_pdoc(app_active(&app)).md_sel_drag,
					filter_sel  = app_active(&app).fsel.drag,
				}
				drive_frame_end(&g_driver, &rc, Drive_Frame{session_dirty = session_dirty, drags = fdrags, sel_dragging = sel_dragging, block_alt = block_drag.alt, drawn = drawn, trows = trows})
			}
		}
		free_all(context.temp_allocator)
	}

	when NEWTPAD_TESTS {if g_driver.on {drive_end(&g_driver)}}
	perf_mark("exit: loop exited (WM_CLOSE)")
	// Off screen first, then do the teardown. See window_hide.
	plat.window_hide(window)
	// ...and no longer the primary's window: it is hidden, not destroyed, and a
	// process that hangs from here on must not take a later launch's hand-over.
	plat.instance_unmark_primary(window)
	// A question still queued (the loop can end without reaching the pump: the GPU
	// lost, a break) takes its safe answer: none runs on the way out (question.odin).
	question_drop_all(&app)
	// The window is going: an open grid cell commits into its buffer so the hot-exit
	// write below carries it (table_edit_settle). Unconditional -- a window that does
	// not own the store has nothing to persist to, and the commit costs nothing.
	app_settle_cell_edits(&app)
	// Hot exit: the open tabs, and every unsaved text. The gate has done this for a
	// window with unsaved text; again here for the ways out that do not pass it, and
	// because it costs a session.txt and nothing for a text that is already written.
	if owns_store {
		session_retry_pinned()
		session_save(&app, session_can_sweep) // hot-exit: persist tabs + unsaved buffers
	}
	// The store itself stays on disk -- the save above is what makes closing a
	// torn-off window safe -- and only the lock is dropped, which is what tells the
	// next primary it may adopt these tabs. See session_release_window_store.
	session_release_window_store()
	session_release_main_store()
	perf_mark("exit: session_save")
	// The user's work is on disk. What is left is the teardown in the defers above
	// (thread joins in app_destroy, watcher_stop, the device): if any of it hangs,
	// the watchdog ends the process after EXIT_WATCHDOG_MS. The hard exit at the top
	// of main covers what comes after the defers.
	plat.exit_watchdog_start()
	when NEWTPAD_TESTS {plat.exit_test_hang("teardown")} // exittest.py's hang, on an env variable only
}

// THE FRAME'S `doc` IS ONLY VALID UNTIL SOMETHING CAN CLOSE A TAB. The loop
// captures the active document once, near its top, and every consumer below
// reads and WRITES through that pointer -- doc.top on the wheel, the selection,
// the scrollbars. Anything that can close, tear off or switch the active tab
// frees or retires that box, so each such phase hands back the document the
// rest of the frame must use, and is @(require_results) so a caller cannot run
// the phase and keep the old pointer by accident.
//
// The key loop learned this first (Ctrl+W, see its comment). The mouse paths did
// not: a middle-click on the active tab freed it inside tabs_hit_test, and the
// same frame's wheel tick -- the wheel IS the middle button on most mice --
// then walked the freed piece tree in doc_scroll and stored doc.top into the
// freed box. That is GitHub issue #1's stack (read_rec <- pt_line_start_cap <-
// eff_prev_row <- doc_scroll <- the wheel branch), audit 2026-12-09 CRASH-01.

// The tab strip's turn: clicks on tabs, the close glyph, a middle-click close,
// the + button, an in-progress reorder and the tear-off on release. Returns
// the active document AFTER all of it.
@(require_results)
frame_tab_strip :: proc(app: ^App, window: ^plat.Window, text: ^plat.Text) -> ^Document {
	if window.mouse_pressed {app.kbd_tab_focus = false} // a click is not keyboard focus
	tabs_hit_test(app, window, text)
	// An in-progress tab reorder follows the cursor and ends on release.
	if app.tab_drag {
		if window.mouse_down {
			tabs_drag_update(app, window, text)
		} else {
			// Released OUTSIDE the window: tear the tab off into one of its
			// own. Checked here, on the release, rather than inside
			// tabs_drag_update -- the drag itself must keep reordering right up
			// to the moment the button comes up, so that dropping the tab back
			// inside is an ordinary reorder and the way to change your mind.
			if app.tab_drag_moved && tabs_drag_outside(window) {tab_detach(app, window)}
			app.tab_drag = false
			app.tab_drag_moved = false
		}
	}
	return app_active(app)
}

// Every command the frame loop runs goes through here, for the same reason: a
// command can close the active tab (Close Tab, Close Others from a menu, a
// status cell or a find-bar button tomorrow), and command_dispatch derives its
// own document and returns nothing. Returns the active document afterwards.
@(require_results)
frame_command :: proc(cmd: Command_Id, ev: plat.Key_Event, app: ^App, window: ^plat.Window, text: ^plat.Text, rows: int) -> ^Document {
	when NEWTPAD_TESTS {if g_driver.on {drive_note_command(&g_driver, app, cmd)}}
	command_dispatch(cmd, ev, app, window, text, rows)
	return app_active(app)
}

// A row picked off a menu with the mouse, for the same reason as frame_command
// (Close Tab is a menu row): through menu_run_pick -- the one route from a row to
// its command, shared with Enter -- which closes the menu and re-imposes a context
// menu's captured target before an .Active command runs. Returns the active
// document afterwards. stalefocustest holds every menu pick in this file to
// `doc = frame_menu_command(`.
@(require_results)
frame_menu_command :: proc(it: Menu_Item, app: ^App, window: ^plat.Window, text: ^plat.Text, rows: int) -> ^Document {
	// Recorded like frame_command's: the driver's `dispatched` is every command the
	// frame ran, and a menu pick used to reach it through frame_command.
	when NEWTPAD_TESTS {if g_driver.on && it.cmd != .None {drive_note_command(&g_driver, app, it.cmd)}}
	menu_run_pick(app, it, {}, window, text, rows)
	return app_active(app)
}

// Where a right press below the tab strip goes. PURE, so pressroutetest can hold
// the whole truth table without a window; frame_context_press is its one caller.
// The left button's decision is press_route's and is not shared: a right press
// starts no drag and touches no latch, so the two answer different questions.
Ctx_Press :: enum u8 {
	None, // not ours (the tab strip and the menu bar read their own)
	Swallow, // consumed, no menu: the status bar, the find fields, an overlay, a held left button
	Editor,
	Gutter,
	Filter, // the filter list's menu (filter_ctx_items)
	Preview,
	Table_Cell, // the grid cell's menu (table_cell_ctx_items)
	Table_Header,
}

ctx_press_route :: proc(
	is_text, table: bool,
	md_mode: Md_Mode,
	filter_owns, overlay, left_down, gutter_on: bool,
	mx, my, chrome_top, rows_top, content_bottom, gutter_clip_x, ed_right: f32,
	on_header: bool,
) -> Ctx_Press {
	if my < chrome_top {return .None}
	// A right press while the left button is held is ignored: a drag is a gesture
	// in progress, and a menu dropped over it would strand the drag's latch.
	if left_down {return .Swallow}
	// Painted over the content (the history panel; a menu still up): hit-testing
	// this point against the document would read a coordinate in the wrong space.
	if overlay || !is_text {return .Swallow}
	// The status bar: no menus on status cells.
	if my >= content_bottom {return .Swallow}
	if table {
		if on_header {return .Table_Header}
		if my < rows_top {return .Swallow}
		return .Table_Cell
	}
	// The find bar and the filter banner sit between the chrome and the rows: no
	// menus on find fields.
	if my < rows_top {return .Swallow}
	switch md_mode {
	case .Preview:
		return .Preview
	case .Split:
		if mx >= ed_right {return .Preview}
	case .Off:
	}
	if filter_owns {return .Filter}
	if gutter_on && mx < gutter_clip_x {return .Gutter}
	return .Editor
}

// THE ONE READER of mouse_right_pressed below the tab strip (stalefocustest holds
// main.odin to it). Routes the press, applies the surface's press rule to the
// selection, captures the Menu_Target, opens the menu at the pointer.
//
// It never touches mouse_down or a Drag_Latches latch: a right press starts no
// drag, and clearing persistent button state here is how the grid's scrollbar
// once froze mid-drag.
frame_context_press :: proc(app: ^App, gfx: ^plat.Gfx, text: ^plat.Text, window: ^plat.Window, doc: ^Document, px, char_w: f32, drawn, trows: int) {
	if !window.mouse_right_pressed {return}
	window.mouse_right_pressed = false
	app.footer.focus, app.focus = false, {} // any press gives the keyboard back from the footer and the title row
	if doc == nil {return}
	mx, my := f32(window.mouse_x), f32(window.mouse_y)
	W, H := f32(window.width), f32(window.height)
	is_text := doc.kind == .Text
	hcol, on_header := 0, false
	if is_text && doc.table {hcol, on_header = table_header_cell_at(doc, char_w, W, mx, my, px)}
	top, bot := doc_content_box(doc, H)
	overlay := menu_is_active(app) || app.palette.active || (app.history.open && mx >= W - HISTORY_W - SCROLLBAR_W)
	// The find card covers the text it floats over: a right press on it is the
	// card's (no menu), exactly as a left press is (frame_find_press).
	if is_text && doc.find.active && ui.find_card_eats(find_card(doc, text, W, find_env(app, doc)).L, mx, my) {overlay = true}
	// ...and so is the notice card.
	if nh, _ := ui.notice_hit(notice_layout_for(app, text, W, H), mx, my); nh != .None {overlay = true}
	route := ctx_press_route(
		is_text, doc.table, doc.md_mode,
		filter_list_owns(doc), overlay, window.mouse_down, GUTTER.on && !GUTTER.filter,
		mx, my, CHROME_TOP, top, bot, GUTTER.clip_x, doc_editor_right(doc, W, app.settings.split_frac),
		on_header,
	)
	#partial switch route {
	case .None, .Swallow, .Filter:
	case:
		find_give_text_keys(doc) // as a left press there
	}
	switch route {
	case .None, .Swallow:
	case .Table_Header:
		menu_open_target(app, table_header_menu_items, mx, my, menu_header_target(app, hcol))
	case .Table_Cell:
		// A cell open for editing is SETTLED first -- the pending-edit rule: what the
		// menu acts on is what is on screen, committed -- and the target is
		// captured after, so a commit that moved bytes or reordered rows is already
		// in it. A refused cell (continuation row, capped row, open quote) still gets
		// the menu: Copy Cell and Copy Row act on what it shows.
		//
		// WHICH cell is read BEFORE the settle: a commit clears table_widths (the
		// columns re-fit next frame), so after it there is no column layout to
		// hit-test -- the frame the user pressed on is the geometry. Then the slot
		// must still hold the same row: a commit that shifted bytes moves its start
		// by the splice's delta, and one that re-sorted the row elsewhere leaves a
		// DIFFERENT record in the slot -- no menu, rather than a menu on a row the
		// user did not press.
		r, col, under := table_cell_under(doc, mx, my, px, char_w, trows, W)
		if !under {break}
		p0, _ := table_row_start(doc, r)
		at, len0 := doc.table_edit_s, doc.pt.length
		was_editing := doc.table_editing
		table_edit_settle(doc)
		if was_editing {
			want := p0 if p0 <= at else p0 + (doc.pt.length - len0)
			if p, ok := table_row_start(doc, r); !ok || p != want {break}
		}
		tg, ok := menu_cell_target(doc, r, col)
		if !ok {break}
		menu_open_target(app, table_cell_ctx_items, mx, my, tg)
	case .Filter:
		// filter_target_at: the producer the left Place reads (frame_filter_select),
		// so the right press and the left one name one byte under one pointer. Inside
		// the live filter selection keeps it; outside places the FILTER caret there
		// and gives the list the keys, exactly as a left Place does. The document
		// caret is hidden and stays where it is.
		ft := filter_target_at(doc, text, mx, my, px, char_w, drawn)
		if !ft.ok {break} // below the last row, the banner: nothing to name
		if !ft.in_sel {filter_sel_set(doc, ft.off, false)}
		doc.fsel.focus = true
		doc.fsel.reveal = true
		tg := menu_filter_target(doc, ft)
		if ft.has_link {menu_target_link(app, &tg, ft.link.text, ft.link.link)}
		menu_open_target(app, filter_link_ctx_items if tg.has_link else filter_ctx_items, mx, my, tg)
	case .Preview:
		// Inside the preview's selection: keep it. Outside: collapse to the press.
		pd := md_pdoc(doc) // the preview's Document: the HTML reader's shadow, or doc
		pos, pok := md_preview_pos_at(gfx, text, pd, px, W, H, app.settings.split_frac, mx, my)
		if !pok {break}
		inside := false
		if lo, hi, sok := md_sel_range(pd); sok {inside = !md_pos_less(pos, lo) && !md_pos_less(hi, pos)}
		if !inside {
			md_sel_clear(pd)
			pd.md_sel_a, pd.md_sel_b, pd.md_sel_on = pos, pos, true
		}
		tg := Menu_Target{surface = .Preview, doc_gen = doc.gen, epoch = doc.offset_epoch, v = Preview_Target{a = pd.md_sel_a, b = pd.md_sel_b, on = pd.md_sel_on, html_gen = html_gen(doc)}}
		// A link under the press: md_preview_link_at, the producer the underline,
		// the hand cursor and the Ctrl+click read.
		// Not the HTML reader's placeholder action: it is no link, and has nothing to
		// open or copy.
		if h, found := md_preview_link_at(gfx, text, pd, px, W, H, app.settings.split_frac, mx, my); found && h.action == .None {menu_target_link(app, &tg, h.text, h.link)}
		menu_open_target(app, preview_link_menu_items if tg.has_link else preview_menu_items, mx, my, tg)
	case .Editor:
		off := doc_pos_at(doc, text, i32(mx), i32(my), px, char_w, drawn)
		// Inside the selection -- a live column rectangle counts -- keeps it, so
		// Copy copies what was selected. Outside moves the caret to the press, the
		// way every editor's right-click does, so Paste lands where it was asked.
		inside := false
		if block_active(doc) {
			ls := base.pt_line_start(&doc.pt, off)
			cell := line_cell_col(doc, text, ls, off)
			olo, ohi, clo, chi := block_bounds(doc)
			inside = ls >= olo && ls <= ohi && cell >= clo && cell <= chi
		} else {
			lo, hi := doc_sel_range(doc)
			inside = lo < hi && off >= lo && off <= hi
		}
		if !inside {
			if block_active(doc) {block_clear(doc)}
			md_sel_clear(md_pdoc(doc))
			doc.cursor, doc.anchor = off, off
		}
		tg := menu_editor_target(doc, off)
		// A link or file path under the press: links_hit over links_layout, the
		// pair the underline and the Ctrl+click read -- no second detection.
		if h, found := links_hit(links_layout(doc, text, drawn), px, char_w, mx, my); found {menu_target_link(app, &tg, h.text, h.link)}
		menu_open_target(app, editor_link_ctx_items if tg.has_link else editor_ctx_items, mx, my, tg)
	case .Gutter:
		off := doc_pos_at(doc, text, i32(mx), i32(my), px, char_w, drawn)
		ls := base.pt_line_start(&doc.pt, off)
		// The line's number was clicked: select the line -- unless
		// a selection already covers it, which is kept so Copy takes all of it.
		lo, hi := doc_sel_range(doc)
		if block_active(doc) || !(lo < hi && lo <= ls && ls < hi) {
			doc_select_line_at(doc, off)
			md_sel_clear(md_pdoc(doc))
			// Caret at the clicked line's START, the selection running to the next
			// line: the same range doc_select_line_at chose, ending where a reader
			// would say the line is.
			doc.anchor, doc.cursor = doc.cursor, doc.anchor
		}
		tg := Menu_Target{surface = .Gutter, doc_gen = doc.gen, epoch = doc.offset_epoch, v = Gutter_Target{line_start = ls, anchor = doc.anchor, cursor = doc.cursor}}
		menu_open_target(app, gutter_ctx_items, mx, my, tg)
	}
}

// The keyboard's context menu (Apps): the active surface's menu, opened from the
// keyboard -- its first row pre-armed -- at where the caret is DRAWN
// (doc_caret_point, doc_draw's own producer), on the selection as it stands.
// The filter list's menu opens at the FILTER caret (doc_caret_point draws through
// doc_view_caret, which is the filter caret there); the grid's at the cell being
// edited, settled first -- with no cell open the grid has no keyboard position,
// so nothing opens.
context_menu_key :: proc(app: ^App, t: ^plat.Text, w: ^plat.Window) {
	doc := app_active(app)
	rc := active_render_ctx
	if doc == nil || doc.kind != .Text || w == nil || rc == nil {return}
	W, H := f32(w.width), f32(w.height)
	if doc.md_mode == .Preview {
		x0, _, ytop, _, ok := md_pane_box(doc, W, H, app.settings.split_frac)
		if !ok {return}
		pd := md_pdoc(doc)
		tg := Menu_Target{surface = .Preview, doc_gen = doc.gen, epoch = doc.offset_epoch, v = Preview_Target{a = pd.md_sel_a, b = pd.md_sel_b, on = pd.md_sel_on, html_gen = html_gen(doc)}}
		menu_open_target(app, preview_menu_items, x0 + sx(8), ytop + sx(8), tg, true)
		return
	}
	if doc.table {
		if !doc.table_editing {return}
		r, col, line := doc.table_edit_row, doc.table_edit_col, doc.table_edit_line
		// The column's x BEFORE the settle: a commit clears table_widths.
		x := table_gutter_w()
		for c in table_cols_layout(doc, rc.char_w, W) {if c.c == col {x = max(x, c.x)}}
		table_edit_settle(doc)
		// A commit that re-sorted moved the line out of that visible row: there is
		// no honest cell to point at, so no menu rather than the row now there. (The
		// row's own start never moves: the splice is inside it.)
		if p, ok := table_row_start(doc, r); !ok || p != line {return}
		tg, ok := menu_cell_target(doc, r, col)
		if !ok {return}
		menu_open_target(app, table_cell_ctx_items, x, table_row_rect_y(rc.px, r) + table_row_h(rc.px), tg, true)
		return
	}
	if filter_list_owns(doc) {
		ft := filter_target_caret(doc, t, rc.px, rc.char_w, doc_drawn_rows(doc, H, rc.line_h))
		if !ft.ok {return} // no filter caret: nothing to point at
		x, y, ok := doc_caret_point(doc, t, rc.px, rc.char_w, doc_drawn_rows(doc, H, rc.line_h))
		if !ok {
			top, _ := doc_content_box(doc, H)
			x, y = GUTTER.clip_x, top + rc.px
		}
		doc.fsel.focus = true
		menu_open_target(app, filter_ctx_items, x, y - rc.px + line_height(rc.px), menu_filter_target(doc, ft), true)
		return
	}
	x, y, ok := doc_caret_point(doc, t, rc.px, rc.char_w, doc_drawn_rows(doc, H, rc.line_h))
	if !ok {
		// The caret is scrolled off: the top-left of the text, not off screen.
		top, _ := doc_content_box(doc, H)
		x, y = GUTTER.clip_x, top + rc.px
	}
	// Below the caret's row: row_baseline_y is the baseline, `px` above it is the
	// row's top, and the row is line_height tall.
	menu_open_target(app, editor_ctx_items, x, y - rc.px + line_height(rc.px), menu_editor_target(doc, doc.cursor), true)
}

// A Ctrl+click on a link. Not a use-after-free risk -- link_follow never closes
// a tab -- but a link to a text file goes through app_open_path and SWITCHES
// tabs, after which the rest of the frame would act on the old document. Same
// shape, same cure: hand back the active one.
@(require_results)
frame_link_follow :: proc(app: ^App, text: ^plat.Text, window: ^plat.Window, doc: ^Document, s: string, l: Link) -> ^Document {
	link_follow(app, text, window, doc, s, l)
	return app_active(app)
}

// The per-document numbers the frame computes from the active document before
// any input is handled: the row budgets, and the mutating updates (top inset,
// gutter, view_cols/view_rows, the h_scroll clamp) that have to be current for
// that document's hit-tests. They used to be computed once, at the top, so a
// frame whose input SWITCHED tabs then hit-tested and scrolled the new document
// with the old one's rows, inset and column budget for the rest of that frame.
//
// frame_doc_resync recomputes only when the active document is not the one the
// numbers were taken from -- pointer AND gen, because a tab closed and a scratch
// opened in the same frame can come back from new() at the very same address.
// Called once at the top (fd zero, so it always computes) and again after every
// phase that can change the active document.
//
// ...or its TOP INSET, which moves the row grid's origin and so the row count:
// Ctrl+L shows the filter banner, Ctrl+F/Ctrl+H the find bar. Keyed on the
// document alone, a frame that toggled the filter clamped the filter view's
// scroll against the full document's row count, a row too many -- a Ctrl+L
// return saved at the bottom came back one row higher.
Frame_Doc :: struct {
	doc:                       ^Document,
	gen:                       u64,
	inset:                     f32, // the top inset the numbers were taken under
	rows, drawn, trows, srows: int,
}

frame_doc_resync :: proc(fd: ^Frame_Doc, app: ^App, text: ^plat.Text, window: ^plat.Window, doc: ^Document, line_h, px, char_w: f32) -> (rows, drawn, trows, srows: int) {
	inset := doc_top_inset(doc) // doc_update_top_inset's TOP_INSET, before it is set
	if fd.doc != doc || fd.gen != doc.gen || fd.inset != inset {
		fd.doc = doc
		fd.gen = doc.gen
		fd.inset = inset
		// The filter banner (Ctrl+L) insets the content top; set it before any
		// row math so the rows, hit-test and count agree.
		doc_update_top_inset(doc)
		// Two row budgets, and which one a consumer gets is load-bearing.
		//
		// `rows` is the FULLY visible count: everything that reasons about
		// reachability takes it -- the scroll clamp, the page keys, the wheel,
		// doc_filter_max_top, doc_max_hscroll -- so paging never advances by a
		// sliver.
		//
		// `drawn` adds the partial last row, and goes to the DRAW and the
		// HIT-TEST. A half-visible line is on screen, so it must be
		// clickable; before this there was a full row's worth of dead space at
		// the bottom of the viewport (the owner, live use). See doc_drawn_rows.
		//
		// doc_ensure_cursor_visible takes BOTH: `drawn` decides whether the
		// caret already counts as on screen (it must agree with doc_pos_at, or
		// a click on the partial row scrolls the view out from under itself --
		// that was a live regression, not a hypothetical); `rows` still decides
		// where the caret lands once an actual scroll is needed, so it parks on
		// the last WHOLLY visible row rather than the partial one.
		//
		// The GRID view takes NEITHER. It used to take `rows`, on the reasoning
		// that "table_draw has its own header/row geometry, and splitting a
		// layout this task does not otherwise touch is how the two halves of a
		// widget end up one row apart" -- but the design's geometry is now genuinely
		// different (a 30px sticky header band above 26px rows, neither of them
		// the editor's line_height), so `rows` over-counts the grid outright.
		// Over-counting is not benign in either direction it reaches: it feeds
		// doc_scroll's clamp, so doc_max_top would stop the wheel short of the
		// last line, and it bounds the CELL HIT-TEST, so a press in the dead
		// strip below the last drawn row would resolve to a row and start editing
		// it. `trows` is the grid's budget, from the same producer table_draw
		// positions its rows with.
		fd.rows = doc_visible_rows(doc, f32(window.height), line_h)
		fd.drawn = doc_drawn_rows(doc, f32(window.height), line_h)
		fd.trows = table_visible_rows(doc, f32(window.height), px)
		// The vertical scroll model's count: `trows` in the grid, `rows`
		// everywhere else. Equal to `rows` for every non-grid document, so this
		// changes nothing outside table view -- see doc_scroll_rows for why the
		// scrollbar, its drag and the wheel cannot be allowed to differ.
		fd.srows = doc_scroll_rows(doc, f32(window.height), line_h, px)
		// Usable content width in cells (word wrap breaks here).
		doc_update_gutter(doc, char_w, app.settings.gutter) // before view_cols: the gutter narrows the text
		doc.view_cols = doc_view_cols(doc_editor_right(doc, f32(window.width), app.settings.split_frac), char_w, doc_wraps(doc))
		doc.view_rows = fd.rows
		// The width just changed under the anchor (gutter toggle, resize, zoom):
		// keep the same text at the top and the caret on screen.
		doc_reanchor_view(doc, text, fd.rows, fd.drawn)
		// Horizontal scroll: clamp to real content, then mirror into H_SCROLL for
		// this frame so the whole frame's column geometry agrees. This is the
		// one call per frame to the MUTATING scan (doc_update_max_hscroll) --
		// it runs here, in the update phase, before render_frame, so every
		// later read this frame (the wheel below, hscroll_model, the draw) can
		// use the pure doc_max_hscroll and see a value already current for
		// this frame without re-scanning or mutating from the draw path. (Once
		// more on a frame that switched tabs: the new document's own scan.)
		doc.h_scroll = clamp(doc.h_scroll, 0, doc_update_max_hscroll(doc, text, fd.rows))
		doc_update_hscroll(doc)
	}
	return fd.rows, fd.drawn, fd.trows, fd.srows
}

// The frame's mouse-wheel phase, lifted out of the loop verbatim so a headless
// mode can reach it. `doc` MUST be the active document as it stands now, after
// the tab strip and every command dispatched this frame: this writes doc.top
// (doc_scroll), and a stale pointer here is a write into a freed box -- the
// shape of GitHub issue #1 (audit 2026-12-09, CRASH-01). The caller gets that
// pointer from frame_tab_strip / frame_command, never from a capture made
// earlier in the frame.
frame_wheel :: proc(app: ^App, gfx: ^plat.Gfx, text: ^plat.Text, window: ^plat.Window, doc: ^Document, px, char_w: f32, rows, trows: int) {
	// The wheel scrolls even with Ctrl held: Ctrl is the link-highlight modifier,
	// so Ctrl+wheel is how you scroll through a document while its links are lit.
	// Zoom lives on the keyboard instead (Ctrl+= / Ctrl+- / Ctrl+0) and Settings.
	// An open dropdown takes the wheel before the document does -- it is on top
	// of the content and the pointer is over it. Without this the list under the
	// cursor sat still while the file behind it scrolled.
	if window.scroll_delta != 0 && menu_wheel(app, text, int(window.scroll_delta), f32(window.width), f32(window.height)) {
		window.scroll_delta = 0
	}
	if window.scroll_delta != 0 {
		// The preview pane scrolls in PIXELS (9.1 item 4). Dispatch is by PANE,
		// not by mode -- md_pane_owns, the same producer the link hit-test uses
		// -- so in Split the wheel over the left half still moves the editor's
		// rows and the wheel over the right half moves the preview's pixels,
		// each carrying the other along by block.
		if doc.kind == .Text && doc.md_mode != .Off && md_pane_owns(doc, f32(window.width), f32(window.height), app.settings.split_frac, f32(window.mouse_x)) {
			if c, ok := md_scroll_ctx(gfx, text, md_pdoc(doc), px, f32(window.width), f32(window.height), app.settings.split_frac); ok {
				md_preview_scroll(doc, &c, text, md_scroll_px(&c, c.doc.md_top, f32(window.scroll_delta) * md_wheel_px(&c)), rows)
			}
		} else if doc.table {
			if doc.table_editing {table_edit_commit(doc)} // rows shift underfoot
			if plat.key_shift_down() { // Shift+wheel pans the grid horizontally
				// FOUR CELLS a notch, in pixels, which is the same distance the
				// text view's Shift+wheel moves (`* 4` on doc.h_scroll, which is
				// measured in cells). It used to be ONE COLUMN a notch, and with
				// columns laid out at their content width that was a jump of
				// wildly varying size -- 8 cells here, 40 there -- which is half
				// of what the owner reported as the scroll "snapping" (v0.34.1). A
				// notch is now the same distance wherever it is taken.
				step := int(char_w * 4 + 0.5)
				doc.table_hscroll_px = clamp(doc.table_hscroll_px + window.scroll_delta * step, 0, table_max_scroll_x(doc, char_w, f32(window.width)))
			} else {
				// Normalized through table_data_start on BOTH sides of the
				// scroll, because the header is sticky and therefore owns line
				// 0: doc.top == 0 and doc.top == <start of line 1> are the same
				// scroll position, so without the leading normalize the first
				// notch off the top of a freshly-opened CSV moves doc.top from
				// one to the other and renders an identical frame -- a wheel
				// notch that visibly does nothing. Without the trailing one the
				// last notch back up does the same in reverse. Same producer the
				// draw and the hit-test read, so no third opinion about which
				// line is the first data row.
				if s, sok := table_data_start(doc); sok {doc.top = s}
				doc_scroll(doc, text, window.scroll_delta, trows)
				if s, sok := table_data_start(doc); sok {doc.top = s}
			}
		} else if doc.filter {
			// Stop at the point the list underfills the screen, rather than
			// letting the last line scroll to the top over empty rows.
			filter_scroll(doc, text, window.scroll_delta, rows) // visual rows (F7)
		} else if plat.key_shift_down() && !doc_wraps(doc) {
			// Shift+wheel pans horizontally (no-op when wrapping — nothing runs
			// off the edge then). A few cells per notch, clamped to real content.
			doc.h_scroll = clamp(doc.h_scroll + window.scroll_delta * 4, 0, doc_max_hscroll(doc))
		} else {
			doc_scroll(doc, text, window.scroll_delta, rows)
		}
		window.scroll_delta = 0
	}
}

// Everything render_frame needs; built once in main and handed to the resize
// callback via the window so a live resize can repaint.
Render_Ctx :: struct {
	gfx:                ^plat.Gfx,
	text:               ^plat.Text,
	quads:              ^plat.Quad_Pipeline,
	app:                ^App,
	window:             ^plat.Window,
	px, char_w, line_h: f32,
	// The caret's blink phase for THIS frame, computed once in the loop and read
	// by the draw. Not recomputed down there, deliberately: the loop shortens its
	// own sleep to the next phase change, and if the two derived the phase
	// separately from a clock they would be sampling it at different instants --
	// the loop deciding to wake for a change the draw had already drawn, or the
	// reverse. One value, produced once, consumed twice.
	caret_on:           bool,
}

// Horizontal scrollbar geometry (pixels). One producer, consumed by the draw in
// render_frame and the drag hit-test in the main loop, so the drawn track and the
// clickable track cannot disagree. Shown only in the plain view when a visible
// line overflows the viewport.
//
// Hearth batch 9c: the geometry is ui.scrollbar_layout's (S); the fields below
// are the same numbers under the names the drag and the tests read. y and h
// are the THUMB's (what is drawn); the hit area is S.lane.
Hbar :: struct {
	using S:                         ui.Scrollbar,
	track_x, track_w, y, h, thumb_x, thumb_w: f32,
}

// Which FIELD the horizontal scrollbar pans. There is more than one answer,
// which is the whole bug this type exists to close: the text view scrolls
// doc.h_scroll, the grid scrolls doc.table_hscroll_px, and Preview has no
// horizontal axis at all. The bar used to compute its range from
// doc_max_hscroll unconditionally, i.e. from the widest source-text line, and
// to write doc.h_scroll on drag. In the grid that meant a bar that appeared
// (source lines are long), dragged, and moved nothing, because table_draw never
// reads H_SCROLL. Markdown Preview was the same, with no pan axis at all.
//
// Resolving it here once, and having the geometry, the drag and the draw all
// ask, is the project rules "one layout per widget" applied to the question "which
// number am I scrolling?".
//
// THE TWO KINDS NO LONGER DISAGREE ABOUT UNITS, and that distinction is the
// v0.34.1 fix. `.Columns` used to mean the grid panned by column INDEX while its
// thumb was sized by a column COUNT, and the two only agree when every column is
// the same width -- so the thumb changed size as it moved and a notch jumped a
// whole column. The grid pans in pixels now, like every other view, and what is
// left in this enum is purely the destination field. Deleting the kind outright
// was considered and rejected: `.Cells` writes doc.h_scroll, which the grid must
// NOT touch (doc.odin zeroes h_scroll for read-only views precisely so a
// document panned in text view does not arrive in the grid pre-scrolled), so a
// shared kind would need a shared field. The unit disagreement is gone; the
// field difference is real.
//
// Nothing in Hscroll, hscrollbar_geo or hscrollbar_pos_at knows which unit it
// holds -- pos/max/span are a linear offset, a bound and a visible span, and the
// thumb is a ratio of them. That is why the grid's switch to pixels needed no
// change below this line.
Hscroll_Kind :: enum u8 {
	None, // wrapped, filtered, or a view that lays out to fit (Preview, Split)
	Cells, // plain text view: doc.h_scroll, in cells
	Grid_Px, // grid view: doc.table_hscroll_px, in pixels
}

Hscroll :: struct {
	kind:     Hscroll_Kind,
	pos, max: int, // current and maximum offset, in this kind's unit
	span:     int, // how much is visible in the same unit; sizes the thumb
}

// L8: `rows` was in this signature for symmetry with the
// vertical model, but neither branch below reads it -- the grid branch sizes
// its span from the pixel width, and the .Cells branch reads doc_max_hscroll,
// which doc_update_max_hscroll (the caller's job, once per frame) already
// measured against the actual row count. Removed rather than documented, since
// there was nothing to document.
hscroll_model :: proc(doc: ^Document, t: ^plat.Text, winw, char_w: f32) -> (m: Hscroll) {
	if doc == nil {return} // the filter view pans like the editor
	// The grid replaces the text pass entirely, so its axis is columns and the
	// widest source line is irrelevant to it.
	if doc.table && doc.kind == .Text {
		if len(doc.table_widths) == 0 {table_compute_widths(doc, t)} // idempotent; one-time sample
		if doc.table_cols == 0 {doc.table_cols = len(doc.table_widths)} // table_draw sets this, but not before frame 1
		m.max = table_max_scroll_x(doc, char_w, winw)
		if m.max <= 0 {return}
		m.pos = clamp(doc.table_hscroll_px, 0, m.max)
		// The pannable width, in the SAME unit as pos and max. That is the whole
		// of the second half of the owner's v0.34.1 report: this used to be
		// table_cols_fitting, a column COUNT, paired with a pos that was a column
		// INDEX, so hscrollbar_geo's `max + span` total was two units added
		// together and the thumb resized as it moved.
		m.span = max(1, int(table_view_w(winw)))
		m.kind = .Grid_Px
		return
	}
	// Preview lays markdown out to the pane width, so there is nothing to pan
	// horizontally; Split's editor half wraps for the same reason. (A markdown
	// TABLE wider than the pane is still clipped -- that is a separate problem
	// needing the table to scroll, not the pane. Tracked in the project notes 5.)
	if doc.kind == .Text && doc.md_mode != .Off {return}
	if doc_wraps(doc) {return}
	m.max = doc_max_hscroll(doc)
	if m.max <= 0 {return}
	m.pos = clamp(doc.h_scroll, 0, m.max)
	m.span = max(1, doc.view_cols)
	m.kind = .Cells
	return
}

// Write a new offset back to whichever field this view pans. The only writer
// the bar's drag uses -- so the drag cannot set a field the draw does not read.
hscroll_set :: proc(doc: ^Document, m: Hscroll, pos: int) {
	p := clamp(pos, 0, m.max)
	switch m.kind {
	case .Cells:
		doc.h_scroll = p
	case .Grid_Px:
		doc.table_hscroll_px = p
	case .None: // nothing to write; the bar is not shown
	}
}

// The bar's own thickness, at 96 DPI, and the procedure every consumer asks.
//
// A procedure rather than the literal it used to be because the GRID has to
// RESERVE this strip. In the text view the bar is an overlay -- it floats over
// the bottom of the last row, which is a sliver of a line the reader can scroll
// away from -- but the design's summary row is a permanent band pinned to the same
// bottom edge, so the two occupied the same 8px and the summary was painted
// under the bar (the owner, live use, v0.34.0). Neither is optional, so the summary
// yields: table_bottom_band_h reserves both out of the grid's row budget and
// takes this number from here rather than restating it. A second copy of `8`
// would put the reservation and the bar half a pixel apart at 125% and the
// overlap would come back one DPI scale at a time.
//
// Hearth batch 9c: the strip is the bar's LANE, 14 (the 8 px thumb, 3 from the
// bottom edge, and the same 3 above it), which is also its hit area -- so the
// summary row above it and the bar's own target do not share a pixel.
hscrollbar_h :: #force_inline proc() -> f32 {return SCROLLBAR_W}

hscrollbar_geo :: proc(doc: ^Document, winw, winh: f32, m: Hscroll) -> (b: Hbar) {
	if doc == nil || m.kind == .None || m.max <= 0 {return}
	track_x := TEXT_MARGIN_X
	track_w := winw - SCROLLBAR_W - TEXT_MARGIN_X
	if track_w <= sx(30) {return}
	bot := winh - doc_bottom_bar_h(doc)
	total := f32(m.max + max(1, m.span)) // full extent in this kind's unit
	b.S = ui.scrollbar_layout(
		{horizontal = true, lane = {track_x, bot - hscrollbar_h(), track_w, hscrollbar_h()}, edge = bot, size = f32(m.span) / total, frac = f32(m.pos) / f32(m.max)},
		scrollbar_metrics(),
	)
	b.track_x, b.track_w, b.thumb_x, b.thumb_w = b.track_lo, b.track_len, b.thumb_lo, b.thumb_len
	b.y, b.h = b.thumb.y, b.thumb.h
	return
}

// Map a thumb LEFT EDGE on the track to a horizontal scroll offset. The exact
// inverse of hscrollbar_geo's thumb_x, and kept beside it so the two stay
// consistent.
//
// It used to take the pointer x and subtract half the thumb width -- "thumb
// centered on the cursor" -- which silently made every drag frame a fresh
// center-on-the-pointer jump, so grabbing the thumb by its edge snapped it under
// the cursor and then refused to be dragged from where it was grabbed. The
// caller now subtracts the grab offset it latched at the press, so a rail click
// still centers (grab = half the thumb) and a thumb grab holds (grab = where you
// actually took hold of it).
// Every gesture that owns the pointer across frames. The read-only swallow must
// exclude all of them, and this struct exists so the list is one thing that can
// be tested rather than four `&&` clauses nobody re-reads.
//
// `md_sel` is the seventh: a selection being dragged across the preview
// (doc.md_sel_drag). It shipped with v0.62.0 WITHOUT being here, so the swallow
// zeroed mouse_down on the press frame that started the selection and every
// mouse selection in the preview ended zero-width on frame 2 -- the an earlier change/col_resize shape a third time.
//
// `filter_sel` is the eighth: a selection being dragged in the filter view
// (doc.fsel.drag, filter-selection spec). In Split a drag that crosses the
// divider is over the preview half, where `ro` would zero the held button and
// kill the drag on the crossing frame. It was added WITH its latch entry, its
// settle (frame_sel_settle), its activate-drop and its editor-branch exclusion,
// because each of the seven before it shipped missing one of those.
Drag_Latches :: struct {
	vscroll, hscroll, preview, divider, col_resize, menu_scroll, md_sel, filter_sel: bool,
}

// Should a read-only surface swallow this mouse event?
//
// The grid, a full Preview and the preview half of a Split take no caret, so a
// press that no scrollbar claimed is consumed. **But consuming means zeroing
// `window.mouse_down`, and that is persistent platform state** — set on
// WM_LBUTTONDOWN, cleared on WM_LBUTTONUP (`window.odin`). Zero it mid-gesture
// and the drag is dead until the next press, twice over: the latch above sees
// `!mouse_down` and clears itself, and WM_MOUSEMOVE only updates `mouse_x`
// while `mouse_down` is set, so the pointer stops moving too.
//
// That is exactly what shipped: `hscroll` was missing from this list while the
// other three were present, so dragging the grid's horizontal bar moved it on
// the press frame and froze — "it only moves when you click, not when you hold
// and drag" (the owner, live use, v0.17.1). It went unnoticed because the bar was
// dead in the grid until the fix immediately before it, and because in the
// plain text view `ro` is false so nothing is swallowed at all.
//
// `col_resize` (the design's drag-a-header-edge, 2026-07-31) is the fifth, and it was
// written without this list at first — the column moved on the press frame and
// then froze, the identical symptom, in the identical surface. The struct did
// its job: the bug was found by reading this comment, which is the argument for
// keeping the incident attached to the rule. The count is now pinned by an
// assertion in hscrolltest so a SIXTH latch cannot be added silently.
ro_surface_swallows :: proc(table: bool, md_mode: Md_Mode, in_preview_half: bool, d: Drag_Latches) -> bool {
	if d.vscroll || d.hscroll || d.preview || d.divider || d.col_resize || d.menu_scroll || d.md_sel || d.filter_sel {return false}
	return table || md_mode == .Preview || (md_mode == .Split && in_preview_half)
}

// What one mouse press over the content area MEANS, before anything acts on it.
//
// The preview's own half of the frame loop's press handling, lifted out on
// 2026-09-03 for the reason the project notes lifted `key_route` out: three preview
// bugs in a row have hidden in the frame loop, which is the one path this
// environment cannot execute, and each time the response was another headless
// test of a procedure the loop calls rather than of the loop's own decision.
// Instrumenting the fourth (NEWTPAD_PREVIEW_DIAG) does nothing about the fifth.
//
// So the DECISION is a pure function of its inputs and `pressroutetest` drives
// every combination of them. What stays in the loop is the ACTION -- resolving a
// pixel to an Md_Pos and writing the selection -- because that needs a device and
// a document, and because md_preview_pos_at is already covered by mdhittest.
//
// It takes no ^Document and no ^plat.Window on purpose: every gate is a scalar or
// a flag, so the whole truth table is reachable without building either.
Press_Action :: enum u8 {
	None, // nothing to do; the swallow below may still consume the press
	Sel_Start, // begin a preview selection at (mx, my)
	Sel_Extend, // drag it to (mx, my)
}

Press_Route :: struct {
	// Does the read-only surface consume this event? Reported rather than acted
	// on, because the swallow zeroes persistent platform state (see
	// ro_surface_swallows) and the loop must do that at exactly one point.
	ro:     bool,
	action: Press_Action,
}

press_route :: proc(
	is_text: bool,
	table: bool,
	md_mode: Md_Mode,
	my, chrome_top: f32,
	mx, ed_right: f32,
	pressed, down, ctrl: bool,
	clicks: int,
	sel_drag: bool,
	d: Drag_Latches,
) -> (
	r: Press_Route,
) {
	// The outer gate: settings and font pages are not `.Text` and have their own
	// handling far above; the chrome (tabs, menu bar) owns everything above
	// CHROME_TOP.
	if !is_text || my < chrome_top {return}
	r.ro = ro_surface_swallows(table, md_mode, mx >= ed_right, d)
	// A selection drag already under way owns the pointer: it extends wherever
	// the pointer is (md_preview_pos_at refuses a point outside the pane), and
	// is not gated on `ro` -- the md_sel latch is exactly what turns `ro` off,
	// so that the swallow stops zeroing the held button under it.
	if md_mode != .Off && !pressed && sel_drag && down {
		r.action = .Sel_Extend
		return
	}
	// In Split the preview is only the columns right of the divider; in full
	// Preview it is every column. The grid is read-only across the whole window
	// and has no preview at all, so its presses route to .None and are simply
	// swallowed.
	x_gate := ed_right if md_mode == .Split else 0
	if !r.ro || mx < x_gate {return}
	// A TABLE GRID HAS NO PREVIEW, so its press starts no selection -- it is
	// read-only and simply swallowed.
	//
	// The loop used to reach md_preview_pos_at here for a grid press, because `ro`
	// is true for a table and the x gate is 0 outside Split. That was a NO-OP
	// rather than a bug: md_pane_box returns ok=false for .Off (its first switch
	// arm), so the mapping refused every one of those presses. Stating it here
	// instead of relying on a refusal three calls away is what makes this routine
	// the decision -- and the truth table below asserts it, which is how the case
	// was found at all.
	//
	// Provably behavior-preserving, which is the bar for a change made during an
	// extraction: the removed call could only ever return false.
	if md_mode == .Off {return}
	// A SINGLE press only. The second press of a cluster is Split's
	// click-to-sync-scroll gesture (md_split_click_gate), so double-click-selects-
	// a-word would be one input meaning two things.
	if pressed && !ctrl && clicks < 2 {
		r.action = .Sel_Start
	} else if sel_drag && down {
		r.action = .Sel_Extend
	}
	return
}

// press_route over the frame's live state: the one place the loop's arguments
// are assembled, so a headless mode asking "what does the loop decide?" asks
// with the same argument list the loop uses rather than a copy of it.
frame_press_route :: proc(window: ^plat.Window, doc: ^Document, ed_right: f32, drags: Drag_Latches) -> Press_Route {
	return press_route(
		doc.kind == .Text, doc.table, doc.md_mode,
		f32(window.mouse_y), CHROME_TOP,
		f32(window.mouse_x), ed_right,
		window.mouse_pressed, window.mouse_down, plat.key_ctrl_down(),
		window.mouse_count, md_pdoc(doc).md_sel_drag, drags,
	)
}

// The md_sel latch belongs to ONE held-button gesture: a release ends it, and so
// does a fresh press, which is by definition the start of a different gesture.
//
// frame_preview_select ends it on release too, but it only runs inside the
// loop's content gate (`mouse_y >= CHROME_TOP`), and mouse_y only moves while
// the button is held -- so a preview drag released ABOVE the content (over the
// tab strip, or off the top of the window) never reached it, and the latch
// outlived the button. The next press was then not swallowed (the latch is what
// turns the read-only swallow off) and fell through to the editor, placing the
// caret from preview-pane pixels. The other
// six latches never had this shape: each is cleared by an unconditional
// `!mouse_down` check outside any gate. This is that check for the seventh --
// and, generalized rather than copied, for the eighth: the filter view's
// selection drag (doc.fsel.drag) has exactly the same shape, since its frame
// proc also runs only under the content gate.
//
// Called once per frame, near the top, before anything has consumed the press.
// A tab switch mid-drag is covered from the other side: app_activate drops the
// latches on the document it is leaving, so a tab that is not in front never
// holds one.
frame_sel_settle :: proc(window: ^plat.Window, doc: ^Document) {
	if doc == nil {return}
	if !window.mouse_down || window.mouse_pressed {
		md_pdoc(doc).md_sel_drag = false
		doc.fsel.drag, doc.fsel.dragging = false, false
	}
}

// The ACTION half of a preview press -- start or extend the selection -- and the
// read-only swallow, at the one point the loop applies them. Lifted out so a
// headless mode can run it frame after frame on one Window and feed each
// frame's swallow into the next, which is the feedback press_route alone cannot
// see: MD-01 lived entirely in it (the swallow zeroed the persistent mouse_down
// on the press frame, so frame 2 saw the button up and the selection was
// zero-width). `mdseldragtest` drives this.
frame_preview_select :: proc(gfx: ^plat.Gfx, text: ^plat.Text, window: ^plat.Window, doc: ^Document, px, split_frac: f32, route: Press_Route) {
	pd := md_pdoc(doc) // the selection lives on the preview's Document
	switch route.action {
	case .None:
	case .Sel_Start:
		if pos, pok := md_preview_pos_at(gfx, text, pd, px, f32(window.width), f32(window.height), split_frac, f32(window.mouse_x), f32(window.mouse_y)); pok {
			pd.md_sel_a, pd.md_sel_b = pos, pos
			pd.md_sel_on, pd.md_sel_drag = true, true
			// One live selection in the window: taking
			// one here drops the editor's, so Ctrl+C is never ambiguous
			// about which of two highlights it means. The filter view's
			// selection is the third such highlight (filter_sel_set drops
			// this one from its side).
			doc.anchor = doc.cursor
			filter_sel_clear(doc)
		}
	case .Sel_Extend:
		if pos, pok := md_preview_pos_at(gfx, text, pd, px, f32(window.width), f32(window.height), split_frac, f32(window.mouse_x), f32(window.mouse_y)); pok {
			pd.md_sel_b = pos
		}
	}
	if !window.mouse_down {pd.md_sel_drag = false}
	if route.ro && (window.mouse_pressed || window.mouse_down) {
		// The one-shot presses always go: nothing behind a read-only surface may
		// act on them. The HELD button goes only when no selection owns it --
		// including one this very press just started, which `ro` (decided before
		// the action ran) cannot know about. Zeroing it there is MD-01.
		window.mouse_pressed = false
		window.mouse_middle_pressed = false
		// Nor when the HTML reader's placeholder action holds it: its release is
		// what does the action (html_action_frame).
		if !pd.md_sel_drag && !g_html_act.on {window.mouse_down = false}
	}
}

// What one mouse event in the filter view MEANS: the
// press_route precedent, for the filter list. Pure -- scalars and flags only --
// so pressroutetest drives its whole truth table.
//
//   - not owned: nothing (the caller still consumes a stray press);
//   - a held drag already under way extends wherever the pointer is, even across
//     Split's divider (the filter_sel latch is what keeps `ro` off there);
//   - a fresh press outside the editor pane (Split's preview half) or above the
//     first row (the banner, which the loop also swallows) is not the list's;
//   - a DOUBLE press jumps; Shift extends; anything else places -- Ctrl included,
//     since Ctrl+click on a link in the filter view is F8's and not wired yet,
//     and a triple press, since the filter view offers no word or line select.
Filter_Press :: enum u8 {
	None,
	Place,
	Extend,
	Drag,
	Jump,
}

filter_press_route :: proc(owns, in_editor_pane: bool, my, rows_top: f32, pressed, down, shift, ctrl: bool, clicks: int, sel_drag: bool) -> Filter_Press {
	if !owns {return .None}
	if !pressed {
		return .Drag if sel_drag && down else .None
	}
	if !in_editor_pane || my < rows_top {return .None}
	if clicks == 2 {return .Jump}
	if shift {return .Extend}
	return .Place
}

// The ACTION half of a filter press, at the one point the loop applies it.
// Returns true for a jump; the caller dispatches .Filter_Jump through
// frame_command, so the double-click and Enter are one command.
//
// Consumes mouse_pressed for every press it acts on. Keeps mouse_down for a
// Place/Extend (the drag needs it), zeroes it for a Jump (the view is about to
// change under the held button). The drag begins only past the editor's 3px
// slop, so a still press-and-hold selects nothing; once dragging, the pointer
// above the first row or below the last drawn one auto-scrolls by a row a frame.
frame_filter_select :: proc(text: ^plat.Text, window: ^plat.Window, doc: ^Document, px, char_w: f32, drawn: int, act: Filter_Press) -> (jump: bool) {
	mx, my := window.mouse_x, window.mouse_y
	switch act {
	case .None:
	case .Place, .Extend, .Jump:
		// Through filter_target_at, the producer the context menu will read, so the
		// press and the menu cannot name different bytes under one pointer.
		off := filter_target_at(doc, text, f32(mx), f32(my), px, char_w, drawn).off
		filter_sel_set(doc, off, act == .Extend)
		doc.fsel.focus = true
		doc.fsel.reveal = true
		window.mouse_pressed = false
		if act == .Jump {
			window.mouse_down = false
			doc.fsel.drag, doc.fsel.dragging = false, false
			return true
		}
		doc.fsel.drag, doc.fsel.dragging = true, false
		doc.fsel.press_x, doc.fsel.press_y = mx, my
	case .Drag:
		DRAG_SLOP :: 3 // the editor's, main loop
		slop := i32(sx(DRAG_SLOP))
		if !doc.fsel.dragging && (abs(mx - doc.fsel.press_x) > slop || abs(my - doc.fsel.press_y) > slop) {
			doc.fsel.dragging = true
		}
		if doc.fsel.dragging {
			fy := f32(my)
			if fy < row_rect_y(px, 0) {
				filter_scroll(doc, text, -1, doc.view_rows)
			} else if fy >= row_rect_y(px, max(1, drawn)) {
				filter_scroll(doc, text, 1, doc.view_rows)
			}
			filter_sel_set(doc, doc_pos_at(doc, text, mx, my, px, char_w, drawn), true)
		}
	}
	if !window.mouse_down {doc.fsel.drag, doc.fsel.dragging = false, false}
	return false
}

// Whether a press at (mx, my) is Split's click-to-sync-scroll gesture, and the
// block it names if so. `ro` alone is not enough of a gate: it is true for the
// status bar and the find bar too (both run through the caller's block before
// their OWN guards, later in the same frame), and it is true for the EDITOR
// half whenever the document is also a table (ro_surface_swallows answers
// from `table` alone, not from which pane the press is in). x >= ed_right
// restricts this to the preview pane's columns.
//
// THE GESTURE IS A DOUBLE PRESS, and that is the fix for the owner's report -- "when
// you click in the markdown preview on split mode it shifts the edit side
// up/down" (live use, 2026-07-29). The capability is spec'd (9.1 names
// click-to-sync-scroll, 9.4 lists scroll sync as a Split rule) and stays; only
// the binding changes. A single click is what people use to focus a pane or
// dismiss something, and the other half of the window jumping in response to
// one is hostile.
//
// `clicks` is window.mouse_count, which is the press INDEX within a
// double-click-time/4px cluster: WM_LBUTTONDOWN increments it and wraps 3 -> 1
// (platform/window.odin), so it is 1 on a lone press, 2 on the second press of
// a double click, 3 on a triple's third. `>= 2` therefore means "not the first
// press of a cluster": the second press syncs, and a triple's third press
// re-syncs to the block the second one already named, which is where the view
// is. Nothing else in the preview half claims a double press -- ro_surface_swallows
// eats it before doc_select_word_at ever sees it -- so this takes no gesture away.
//
// The ROWS are md_block_at_y's own business, and that is a correction: this
// procedure used to carry `my < c.ytop || my >= c.ytop + c.pane` as well, and
// commented it as what kept the status bar and the find bar out. md_block_at_y
// is the only thing this calls, and it applies that identical predicate to the
// identical `c` two lines later -- so the copy could never refuse a press the
// callee would have accepted. Removing it: 0 failures across the suite.
// Removing BOTH: exactly one of the three "gate:" rows that name a y bound
// fails (the find bar, which is the only one genuinely above ytop); the status
// bar and the empty-strip cases are refused by the placement md_block_at_y reads
// instead (md_place_next), whatever their assertion names say. Same shape the branch already
// diagnosed and removed at md_layout_slot -- a guard crediting itself with a
// fix.
//
// A separate, named proc rather than inlined in main()'s loop: main() is the
// live WM_* loop and cannot run in a headless test, so a gate that lived only
// there could not be exercised at its own boundaries -- exactly the shape
// that let the original `ro`-only gate ship unbounded. mdtest's "gate:"
// checks call this directly.
md_split_click_gate :: proc(doc: ^Document, c: ^Md_Scroll_Ctx, ro: bool, clicks: int, ed_right, mx, my: f32) -> (blk: int, hit: bool) {
	if !ro || doc.md_mode != .Split || mx < ed_right || clicks < 2 {return}
	return md_block_at_y(c, c.doc.md_top, my) // c.doc: the preview's Document (md_pdoc)
}

// The gesture's EFFECT, extracted from main()'s loop for the same reason the gate
// was: main() is the live WM_* loop and cannot run headless, so the only thing a
// test could reach was the gate's return value -- and a gate returning `false` is
// not the same claim as "the editor did not move". The bug the owner reported is
// about `doc.top` moving, so `doc.top` is what a test has to be able to watch.
//
// Returns whether it scrolled. `doc.md_sync_top` follows `doc.top` because the
// preview keeps its own pixel offset, and the sync is what re-anchors it.
md_split_click_sync :: proc(
	doc: ^Document,
	t: ^plat.Text,
	c: ^Md_Scroll_Ctx,
	ro: bool,
	clicks: int,
	ed_right, mx, my: f32,
	rows: int,
) -> bool {
	blk, hit := md_split_click_gate(doc, c, ro, clicks, ed_right, mx, my)
	if !hit {return false}
	// `blk` is a block of the preview's Document. For the HTML reader it maps to
	// the source through the shadow, to a CAPPED line start (md_sync_to_editor).
	src, html := md_sync_to_editor(doc, blk)
	if !html {src = base.pt_line_start(&doc.pt, blk)}
	doc.top = min(src, doc_max_top(doc, t, rows))
	doc.md_sync_top = doc.top
	return true
}

// The vertical scrollbar's track, in client pixels. ONE definition, consumed by
// the thumb draw, the find-match marks, the Markdown Split preview bar and both
// drag hit-tests — the project rules "one layout per widget" applied to a widget that
// had quietly grown five copies of `h - CHROME_TOP`.
//
// Subtracting the bottom bar is the fix, not a refinement: the status line (and
// the taller find/replace bar) is drawn AFTER the scrollbar, opaque and full
// width, so a track running to the window bottom has its last rows painted over.
// That cost the thumb its last ~20px near the document end, and — since batch 9
// — every match tick in the last 2.5% of the file (4.7% in replace mode), which
// are exactly the off-screen matches the ticks exist to point at.
scrollbar_track :: proc(doc: ^Document, winh: f32) -> (top, height: f32) {
	return CHROME_TOP, max(1, winh - CHROME_TOP - doc_bottom_bar_h(doc))
}

// The vertical scrollbar's track AND thumb, in client pixels. The hscrollbar_geo
// of the vertical axis, and it exists for the same reason: the thumb's y and
// height were computed inside render_frame -- twice, once for the editor bar and
// once for the Split preview's -- so the DRAG could not see the thumb at all.
// Not being able to see it is precisely why the drag re-derived the scroll
// position from the raw pointer y on every frame, which is the bug the owner hit:
// press-and-hold anywhere on the thumb re-ran the rail-click jump every frame
// and the view lurched out from under the grab.
//
// `bottom` is the last visible byte offset, which the draw discovers -- so the
// two callers pass their own (doc_draw's for the editor, markdown_draw's for the
// preview) and this stays one geometry with two inputs rather than two
// geometries.
//
// Hearth batch 9c: the geometry is ui.scrollbar_layout's (S: the lane, the
// thumb's rect and its run along the axis). The fields below are the same
// numbers under the names the drag and the tests have always read; vbar_make
// (scrollbars.odin) fills both.
Vbar :: struct {
	using S:                              ui.Scrollbar,
	x, track_y, track_h, thumb_y, thumb_h: f32,
}

vscrollbar_geo :: proc(doc: ^Document, x, winh: f32, bottom: int, t: ^plat.Text, rows: int) -> (b: Vbar) {
	if doc == nil || doc.pt.length <= 0 {return}
	total := f32(doc.pt.length)
	edge := x + SCROLLBAR_W // `x` is the lane's left, as it always was
	// The thumb travels the track MINUS its own height, not the whole track --
	// at the document end its BOTTOM meets the track's bottom, not its top. The
	// clamp is kept as a belt for the ends, but it is no longer what does the
	// work, and that distinction is the fix: with the full track as the
	// multiplier this map and vbar_drag_to's inverse disagreed by
	// track_h / (track_h - thumb_h), so pressing the thumb and holding perfectly
	// still moved the document by ~3% of its length. The two are exact inverses
	// now, which is what makes "grab it and it does not move" true rather than
	// approximately true.
	//
	// Mapped against the SCROLLABLE range, not the document length. doc.top is
	// the top visible line's offset, which at the end of the document is
	// doc_max_top -- never pt.length. Dividing by pt.length made the ratio peak
	// at (length - one screenful)/length, so the thumb stopped short by exactly
	// the visible fraction of the file: on a document where a screen is a fifth
	// of the content it halted at 80%, which is what the owner measured by eye.
	// doc_scroll_to_fraction (the inverse vbar_drag_to calls through) maps by
	// the same doc_max_top, so the two stay exact inverses of each other.
	// A sorted grid's bar is ROW-proportional in both halves, because under a
	// permutation neither the position of doc.top in the file nor the byte span on
	// screen says anything about where the reader is in the ORDER they are looking
	// at. `bottom - doc.top` can even go negative there (the last visible row's line
	// may sit before the first's), which the clamp would have quietly turned into a
	// 24px thumb that never grew. table_sort_thumb is doc_scroll_to_fraction's exact
	// inverse for the same reason the byte pair below are each other's.
	// D12: the whole document fits its pane -- there is no
	// scrollable range and the view is at its start -- so there is NO bar: not
	// drawn, not latched, not a target (bar_at reads the latch). Asked every
	// frame from the frame's own rows, so wrap, a zoom or a resize that makes it
	// fit (or stop fitting) shows on the next frame.
	mt := doc_max_top(doc, t, rows)
	if mt <= 0 && doc.top <= 0 {return}
	if frac, size, ok := table_sort_thumb(doc, rows); ok {
		return vbar_make(doc, edge, winh, size, frac, true)
	}
	max_top := f32(max(1, mt))
	return vbar_make(doc, edge, winh, f32(bottom - doc.top) / total, f32(doc.top) / max_top, true)
}

// The two vertical bars as they were last DRAWN, written by render_frame and
// read by the press hit-test in the frame loop.
//
// One frame stale, and that is the correct staleness rather than a compromise:
// the question a press asks is "was the pointer on the thumb the user can see",
// and the thumb the user can see is the one the last frame drew. Recomputing it
// at press time would test against a thumb that has never been on screen.
g_vbar_editor: Vbar
g_vbar_preview: Vbar

// Where the pointer sat inside the thumb when the drag began, so the thumb stays
// under the cursor instead of jumping to it. Zero after a press on the bare rail,
// which is what makes that press put the thumb's top at the cursor -- the jump
// the owner confirmed is the wanted behavior -- and then track smoothly from there.
vscroll_grab: f32
preview_grab: f32
hscroll_grab: f32

// Where in the thumb a press landed. On the thumb, that offset; on the bare
// rail, zero -- which makes the first drag frame put the thumb's TOP at the
// cursor, the jump this bar has always made and the one the owner confirmed is
// right. The difference from before is that it now happens once, at the press,
// rather than being recomputed from the raw pointer on every frame of the hold.
vbar_grab_at :: proc(b: Vbar, my: f32) -> f32 {
	return ui.scrollbar_grab(b.S, my, 0)
}

// The fraction of the scrollable range a vertical drag is pointing at.
//
// Positions the THUMB (pointer minus the grab) and converts THAT, rather than
// mapping the pointer straight onto the track -- the difference between dragging
// a thumb and teleporting it. One expression, shared by the editor's bar and the
// preview's, because the two bars now map onto different models and the only
// thing keeping them honest is that the pointer-to-fraction half is identical.
vbar_frac_at :: proc(b: Vbar, my, grab: f32) -> f32 {
	return ui.scrollbar_frac_at(b.S, my, grab)
}

// One frame of a vertical scrollbar drag, on the editor's byte model.
vbar_drag_to :: proc(doc: ^Document, t: ^plat.Text, b: Vbar, my, grab: f32, rows: int) {
	if !b.shown {return}
	doc_scroll_to_fraction(doc, t, vbar_frac_at(b, my, grab), rows)
}

// The preview's vertical scrollbar geometry -- vscrollbar_geo's counterpart for
// a pane that scrolls in pixels.
//
// It has to keep that procedure's hard-won property, and by the same argument:
// the thumb's BOTTOM meets the track's bottom at the end of the scrollable
// range, not its top, so the multiplier is the track minus the thumb and the
// fraction is measured against the range's end. The range is the PREVIEW's own
// (md_max_anchor) rather than the editor's doc_max_top, which is the defect this
// replaces -- the preview covers roughly three times the source per screen that
// the editor does, so mapping it against the editor's ceiling left the thumb
// short and the last stretch of travel showing nothing new.
//
// The thumb's SIZE stays byte-proportional -- the visible byte span over the
// document's length, exactly as the editor's is. A pixel-proportional size would
// need the document's total HEIGHT, and measuring that means laying the document
// out, which is the one thing viewport-first forbids.
//
// `shown_end` is markdown_draw's `shown` out-param, NOT its `bottom` return. `bottom` only advances past a block the pane
// FINISHED, so when the topmost visible block is taller than the pane --
// one long paragraph, Split at half width or a larger font -- `bottom` sits at
// `doc.md_top.block` for the entire scroll through it: `shown_end - doc.md_top.block`
// is always 0, `clamp(0, sx(24), track)` pins the thumb at its 24px floor, and it
// snaps to full height the instant the block clears the top edge. `shown_end`
// instead credits a partial block with the fraction of its span actually put on
// screen, so the thumb shrinks and grows with what is visible rather than
// collapsing to a stub and popping.
md_vscrollbar_geo :: proc(doc: ^Document, x, winh: f32, shown_end: int, frac: f32, fits := false) -> (b: Vbar) {
	// `shown_end` and md_top are offsets in the preview's Document, so the length
	// they are a share of is its length too (the shadow's, for the HTML reader).
	// `fits` (md_preview_fits): D12, the whole preview is on screen -- no bar.
	if doc == nil || fits {return}
	pd := md_pdoc(doc)
	if pd.pt.length <= 0 {return}
	return vbar_make(doc, x + SCROLLBAR_W, winh, f32(shown_end - pd.md_top.block) / f32(pd.pt.length), frac, false)
}

// D12 for the preview: the whole preview fits its pane when its scrollable
// range is empty (md_max_anchor, cached per layout key) and it sits at its start.
// `doc` is the tab; the preview's Document is md_pdoc(doc).
md_preview_fits :: proc(gfx: ^plat.Gfx, text: ^plat.Text, doc: ^Document, px, winw, winh, split_frac: f32) -> bool {
	pd := md_pdoc(doc)
	c, ok := md_scroll_ctx(gfx, text, pd, px, winw, winh, split_frac)
	if !ok {return false}
	return md_max_anchor(&c) == {} && pd.md_top == {}
}

// One movement of the preview, and 9.4's write-back to the editor.
//
// THE producer of doc.md_top outside the sync itself: the wheel, the preview's
// scrollbar drag and anything added later all come through here, so the
// md_sync_top latch cannot be left behind by a path that forgot it -- which
// would make the next frame's sync snap the preview back to the editor's line
// and undo the gesture.
//
// 9.4, "scroll sync by block, not by line": the editor's top goes to the START
// of the block the preview is showing. By block and not by line deliberately --
// a line-based map drifts the moment a heading or a fence changes height, which
// is the usual reason split views feel broken.
//
// `c` is over the preview's Document (md_pdoc(doc)), which takes the anchor; the
// editor's top goes on `doc`, the tab, through md_sync_to_editor (the identity
// for Markdown; the source map and a capped line start for the HTML reader).
md_preview_scroll :: proc(doc: ^Document, c: ^Md_Scroll_Ctx, t: ^plat.Text, a: Md_Anchor, rows: int) {
	c.doc.md_top = a
	src, _ := md_sync_to_editor(doc, md_anchor_top_byte(c, a))
	doc.top = min(src, doc_max_top(doc, t, rows))
	doc.md_sync_top = doc.top
}

// The other direction, once per frame (the main loop's sync, in a procedure so the
// HTML reader's test modes run the frame's own code): the editor moved since the
// preview last mirrored it, so the preview re-anchors to the block holding the
// editor's top line.
md_preview_follow :: proc(gfx: ^plat.Gfx, text: ^plat.Text, doc: ^Document, px, winw, winh, split_frac: f32) {
	if doc.kind != .Text || doc.md_mode == .Off || doc.top == doc.md_sync_top {return}
	if c, ok := md_scroll_ctx(gfx, text, md_pdoc(doc), px, winw, winh, split_frac); ok {
		c.doc.md_top = md_anchor_from_top(&c, md_sync_to_preview(doc, doc.top))
		doc.md_sync_top = doc.top
	}
}

hscrollbar_pos_at :: proc(b: Hbar, thumb_x: f32, m: Hscroll) -> int {
	frac := (thumb_x - b.track_x) / max(1, b.track_w - b.thumb_w)
	return clamp(int(frac * f32(m.max) + 0.5), 0, m.max)
}

// Draw one frame from current state. No input handling — safe to call from the
// main loop or the WM_SIZE handler. vsync=false (resize) presents immediately so
// clustered WM_SIZE repaints don't each stall on vsync.
@(optimization_mode = "favor_size")
render_frame :: proc(rc: ^Render_Ctx, vsync := true) {
	gfx, text, quad_pipe, window := rc.gfx, rc.text, rc.quads, rc.window
	// Nothing on a lost device: after a failed recovery there is no context to
	// draw through (on_resize's comment). The second guard, for any caller.
	if plat.gfx_is_lost(gfx) {return}
	px, char_w, line_h := rc.px, rc.char_w, rc.line_h
	doc := app_active(rc.app)
	// Before ANY geometry below reads CHROME_TOP. A resize repaints through this
	// path without going round the frame loop, so the loop's call is not enough.
	menu_bar_apply(rc.app, f32(window.width))
	doc_update_top_inset(doc) // filter banner inset; must match the main loop's value
	// The same split the frame loop makes (see its comment): `rows` is what
	// fits wholly and feeds the scroll/scrollbar geometry, `drawn` adds the
	// partial last row and feeds every pass that puts pixels on a text row.
	// The frame loop's hit-test reads `drawn` too, so what is clickable is what
	// was drawn.
	rows := doc_visible_rows(doc, f32(window.height), line_h)
	drawn := doc_drawn_rows(doc, f32(window.height), line_h)
	// The grid's budget, same producer and same reasoning as the frame loop's
	// (see its comment). Recomputed here rather than passed in because a resize
	// repaints through this path without going round the loop, and a grid drawn
	// to a stale row count is a grid whose last row is not where the loop's
	// hit-test thinks it is.
	trows := table_visible_rows(doc, f32(window.height), px)
	srows := doc_scroll_rows(doc, f32(window.height), line_h, px) // the bar's count; see doc_scroll_rows
	// Same setting as the main loop's call above, deliberately. doc_view_cols's own
	// comment records the bug where these two disagreed: the main loop subtracted
	// GUTTER_W and this repaint did not, so a resize wrapped to a different width
	// than the frame before it. Passing the flag at one site and not the other is
	// that bug again, in a form the compiler cannot catch (the parameter defaults
	// to false). gutterseamtest asserts the two agree.
	doc_update_gutter(doc, char_w, rc.app.settings.gutter) // resize repaints come through here too
	// Recompute the wrap width here (not just in the main loop) so word wrap
	// re-flows live during a resize, which repaints through this path.
	doc.view_cols = doc_view_cols(doc_editor_right(doc, f32(window.width), rc.app.settings.split_frac), char_w, doc_wraps(doc))
	doc_update_hscroll(doc) // mirror the (already-clamped) horizontal offset

	plat.text_frame_begin(gfx, text) // resets the recycle guard and grows the atlas if owed
	// The clear IS the document canvas (see doc_canvas_clear's comment) -- it must
	// read Bg_Base, not carry its own copy of it. This used to be a bare literal,
	// {0.09, 0.11, 0.16} = Dark's old #171C29, which kept the canvas dark under
	// Light: a shape (three loose f32 args, not a `{r, g, b, a}` composite) that
	// survived five reviews of this batch because none of their greps matched it.
	clear_col := doc_canvas_clear()
	plat.gfx_begin_frame(gfx, clear_col[0], clear_col[1], clear_col[2])

	cx, cy: f32
	caret := false
	bottom := doc.top
	pd := md_pdoc(doc) // the preview's Document: the HTML reader's shadow, or doc
	shown := pd.md_top.block // markdown_draw's out-param; feeds md_vscrollbar_geo's thumb, not bottom (F1)
	if doc.kind == .Text && doc.md_mode == .Preview {
		// Full-window rendered markdown (read-only) replaces the text pass.
		// The pane box comes from md_pane_box, the SAME producer the link pass
		// reads -- so what is clickable and what is drawn cannot be laid out in
		// two different rectangles.
		if mx0, mx1, mytop, mybot, mok := md_pane_box(doc, f32(window.width), f32(window.height), rc.app.settings.split_frac); mok {
			bottom = markdown_draw(gfx, quad_pipe, text, pd, px, mx0, mx1, mytop, mybot, pd.md_top, &shown)
			// After the content, so it sits over it. Its geometry is
			// md_column_control's, the same call the click reads.
			// THE LIVE CURSOR, not window.mouse_x/y. WM_MOUSEMOVE updates those only
			// while a button is held (window.odin:1009), so a hover driven by them
			// appears on PRESS and never on hover -- the an earlier change mistake the grid branch
			// below records in the same file. Every other hover in the product
			// (the header, the menu, the palette, the tabs, the history) reads this.
			chx, chy := plat.window_cursor_client(window)
			md_column_control_draw(gfx, quad_pipe, text, doc, px, f32(window.width), f32(window.height), rc.app.settings.split_frac, f32(chx), f32(chy))
			if plat.key_ctrl_down() || rc.app.settings.link_style != .Hover {
				md_draw_links(gfx, quad_pipe, md_preview_links(gfx, text, pd, px, f32(window.width), f32(window.height), rc.app.settings.split_frac))
			}
			// The anchor block is routinely PARTLY above the pane -- that is what a
			// pixel offset is -- and there is no scissor rect here. See
			// md_preview_clip.
			md_preview_clip(gfx, quad_pipe, doc, f32(window.width), f32(window.height), rc.app.settings.split_frac)
		}
	} else if doc.table && doc.kind == .Text {
		// Read-only grid view (CSV/TSV) replaces the text pass entirely.
		//
		// The hovered header cell comes from the LIVE cursor position, not from
		// window.mouse_x/y: WM_MOUSEMOVE only updates those while a button is held,
		// so a hover state driven by them would appear on press and never on hover,
		// which is the an earlier change mistake the divider's own cursor block records. Resolved
		// here rather than inside table_draw because the frame loop asks the same
		// producer for the pointer shape, and a repaint that arrives without going
		// round the loop (a resize) must still light the header the pointer is over.
		hov := TABLE_SORT_NONE
		{
			hx, hy := plat.window_cursor_client(window)
			if c, ok := table_header_hover_col(doc, char_w, f32(window.width), f32(hx), f32(hy), px); ok {hov = c}
		}
		bottom = table_draw(gfx, quad_pipe, text, doc, px, char_w, trows, f32(window.width), f32(window.height), hov)
		// Underline links in the cells while Ctrl is held (or Show-links is on).
		if plat.key_ctrl_down() || rc.app.settings.link_style != .Hover {
			for tl in table_links(doc, text, px, char_w, trows, f32(window.width)) {
				plat.quads_draw(gfx, quad_pipe, []plat.Quad{{pos = {tl.x, tl.y + sx(2)}, size = {tl.w, hairline()}, color = g_theme[.Link]}})
			}
		}
	} else {
		// Under everything else on the row: the current line's tint (the UI design,
		// off by default). First so a find match and a selection both read ON TOP
		// of it -- at 3% it would otherwise wash the brighter marks it sits over,
		// and those two are the ones the reader is looking for.
		//
		// Not in the filter view: its rows are matches from all over the file, so
		// "the current line" is a row of a list rather than a line of the document.
		// Log error rows: the tint under an ERROR /
		// FATAL / CRITICAL line, below the current line's tint, the find marks and
		// the selection. In the filter view too: its rows are still log lines.
		{
			logq: [128]plat.Quad
			if nl := log_error_rects(doc, text, px, doc_editor_right(doc, f32(window.width), rc.app.settings.split_frac), drawn, logq[:]); nl > 0 {
				plat.quads_draw(gfx, quad_pipe, logq[:nl])
			}
		}
		if !doc.filter && rc.app.settings.current_line {
			// Out to the editor pane's right edge, which in Markdown Split is the
			// divider and not the window -- doc_editor_right is the one producer of
			// that number, the same one the scrollbar and the divider read.
			if q, ok := doc_current_line_rect(doc, text, px, doc_editor_right(doc, f32(window.width), rc.app.settings.split_frac), drawn); ok {
				plat.quads_draw(gfx, quad_pipe, []plat.Quad{q})
			}
		}
		// Behind the text: other uses of the selected word (quietest; wordhi.odin,
		// through the same range_rects producer as the find matches), then
		// find-match highlights (dim), then the selection (bright).
		{
			wordq: [WORD_HI_MAX_HITS]plat.Quad
			if nw := word_hi_rects(doc, text, px, char_w, drawn, wordq[:]); nw > 0 {
				plat.quads_draw(gfx, quad_pipe, wordq[:nw])
			}
		}
		// In the filter view too: a listed line shows WHERE on it
		// the text is, as the unfiltered view does. The same producer, on the
		// list's own rows.
		{
			findq: [80]plat.Quad
			if nfq := find_match_rects(doc, text, px, char_w, drawn, findq[:]); nfq > 0 {
				plat.quads_draw(gfx, quad_pipe, findq[:nfq])
			}
		}
		if doc.filter {
			// The filter view's Gap rows: a quiet Bg_Sunk band with hairlines, under their labels.
			gapq: [96]plat.Quad
			if ng := filter_gap_rects(doc, text, px, drawn, 0, doc_editor_right(doc, f32(window.width), rc.app.settings.split_frac), gapq[:]); ng > 0 {
				plat.quads_draw(gfx, quad_pipe, gapq[:ng])
			}
		}
		// The selection draws in the filter view too -- the FILTER selection, which
		// doc_selection_rects reads through doc_view_sel_range -- and in the
		// unfiltered fallback a filter with no rows shows.
		if !doc_filtering(doc) || filter_list_owns(doc) {
			selq: [80]plat.Quad
			// A column rectangle is still a selection (same fill role,
			// Selection_Doc) -- it just gets its geometry from block_row_range
			// instead of the linear anchor/cursor pair, so the draw call
			// swaps procedures rather than branching inside one of them.
			ns := block_selection_rects(doc, text, px, char_w, drawn, selq[:]) if block_active(doc) else doc_selection_rects(doc, text, px, char_w, drawn, selq[:])
			if ns > 0 {
				// The CURRENT find hit: when the
				// selection is the match find stepped to, it is drawn in
				// Find_Match_Current with a 1 px Accent ring, so "this one" reads
				// apart from the other hits and from a plain selection.
				if !block_active(doc) && find_sel_is_current(doc) {
					nr := ns
					for k in 0 ..< nr {
						selq[k].color = g_theme[.Find_Match_Current]
						if ns < len(selq) {
							selq[ns] = selq[k]
							selq[ns].color = g_theme[.Accent]
							selq[ns].stroke = hairline()
							ns += 1
						}
					}
				}
				plat.quads_draw(gfx, quad_pipe, selq[:ns])
			}
		}

		// Links. When shown (always, or only on Ctrl per the Show-links setting) the
		// list is produced once and consumed by the underline here, the glyph
		// coloring inside doc_draw, and the hover/click in the main loop. The
		// underline is drawn while Ctrl is held (the activation affordance) or when
		// the setting forces it; the "tint" style shows color without an underline.
		links: []Link_Hit
		ctrl := plat.key_ctrl_down()
		style := rc.app.settings.link_style
		if !doc.filter && (ctrl || style != .Hover) {
			links = links_layout(doc, text, drawn)
			if ctrl || style == .Underline {
				for h in links {
					plat.quads_draw(
						gfx,
						quad_pipe,
						[]plat.Quad {
							{
								// + the row's hanging indent, the same number links_hit
								// subtracts from a click -- so what is underlined and what is
								// clickable stay the same pixels on a continuation row.
								pos = {col_x(char_w, h.col, 0 if h.wrapped else H_SCROLL) + f32(h.indent) * char_w, row_baseline_y(px, h.row) + sx(2)},
								size = {f32(h.cells) * char_w, hairline()},
								color = g_theme[.Link],
							},
						},
					)
				}
			}
		}

		cx, cy, caret, bottom = doc_draw(gfx, text, doc, px, char_w, drawn, links)

		// The UI design: three hints, bottom-left, text_dim -- "they vanish on the
		// first keystroke; never fade, never animate". So the condition is simply
		// that the buffer is empty: that IS "before the first keystroke", it needs
		// no separate flag to go stale, and typing then deleting everything
		// correctly brings them back.
		//
		// Bottom-left rather than centered, per the spec's own reason: it "keeps them
		// clear of the first thing typed", which starts top-left at the caret.
		//
		// Deliberately NOT gated on `doc.path == ""`. An empty file opened from
		// disk is just as blank and the hints are just as true; the design describes the
		// state, not the provenance. No logo, no welcome, no recent-files grid --
		// the rest is a list of things not to draw.
		if doc != nil && doc.kind == .Text && doc.pt.length == 0 && !doc_read_only_view(doc) && !doc.filter {
			// Two columns, the second at the widest key's MEASURED width plus a gap:
			// they were one string each, aligned by padding with spaces, which only
			// lines up in a monospace face.
			HINT_KEYS := [?]string{"Ctrl+O", "Ctrl+P", "drop"}
			HINT_TEXT := [?]string{"open a file", "commands", "a file anywhere in this window"}
			kw := f32(0)
			for k in HINT_KEYS {kw = max(kw, chrome_text_w(text, k, UI_PX))}
			kw = f32(int(kw + sx(14) + 0.5))
			lh := UI_PX * 1.6
			// Sits above the status bar, growing upward, so the last hint clears the
			// bar rather than the first one deciding where the block starts.
			by := f32(window.height) - doc_bottom_bar_h(doc) - sx(14)
			// Text_MUTED, where the design says text_dim -- a deliberate divergence, and the
			// one place this batch does not follow the spec to the letter.
			//
			// Text_Dim is 2.9:1 and the theme file marks it DISABLED ONLY; themetest
			// enforces zero uses of it in this file and fails the build otherwise.
			// The exemption WCAG grants is for controls that are dim BECAUSE they are
			// disabled, and table.odin's em-dash was REVERTED out of that allowlist on the grounds that live information is not
			// chrome. These hints are the same shape: they are instructions the user
			// is meant to read, not a control that will not respond. Text_Muted
			// clears AA and is what the dash was moved to.
			//
			// So the design and the design disagree here, and the design is the later and more carefully
			// argued of the two. Worth the owner's ruling if he wants them dimmer.
			for i := len(HINT_KEYS) - 1; i >= 0; i -= 1 {
				plat.text_draw(gfx, text, HINT_KEYS[i], f32(int(TEXT_MARGIN_X)), by, UI_PX, g_theme[.Text_Muted])
				plat.text_draw(gfx, text, HINT_TEXT[i], f32(int(TEXT_MARGIN_X)) + kw, by, UI_PX, g_theme[.Text_Muted])
				by -= lh
			}
		}
	}

	// Horizontal scroll draws each line shifted left, so glyphs left of the first
	// visible cell bleed into the left margin AND the line-number gutter. Cover
	// [0, GUTTER.clip_x) -- the text column's left edge, from the gutter's own
	// producer -- with the background (the caret sits at/after that edge, so it is
	// never covered; the right-side overrun is already hidden by the scrollbar
	// drawn below). This was TEXT_MARGIN_X wide, a width that predates the gutter
	// and never grew with it, so panned text drew over the numbers (07-02).
	if H_SCROLL > 0 {
		ctop, cbot := doc_content_box(doc, f32(window.height))
		plat.quads_draw(gfx, quad_pipe, []plat.Quad{{pos = {0, ctop}, size = {GUTTER.clip_x, cbot - ctop}, color = g_theme[.Bg_Base]}})
		// The log error rows' tint runs from x = 0 too: its left end goes back
		// first (it is under the current line's), from the same producer.
		{
			logq: [128]plat.Quad
			nl := log_error_rects(doc, text, px, GUTTER.clip_x, drawn, logq[:])
			if nl > 0 {plat.quads_draw(gfx, quad_pipe, logq[:nl])}
		}
		// The current-line tint runs from x = 0 under everything; the strip just
		// erased its left end, so put that end back. Same producer, clipped to the
		// strip -- the tint over Bg_Base is exactly what was there before.
		if !doc.filter && rc.app.settings.current_line {
			if q, ok := doc_current_line_rect(doc, text, px, doc_editor_right(doc, f32(window.width), rc.app.settings.split_frac), drawn); ok {
				q.size.x = min(q.size.x, GUTTER.clip_x)
				plat.quads_draw(gfx, quad_pipe, []plat.Quad{q})
			}
		}
	}

	// The line-number gutter, AFTER the cover strip so nothing the text pass drew
	// can sit on top of it. Only where the text pass ran: the grid and full Preview
	// replace it (and gutter_layout reserves nothing there outside the filter).
	if doc != nil && doc.kind == .Text && !doc.table && doc.md_mode != .Preview {
		doc_draw_gutter(gfx, text, doc, px, char_w, drawn)
	}

	// Bookmark marks, in the left margin. AFTER the H_SCROLL cover strip above,
	// not with the selection/find quads behind the text: that strip repaints
	// [0, TEXT_MARGIN_X) with the canvas color whenever the view is panned
	// horizontally, which is exactly the band these are drawn in -- so drawing
	// them earlier would make every mark vanish the moment the user scrolls
	// right. Skipped in the grid view, which has no text rows to mark.
	// Skipped in every view that replaces the text pass, because the marks are
	// positioned by the SOURCE line rows and those views lay out on a different
	// model: the grid (table_draw) and full Markdown Preview (markdown_draw).
	// Split is fine — the editor pass really runs in its left half. Preview was
	// missed when this was written, and the stray ticks it produced sat in the
	// left margin pointing at nothing.
	if doc != nil && doc.kind == .Text && !doc.table && doc.md_mode != .Preview {
		bmq: [80]plat.Quad
		if nbq := doc_bookmark_rects(doc, text, px, drawn, bmq[:]); nbq > 0 {
			plat.quads_draw(gfx, quad_pipe, bmq[:nbq])
		}
	}

	// Scrollbar (byte-proportional, below the tab strip) + caret. In Markdown Split
	// the editor's scrollbar sits at the split, not the window edge (the preview's
	// is drawn separately below).
	bars: [4]plat.Quad
	nb := 0
	w := f32(window.width)
	h := f32(window.height)
	er := doc_editor_right(doc, w, rc.app.settings.split_frac)
	total := doc.pt.length
	// The bar under the pointer, or the one being dragged: bar_at's answer, the
	// one the press and the pointer shape get (scrollbars.odin).
	bar_hot := bar_hover(rc.app, doc, text, window, char_w)
	// The bars as drawn THIS frame: a bar that is not drawn leaves no stale latch.
	g_vbar_editor, g_vbar_preview = {}, {}
	if total > 0 && !doc.filter {
		vb: Vbar
		vb_id := Bar_Id.V_Editor
		if doc.kind == .Text && doc.md_mode == .Preview {
			// Full Preview replaces the editor pane, so the one bar at the window
			// edge is the PREVIEW's and maps the preview's own pixel range. It goes
			// to g_vbar_preview, which is the latch the press hit-test reads for
			// this mode (the editor branch there is disabled in Preview).
			vb = md_vscrollbar_geo(doc, er - SCROLLBAR_W, h, shown, md_preview_frac(gfx, text, md_pdoc(doc), px, w, h, rc.app.settings.split_frac), md_preview_fits(gfx, text, doc, px, w, h, rc.app.settings.split_frac))
			g_vbar_preview = vb
			vb_id = .V_Preview
		} else {
			vb = vscrollbar_geo(doc, er - SCROLLBAR_W, h, bottom, text, srows)
			g_vbar_editor = vb // what the press hit-tests against next frame
		}
		sb_h := vb.track_h
		// No track fill: the thumb alone, rounded,
		// from ui.scrollbar_layout's rect.
		//
		// Find-match ticks, drawn UNDER the thumb, in the thumb's own columns.
		//
		// Under the thumb rather than over it, deliberately. No single color
		// reads strongly on both surfaces in Dark -- the track is near-black and
		// the thumb is a pale gray -- and the marks the user actually needs are
		// the ones OFF screen: every match the thumb covers is already on screen
		// with its own highlight behind the text. The cost is that a file small
		// enough to fit in the window hides its marks behind a full-height thumb,
		// which is exactly the file that does not need them.
		//
		// Costs two extra quads_draw calls -- the marks' own, plus the track's,
		// which can no longer share a batch with the thumb now that something is
		// drawn between them -- and only while the find bar is open with matches.
		// find_mark_cap returns 0 otherwise and this whole block is skipped,
		// allocation included; measured on the project notes, 7 -> 9 calls with the bar
		// open and 4 with it shut, which is what it was before this existed.
		if mc := find_mark_cap(doc, sb_h); mc > 0 {
			marks := make([]plat.Quad, mc, context.temp_allocator)
			nmk, _ := find_mark_rects(doc, vb.thumb.x, vb.thumb.w, vb.track_y, sb_h, marks)
			if nmk > 0 {plat.quads_draw(gfx, quad_pipe, marks[:nmk])}
		}
		if vb.shown {bars[nb] = bar_thumb_quad(vb.S, vb_id, bar_hot);nb += 1}
	}
	// `rc.caret_on` is the blink phase the frame loop settled before calling here.
	// A document that draws no caret at all short-circuits on `caret` first, so a
	// hidden blink phase and a caret-less view are still two different things.
	// ONE CARET ON THE SCREEN: with the keyboard in a field of Find, the field's; in the
	// footer or the title row, none.
	if find_field_has_keys(doc) || focus_in_chrome(rc.app) {caret = false}
	when NEWTPAD_TESTS {g_drive_caret = {cx, cy - px, sx(2), line_h, caret}}
	if caret && rc.caret_on {
		bars[nb] = {pos = {cx, cy - px}, size = {sx(2), line_h}, color = g_theme[.Caret]};nb += 1
	}
	if nb > 0 {
		plat.quads_draw(gfx, quad_pipe, bars[:nb])
	}

	// Markdown Split: a divider, the live preview in the right half, and a second
	// scrollbar on the preview's OWN pixel range (md_vscrollbar_geo) -- the two
	// panes no longer share one scroll position, they are mapped onto each other
	// by block once a frame. See the sync in the frame loop.
	if doc.kind == .Text && doc.md_mode == .Split {
		pvtop, pvbot := doc_content_box(doc, h)
		// The editor pass above draws full-window width, so its lines bleed into the
		// right half where the preview lives. There is no scissor rect (the H_SCROLL
		// margin above uses the same trick), so paint the right half back to the
		// background before the preview, giving two clean side-by-side panes.
		plat.quads_draw(gfx, quad_pipe, []plat.Quad{{pos = {er, pvtop}, size = {w - er, pvbot - pvtop}, color = g_theme[.Bg_Base]}})
		// The visible accent line is thinner than the draggable band; both come from
		// md_divider_rect so the drawn line always sits exactly where a drag grabs it.
		// Border_Subtle, not Border_Strong: the UI design names it, and the divider
		// is a seam between two halves of one document rather than an edge between
		// two surfaces. Border_Strong is what the table header's rule and the menu
		// borders use, and at that weight the split reads as two windows.
		// Hovered or dragged it IS 2 px Border_Strong: the
		// line from ui.split_layout, the producer of the band a press grabs.
		// DRAWN AFTER THE PREVIEW (below), not here: the preview's top clip strip
		// (md_preview_clip) starts at the pane boundary and painted over the line's
		// first rows -- the board picture showed a line that began 16 px low.
		div_hot := bar_hot == .Divider
		plat.quads_draw(gfx, quad_pipe, []plat.Quad{split_line_quad(md_split(doc, w, h, rc.app.settings.split_frac, div_hot), div_hot)})
		// The preview draws from its OWN pixel anchor (doc.md_top), which the
		// frame's sync has already mapped onto doc.top by block. Pane box from
		// md_pane_box, the producer the link pass reads too.
		// `mok` is CHECKED here, as the .Preview branch above already checks it
		// (L4, 2026-07-29): md_pane_box returns ok=false for a pane with no width
		// -- a split fraction dragged to the right edge, or a window narrower than
		// the divider plus the scrollbar -- and drawing into x1 <= x0 would hand
		// md_content_span a negative span, which max(1, ..) turns into a 1px
		// measure and a column of one glyph per line.
		if mx0, mx1, mytop, mybot, mok := md_pane_box(doc, w, h, rc.app.settings.split_frac); mok {
			pv_shown: int
			pvd := md_pdoc(doc) // the preview's Document: the HTML reader's shadow, or doc
			markdown_draw(gfx, quad_pipe, text, pvd, px, mx0, mx1, mytop, mybot, pvd.md_top, &pv_shown)
			// THE LIVE CURSOR, not window.mouse_x/y. WM_MOUSEMOVE updates those only
			// while a button is held (window.odin:1009), so a hover driven by them
			// appears on PRESS and never on hover -- the an earlier change mistake the grid branch
			// below records in the same file. Every other hover in the product
			// (the header, the menu, the palette, the tabs, the history) reads this.
			chx, chy := plat.window_cursor_client(window)
			md_column_control_draw(gfx, quad_pipe, text, doc, px, f32(window.width), f32(window.height), rc.app.settings.split_frac, f32(chx), f32(chy))
			if plat.key_ctrl_down() || rc.app.settings.link_style != .Hover {
				md_draw_links(gfx, quad_pipe, md_preview_links(gfx, text, pvd, px, w, h, rc.app.settings.split_frac))
			}
			md_preview_clip(gfx, quad_pipe, doc, w, h, rc.app.settings.split_frac)
			if total > 0 {
				pvb := md_vscrollbar_geo(doc, w - SCROLLBAR_W, h, pv_shown, md_preview_frac(gfx, text, pvd, px, w, h, rc.app.settings.split_frac), md_preview_fits(gfx, text, doc, px, w, h, rc.app.settings.split_frac))
				g_vbar_preview = pvb
				if pvb.shown {plat.quads_draw(gfx, quad_pipe, []plat.Quad{bar_thumb_quad(pvb.S, .V_Preview, bar_hot)})}
			}
		}
		// The divider's line, over both panes and the preview's clip strip.
		plat.quads_draw(gfx, quad_pipe, []plat.Quad{split_line_quad(md_split(doc, w, h, rc.app.settings.split_frac, div_hot), div_hot)})
	}

	// Clip the document to the content box, by repainting the bottom strip.
	//
	// There is no scissor rect in this renderer (see the H_SCROLL cover strip
	// above and the Split preview's repaint, which are the same trick), and the
	// status line is NOT drawn on an opaque band -- it is text on the bare
	// canvas. So anything a content pass puts below doc_content_box's `bot`
	// stays on screen sitting on top of the status bar. Two passes can still do
	// that on purpose: doc_draw's partial last row, and markdown_draw's ONE
	// remaining deliberate overhang -- the `forced` first LINE, spent once, so a
	// pane too short for even one line shows something instead of nothing (see
	// md_block_admit in markdown.odin).
	//
	// The soft-wrap overhang that used to be listed here is gone: batch 17 lays
	// the preview out in BLOCKS, and a block's height comes back from the shaper
	// with its wrapped lines already in it (Md_Layout.h), so the admit test and
	// the advance read the same number.
	//
	// 2026-07-29: admission is now per LINE within a block, not per block, because
	// refusing a whole paragraph left up to a paragraph's height of blank pane
	// under the last heading (the owner, live use) -- "no frame ever shows emptiness".
	// That does NOT widen what overhangs this strip: a line is admitted only when
	// its own bottom edge clears ybot, and the block's trailing decoration (an
	// h1/h2 rule) belongs to its last line's bottom (md_line_bottom), so a heading
	// whose rule will not fit still draws without the rule rather than painting it
	// down here. The `forced` waiver above is the only thing that overhangs, and it
	// is now one line rather than one whole block.
	//
	// Placed after every DOCUMENT pass (editor, grid, preview, both scrollbars,
	// the caret) and before every CHROME pass -- the horizontal scrollbar sits
	// at bot - its height, and the tab rail, menus, palette and status text all
	// draw later -- so it clips content without erasing anything that is allowed
	// to overlap the strip.
	{
		_, cbot := doc_content_box(doc, h)
		plat.quads_draw(gfx, quad_pipe, []plat.Quad{{pos = {0, cbot}, size = {w, h - cbot}, color = doc_canvas_clear()}})
	}

	// Horizontal scrollbar: cells in the text view, columns in the grid, hidden
	// where the content lays out to fit. hscroll_model is the one authority.
	if hb := hscrollbar_geo(doc, er, h, hscroll_model(doc, text, er, char_w)); hb.shown {
		plat.quads_draw(gfx, quad_pipe, []plat.Quad{bar_thumb_quad(hb.S, .H, bar_hot)})
	}

	// Everything from here to the present is CHROME, and it draws through one
	// renderer.Draw_List: appended in paint
	// order, merged into one draw per run of a kind, submitted by the flush just
	// before gfx_end_frame. The document passes above still draw directly.
	dl_store: rd.Draw_List
	dl := &dl_store
	rd.begin(dl, gfx, quad_pipe, text)

	// THE FILTER BAR (find_card's other shape): a row under the chrome, above the
	// first line, in the inset doc_update_top_inset reserved for it; and the one line of
	// text of a list with no lines.
	//
	// Drawn BEFORE the chrome: the menus, the history panel and the palette lie over it.
	if doc.filter && doc.find.active {
		find_card_draw(dl, text, rc.app, doc, window, w)
		filter_empty_draw(dl, text, rc.app, doc, w, rc.px)
	}
	// The empty tab's one hint line (spec, empty_hint.odin), under the chrome.
	empty_hint_draw(dl, text, rc.app, doc, w, rc.px, rc.char_w)

	tabs_draw(dl, text, rc.app, window, w)
	if rc.app.history.open {
		history_draw(dl, text, rc.app, w, h)
	}
	// THE FIND CARD: floating over the top right of
	// the editor, drawn before the menus so the Options menu lies over it.
	// find_card is its one producer (find.odin); the paint is find_card.odin's.
	if !doc.filter {find_card_draw(dl, text, rc.app, doc, window, w)}
	// THE NOTICE CARD (Hearth batch 7, notice.odin): above the footer, under the
	// menus (a footer flyout opens over it).
	notice_draw(dl, text, rc.app, window, w, h)
	sheet_on := sheet_is_open(rc.app)

	// THE FOOTER (Hearth batch 5; footer.odin): one producer, doc_footer_layout,
	// read by this draw, the click, the pointer cursor, the keyboard and the driver.
	//
	// BEFORE the menus. In a short window a bar menu or a context menu reaches
	// down over the footer, and an open menu takes every press on its panel: the
	// footer drawn after it showed cells on the panel that a press did not reach
	// (menubartest found it). A footer flyout sits above the footer either way.
	footer_draw(dl, text, rc.app, doc, w, h)
	if !sheet_on {menu_draw(dl, text, rc.app, window, w, h)}
	// THE FOCUS RING (spec, focus.odin): one draw for the title row, the
	// band and the footer, from the focused control's own layout rect.
	focus_ring_pass(dl, rc.app, doc, text, window, w, h, rc.window != nil && rc.window.kbd_nav)

	// THE SETTINGS SHEET (Hearth batch 8, settings_sheet.odin): its Scrim over
	// the footer too, and a select's panel (the only menu that can be open under
	// it) drawn over the sheet.
	if sheet_on {
		sheet_draw(dl, text, rc.app, w, h)
		// The sheet's ring: the same producer and the same draw as the main
		// window's, over the sheet and under a select's panel.
		focus_ring_pass(dl, rc.app, doc, text, window, w, h, true, .Sheet)
		menu_draw(dl, text, rc.app, window, w, h)
	}

	// The palette is modal: last, so its Scrim dims everything
	// under it -- the find bar and the status bar included, which drew after it
	// until Hearth batch 1.
	if rc.app.palette.active {
		palette_draw(dl, text, rc.app, w, h)
	}
	// THE QUESTION DIALOG (Hearth batch 7, question.odin): over everything,
	// palette included, with its own Scrim -- the window is modal to it.
	question_draw(dl, text, rc.app, w, h)
	focus_ring_pass(dl, rc.app, doc, text, window, w, h, true, .Question)
	// THE TOOLTIP (spec, tooltip.odin): last, over everything. It is drawn
	// only while nothing modal is up (tooltip_target).
	tooltip_draw(dl, text, rc.app, doc, rc.window)

	rd.flush(dl)
	when NEWTPAD_TESTS {g_chrome_runs = dl.runs}
	plat.gfx_end_frame(gfx, 1 if vsync else 0)
}

// Draws the last frame's chrome draw list issued (drawcount reads it).
g_chrome_runs: int

// The live render context. command_dispatch needs it for commands that change
// layout-affecting state (font size), and it takes no rc parameter — the same
// single-window assumption the layout metrics already rest on.
active_render_ctx: ^Render_Ctx

// Scale a 96-DPI design value to this window's DPI. Never returns 0 for a
// positive input: a metric collapsing to zero divides into +Inf downstream
// (rows, columns), and Odin's f32->int on Inf is poison.
dp :: proc(rc: ^Render_Ctx, v: f32) -> f32 {
	s := plat.window_scale(rc.window)
	r := f32(int(v * s + 0.5))
	return max(1, r) if v > 0 else r
}

// Recompute everything derived from the window's DPI. px is rounded so it stays
// an exact key into the glyph cache (Glyph_Key.px is u16) and so char_w/line_h,
// which round off it, land on whole pixels.
metrics_recompute :: proc(rc: ^Render_Ctx) {
	rc.px = dp(rc, BASE_PX)
	rc.line_h = line_height(rc.px)
	rc.char_w = plat.text_char_width(rc.text, rc.px, .Doc) // the document's grid

	// The chrome. Sole writer of these — see the note on their declarations.
	UI_SCALE = plat.window_scale(rc.window)
	UI_PX = dp(rc, UI_PX_96)
	UI_SMALL_PX = dp(rc, UI_SMALL_PX_96)
	UI_QUERY_PX = dp(rc, UI_QUERY_PX_96)
	UI_ROW_PX = dp(rc, UI_ROW_PX_96)
	UI_TITLE_PX = dp(rc, UI_TITLE_PX_96)
	UI_HEAD_PX = dp(rc, UI_HEAD_PX_96)
	TEXT_MARGIN_X = dp(rc, TEXT_MARGIN_X_96)
	TEXT_MARGIN_Y = dp(rc, TEXT_MARGIN_Y_96)
	TAB_STRIP_H = dp(rc, TAB_STRIP_H_96)
	MENU_BAR_H = dp(rc, MENU_BAR_H_96)
	MENU_ITEM_H = dp(rc, MENU_ITEM_H_96)
	MENU_PAD = dp(rc, MENU_PAD_96)
	chrome_apply()
	SCROLLBAR_W = dp(rc, SCROLLBAR_W_96)
	SCROLLBAR_TRACK_W = dp(rc, SCROLLBAR_TRACK_W_96)
	STATUS_BAR_H = dp(rc, STATUS_BAR_H_96)
	RADIUS_MENU_BAR_ITEM = dp(rc, RADIUS_MENU_BAR_ITEM_96)
	RADIUS_ROW = dp(rc, RADIUS_ROW_96)
	RADIUS_TAB = dp(rc, RADIUS_TAB_96)
	RADIUS_PANEL = dp(rc, RADIUS_PANEL_96)
	RADIUS_CARD = dp(rc, RADIUS_CARD_96)
	HISTORY_ROW = dp(rc, HISTORY_ROW_96)
	HISTORY_W = dp(rc, HISTORY_W_96)
	TABLE_HEADER_H = dp(rc, TABLE_HEADER_H_96)
	TABLE_ROW_H = dp(rc, TABLE_ROW_H_96)
	TABLE_CELL_PAD_X = dp(rc, TABLE_CELL_PAD_X_96)
	TABLE_GUTTER_W = dp(rc, TABLE_GUTTER_W_96)

	// The non-client hit-test reads the title row's published rects, and the old
	// ones are at the old DPI: publish the row again now, rather than leave the
	// window answering WM_NCHITTEST from them until the next frame draws.
	// (titlebar_h used to be set here alone -- it was once scaled a second time
	// at a call site, squaring it and pushing the OS drag region into the content.
	// Both writers derive it from the same CHROME_TOP now.) Without an App (a
	// metrics-only caller) the heights are still set and no control is
	// published: the whole title area answers as caption until a frame draws.
	if rc.window != nil {
		rc.window.titlebar_h = i32(CHROME_TOP)
		rc.window.caption_row_h = i32(TAB_STRIP_H)
		rc.window.caption_count = 0
	}
	if rc.app != nil && rc.text != nil && rc.window != nil {
		title_publish(rc.window, title_bar(rc.app, rc.window, rc.text, f32(rc.window.width)))
	}
}

// WM_DPICHANGED calls this, before the window is resized. Glyphs cached at the
// old pixel size are wrong at the new one and would also hold atlas space the
// new size needs, so the atlas is dropped wholesale; the viewport-first rule
// bounds what gets re-rasterized to roughly the visible glyph set.
on_dpi :: proc "contextless" (user: rawptr) {
	context = diag_context()
	rc := (^Render_Ctx)(user)
	metrics_recompute(rc) // also refreshes window.titlebar_h
	plat.text_reset_atlas(rc.text)
}

// The FIRST block of a resize repaint's temp arena, and only the first: a
// runtime.Arena takes another block from the heap when a request does not fit, so
// this is a "how many mallocs" knob and never a correctness one. 256 KB is sized
// against the preview pane's OWN demand, not the whole frame's: measured at a
// realistic pane height (resizetemptest prints this), the preview alone asks for
// 174.7 KB at 2100px and 210.7 KB at 3200px -- both under 256 KB individually, but
// the rest of the frame (editor pane, tab strip, status bar, both scrollbars) draws
// out of the SAME arena before the preview does, so the common case takes a SECOND
// block, not one -- 1-2 mallocs per resize frame, not one. The corrected number
// matters less than it looks: arena_init(256 KB) + arena_destroy measures 3.31
// us/frame steady state (6.41 us when a second block is taken) against a 16,666 us
// budget at 60 Hz -- 0.02-0.04% either way, so the size is not a performance knob
// worth tuning further. The 900px-pane-height, UI_SCALE-1 harness this number comes
// from cannot see either fact on its own; both were measured directly, not read off
// resizetemptest's default sweep.
RESIZE_TEMP_BLOCK :: 256 * 1024

// The temp allocator a resize repaint runs on, and the ONE producer of it, so
// resizetemptest exercises the allocator WM_SIZE actually installs rather than a
// second copy of the same intent that has to agree with it.
//
// GROWING, and that is the whole fix. v0.31.0 used a fixed 64 KB mem.Arena over a
// static buffer, which shipped the crash the owner hit: drag the right window edge in
// markdown Split view and Newtpad died with STATUS_ARRAY_BOUNDS_EXCEEDED inside
// plat.shape_spans. A repaint's temp appetite is not bounded by any constant and
// never was -- changing the WIDTH changes `measure`, which is part of the
// Md_Layout cache key, so every visible block misses the cache and rebuilds, and
// every rebuild puts its draft spans, its string builder and shape_spans' own
// Span_Metrics array on the temp allocator. Past the end of a fixed arena
// mem.Arena returns .Out_Of_Memory; `make`'s #optional_allocator_error drops the
// error, the caller gets a ZERO-LENGTH slice, and shape.odin:246 indexes it.
// Nothing about that is specific to shape_spans -- it was simply the first
// unchecked `make` past the 64 KB mark -- which is why the fix is here and not a
// length guard there.
//
// Per-invocation, which also closes a LATENT second defect in the old code, though
// this one was never demonstrated reachable and the comment used to overclaim that
// it was. The old code re-ran `mem.arena_init` over one shared `@(static)` buffer on
// every entry, so IF on_resize could ever re-enter itself -- e.g. a nested WM_SIZE
// with an outer on_resize still on the stack -- the inner call would reset the
// shared arena's offset to zero and hand out memory the outer call was still
// holding. That is a real aliasing bug in the shared-buffer design, and removing
// the static buffer removes it regardless of whether it was reachable. But
// reachability was NOT shown: on_dpi (above) does not resize the window itself --
// it only calls metrics_recompute and text_reset_atlas, and the SetWindowPos that
// follows a DPI change lives in window.odin's WM_DPICHANGED handler, which runs
// AFTER on_dpi returns, so that path is WM_DPICHANGED -> on_dpi (returns) -> WM_SIZE
// -> one on_resize, not a nested one. The only PeekMessageW/DispatchMessageW pump is
// window_pump_events, called only from the main loop, never from inside
// render_frame. A fault-stack review found exactly one on_resize frame, not two. A
// fresh arena per repaint is correct either way -- it just is not evidence of a
// demonstrated crash, only of a closed latent one -- and costs one heap block per
// resize frame: nothing against the render it is paying for.
resize_temp_begin :: proc(arena: ^runtime.Arena) -> (a: mem.Allocator, ok: bool) {
	if runtime.arena_init(arena, RESIZE_TEMP_BLOCK, context.allocator) != nil {return}
	return runtime.arena_allocator(arena), true
}

resize_temp_end :: proc(arena: ^runtime.Arena) {
	runtime.arena_destroy(arena)
}

// The longest a dirty session goes without a snapshot while input never pauses
// for the 2 s debounce. Chosen against the measured cost (questiontest R9: about
// 0.75 ms per dirty MB in a debug build, ~100 ms at the 128 MB backup cap).
SESSION_SNAPSHOT_MAX_S :: 10.0

// How long after a failed backup write that tab is first tried again. Each retry that fails doubles it, up to BACKUP_RETRY_MAX_S: a
// disk that stays full costs one write per FAILED tab every 5 minutes. A success
// resets it. Per document: a stuck tab never holds back the
// others, which keep the normal autosave cadence. A session.txt that cannot be
// written backs off the whole pass the same way, since nothing is durable then.
BACKUP_RETRY_S :: 10.0
BACKUP_RETRY_MAX_S :: 300.0

// The interval after a failed retry. Pure, so backupfailtest can ask it.
backup_retry_next :: proc(s: f64) -> f64 {
	return min(s * 2, BACKUP_RETRY_MAX_S)
}

// The autosave's schedule beyond the edits themselves.
Autosave_Sched :: struct {
	retry_at:    time.Tick, // the earliest failing tab's retry time (zero: none)
	txt_hold:    time.Tick, // no pass before this: the last session.txt write failed
	txt_retry_s: f64, // that hold's interval, doubling like a tab's
}

// Whether the autosave runs this frame. Pure, so backupfailtest can ask it. New
// edits run on the normal cadence (2 s idle, or overdue); a failing tab's retry
// time runs a pass of its own; a failed session.txt holds every pass back.
autosave_due :: proc(dirty: bool, idle_s: f64, overdue: bool, s: Autosave_Sched, now: time.Tick) -> bool {
	if s.txt_hold != {} && time.tick_diff(s.txt_hold, now) < 0 {return false}
	if dirty && (idle_s > 2 || overdue) {return true}
	return s.retry_at != {} && time.tick_diff(s.retry_at, now) >= 0
}

// After a pass: the next retry time, and the whole-pass hold when session.txt
// failed. Shared by the main loop and backupfailtest's simulation.
autosave_after :: proc(s: ^Autosave_Sched, a: ^App, txt_ok: bool, now: time.Tick) {
	if txt_ok {
		s.txt_hold, s.txt_retry_s = {}, 0
	} else {
		s.txt_retry_s = BACKUP_RETRY_S if s.txt_retry_s == 0 else backup_retry_next(s.txt_retry_s)
		s.txt_hold = time.tick_add(now, time.Duration(s.txt_retry_s * f64(time.Second)))
	}
	s.retry_at = session_next_retry(a)
}

// Logoff / restart / shutdown (WM_QUERYENDSESSION, then WM_ENDSESSION TRUE): every
// unsaved text written where the next start shows it, synchronously from the window
// proc. Windows may end the process at any point after the message returns, so the
// debounced autosave -- up to 2 s behind, or further while typing never pauses -- is
// not enough. Returns whether every text is on disk: false holds the sign-out, and the
// window asks (window.odin). No question is raised or dropped here: another program
// can still cancel the logoff, and then the user's question is still there. When the
// session really ends (`ending`), what can be written is written, with no answer left
// to give (session_keep, forced). Its own arena, like on_resize: this can run in the
// middle of a frame (a modal loop pumps it), and must not touch the frame's.
End_Session_Ctx :: struct {
	app:       ^App,
	owns:      bool, // only the store's owner writes it (main.owns_store)
	can_sweep: bool,
}

on_end_session :: proc "contextless" (user: rawptr, ending: bool) -> bool {
	context = diag_context()
	c := (^End_Session_Ctx)(user)
	if c == nil {return true}
	// A close that is asking has no answer yet that counts here: "Close without saving"
	// is a note (window_close_mark), and the sign-out takes it back.
	clear(&c.app.close_marks)
	arena: runtime.Arena
	scratch, ok := resize_temp_begin(&arena)
	if !ok {
		// Out of memory: nothing can be written, so a text the last autosave does not
		// hold is a reason to wait.
		for d in c.app.docs {if d != nil && doc_unsaved(d) && !(d.backup_good && d.backup_rev == d.revision) {return false}}
		return !session_risk_known(c.app, c.owns)
	}
	defer resize_temp_end(&arena)
	context.temp_allocator = scratch
	app_settle_cell_edits(c.app) // an open grid cell's text is unsaved work too
	risks := session_keep(c.app, c.owns, c.can_sweep, forced = ending)
	// The clean tabs and their places too: with nothing unsaved session_keep writes
	// no session.txt.
	if c.owns {session_save(c.app, c.can_sweep)}
	base.log_info("end session (%s): session snapshot written, %d text(s) not kept", "ending" if ending else "query", len(risks))
	return len(risks) == 0
}

// WM_SIZE calls this so the content re-renders live during a resize. It runs from
// the "system" window proc (no Odin context) and uses a private growing arena so
// it never disturbs the main loop's temp allocator (see resize_temp_begin).
on_resize :: proc "contextless" (user: rawptr) {
	context = diag_context()
	rc := (^Render_Ctx)(user)
	if rc.window.width <= 0 || rc.window.height <= 0 {return}
	// Resize the swapchain and RTV FIRST, unconditionally, before anything that can
	// fail. gfx_resize / gfx_create_rtv (gfx.odin) allocate no Odin memory, so this
	// is free and cannot be the thing that fails below. It must not be gated on the
	// arena: v0.31.0 called gfx_resize unconditionally because arena_init could not
	// fail; now that it can, gating gfx_resize on `ok` would mean an arena failure on
	// the LAST WM_SIZE of a drag leaves gfx.width/height stuck at the stale size
	// permanently -- window.resized is only set pre-callback (startup, see
	// window.odin's WM_SIZE handler), so no later WM_SIZE re-syncs it once this
	// callback is installed, and every frame after draws a viewport that disagrees
	// with the window: content outside the viewport, hit-tests that disagree with
	// the draw (the project rules Shape B), until the next resize that happens to succeed.
	plat.gfx_resize(rc.gfx, rc.window.width, rc.window.height)
	// A lost device draws nothing. After a FAILED recovery there is no context at
	// all, and the save-and-close box's modal loop still delivers WM_SIZE (a
	// restore from minimized, the display change of the same driver update):
	// render_frame would Map through a nil context. The frame loop recovers or
	// closes; a resize repaint never does either.
	if plat.gfx_is_lost(rc.gfx) {return}
	arena: runtime.Arena
	scratch, ok := resize_temp_begin(&arena)
	// Out of memory before the repaint even starts: skip the CONTENT repaint this
	// frame rather than run it on the main loop's arena, which an outer frame may be
	// mid-way through. The swapchain is already correctly sized above, so the only
	// cost of skipping here is one frame that does not repaint, not a desynced
	// viewport. The OS sends another WM_SIZE for the next mouse position.
	if !ok {return}
	defer resize_temp_end(&arena)
	context.temp_allocator = scratch
	render_frame(rc, false) // immediate (allow-tearing) present: smooth live resize
}
