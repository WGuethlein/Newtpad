#+build-project-name !product
// Layer: program -- the Settings sheet's tests.
//
// Two halves:
//   * sheet_settings_test (run by settingstest, no GPU): every key in
//     settings.txt has a control on the sheet or a reason it is file-only; every
//     control moves exactly the key it names; the sheet round-trips through a
//     restart (sheet -> store -> load -> what the sheet shows); a v0.117.0 and a
//     v0.124.0 settings file load with every value kept.
//   * sheet_test (`sheettest`, a headless device): the seam -- what the sheet
//     DRAWS against what a press reaches -- at 100/125/150/200 % and at the
//     window's minimum, 640 x 480 and 1280 x 800, every section and the Font
//     screen, at the top, the middle and the bottom of the scroll; a real press
//     on every control moves its key; every row can be scrolled into view; the
//     keyboard (Tab, arrows, Space, Esc); the scrim and x close it; Follow
//     Windows reacts to a system flip while it shows; a question draws and takes
//     input over it.
package main

import "core:fmt"
import "core:strings"
import "core:time"
import base "src:base"
import plat "src:platform"
import ui "src:ui"

when NEWTPAD_TESTS {

	@(private = "file")
	st_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	// The keys a sheet control writes. A key in settings.txt must be here or in
	// SHEET_FILE_ONLY, or the test fails: a setting nobody can reach is lost.
	@(private = "file")
	Key_Ctl :: struct {
		key: string,
		ctl: Sheet_Ctl,
	}
	@(private = "file")
	SHEET_KEY_CTL := [?]Key_Ctl {
		{"restore_session", .Restore_Session},
		{"remember_views", .Remember_Views},
		{"md_default", .Md_Default},
		{"table_default", .Table_Default},
		{"html_remote_images", .Remote_Images},
		{"theme_name", .Theme},
		{"theme_name", .More_Themes},
		{"menu_bar_row", .Menu_Bar},
		{"font_family", .Text_Font},
		{"font_family", .Font_List},
		{"preview_font", .Reading_Font},
		{"zoom_pct", .Zoom},
		{"wrap_default", .Wrap_Default},
		{"tab_width", .Tab_Width},
		{"reflow_col", .Reflow_Col},
		{"gutter", .Gutter},
		{"caret_blink", .Caret_Blink},
		{"current_line", .Current_Line},
		{"link_style", .Links},
		{"font_style", .Font_Style},
		{"font_size", .Font_Size},
		{"update_auto", .Update_Auto},
	}
	// Keys with no control, and why (the project notes lists them too).
	@(private = "file")
	SHEET_FILE_ONLY := [?][2]string {
		{"split_frac", "set by dragging the Split view's divider"},
		{"table_header_mode", "set from the table's own header menu, per file shape"},
		{"md_column", "set from the Read view's column control"},
		{"field_wrap_types", "learned per file type from View > Wrap fields"},
		{"trusted_servers", "added by the network link question's Always open; Advanced lists it with a Remove per row (trustedtest)"},
		{"html_default", "learned from the view of the last HTML file, under Remember last view (HTML reader Q1: no row)"},
		{"gfx_note_shown", "remembers that the one-time software-drawing note was shown (owner decision D1: no row)"},
		{"log_hint_shown", "remembers that the hint about the filter was shown once (log_hint.odin: no row)"},
	}

	// settings.txt as key -> value.
	@(private = "file")
	st_kv :: proc(body: string) -> map[string]string {
		m := make(map[string]string, 32, context.temp_allocator)
		for line in strings.split_lines(body, context.temp_allocator) {
			l := strings.trim_space(line)
			if l == "" || strings.has_prefix(l, "newtpad-settings") {continue}
			sp := strings.index_byte(l, ' ')
			if sp < 0 {m[l] = "";continue}
			m[l[:sp]] = l[sp + 1:]
		}
		return m
	}

	// The keys whose values differ between two settings.
	@(private = "file")
	st_diff :: proc(a, b: Settings) -> []string {
		ka, kb := st_kv(settings_serialize(a)), st_kv(settings_serialize(b))
		out := make([dynamic]string, 0, 4, context.temp_allocator)
		for k, v in ka {if kb[k] != v {append(&out, k)}}
		for k in kb {if _, ok := ka[k]; !ok {append(&out, k)}}
		return out[:]
	}

	@(private = "file")
	st_key_of :: proc(ctl: Sheet_Ctl) -> string {
		for kc in SHEET_KEY_CTL {if kc.ctl == ctl {return kc.key}}
		return ""
	}

	// Every section's model, and the Font screen's, for an App.
	@(private = "file")
	st_find_anywhere :: proc(app: ^App, ctl: Sheet_Ctl) -> (sec: Sheet_Section, font: bool, found: bool) {
		saved_sec, saved_font := app.sheet.section, app.sheet.font
		defer app.sheet.section, app.sheet.font = saved_sec, saved_font
		for f in ([]bool{false, true}) {
			for s in Sheet_Section {
				if f && s != .Appearance {continue}
				app.sheet.section, app.sheet.font = s, f
				m: Sheet_Model
				sheet_model(app, &m)
				if r, _ := sheet_find(&m, ctl); r >= 0 {return s, f, true}
			}
		}
		return {}, false, false
	}

	// Change the setting behind `ctl` the way its control does: the procs a press
	// or a key calls. Returns false when the control has nothing to change to here
	// (one font installed, say).
	@(private = "file")
	st_act :: proc(app: ^App, ctl: Sheet_Ctl) -> bool {
		sec, font, ok := st_find_anywhere(app, ctl)
		if !ok {return false}
		app.sheet.section, app.sheet.font = sec, font
		m: Sheet_Model
		sheet_model(app, &m)
		r, k := sheet_find(&m, ctl)
		p := m.rows[r].parts[k]
		#partial switch p.kind {
		case .Switch:
			sheet_toggle(app, ctl)
		case .Segments:
			n := len(p.labels)
			if ctl == .Reading_Font {n = 2} // a third segment is the old value: not pickable
			sheet_seg_pick(app, ctl, (max(m.sel[r][k], 0) + 1) % n)
		case .Stepper:
			sheet_step(app, ctl, -1 if m.hi[r][k] else 1)
		case .Select:
			sheet_select_open(app, ctl, {}, false)
			defer menu_close(app)
			for j in 0 ..< app.sheet.menu_n {
				it := app.sheet.menu_items[j]
				if it.cmd != .Settings_Pick || sheet_item_checked_for_test(app, it) {continue}
				sheet_pick(app, j)
				return true
			}
			return false
		case .List:
			for fi in m.fonts {
				if font_choices[fi] != app.settings.font_family {sheet_font_set(app, fi);return true}
			}
			return false
		case:
			return false
		}
		return true
	}

	sheet_settings_test :: proc() -> (bad: int) {
		fmt.println("--- the Settings sheet and the store (Hearth batch 8) ---")
		font_choices_refresh()
		a: App
		menu_init(&a.menu)
		a.settings = settings_default()
		defer app_destroy(&a)

		// 0. "Images from the internet" (HTML reader T8) is shown only while a file
		// type has the reader, so the sheet never has a row that sets something
		// nothing reads. The reader ships (T9): the row is there, and with the
		// reader taken off the table (test only) it is gone.
		{
			was := FILE_TYPES[.Html].reader
			st_chk(&bad, was == .Html, fmt.tprintf("the product ships the reader: FILE_TYPES[.Html].reader is %v", was))
			FILE_TYPES[.Html].reader = .None
			_, _, found := st_find_anywhere(&a, .Remote_Images)
			st_chk(&bad, !found, "with no type in the HTML reader, the sheet has no \"Images from the internet\" row")
			FILE_TYPES[.Html].reader = .Html
			sec, _, on := st_find_anywhere(&a, .Remote_Images)
			st_chk(&bad, on && sec == .General, fmt.tprintf("with the reader on, the row is in General (%v %v)", on, sec))
			if on && sec == .General {
				a.sheet.section = .General
				m: Sheet_Model
				sheet_model(&a, &m)
				r, k := sheet_find(&m, .Remote_Images)
				row := m.rows[r]
				p := row.parts[k]
				ok := row.label == "Images from the internet" && row.desc == "For HTML files in Read and Split. Ask shows a box you click to load them. The sites can see that you opened the file." && len(p.labels) == 2 && p.labels[0] == "Ask" && p.labels[1] == "Load" && m.sel[r][k] == 0
				st_chk(&bad, ok, fmt.tprintf("its title, description and segments are the spec's, Ask picked by default (%q / %v / sel %d)", row.label, p.labels, m.sel[r][k]))
				a.sheet.section = {}
			}
		}
		defer FILE_TYPES[.Html].reader = .Html

		// 1. Every key has a control, or a reason.
		{
			keys := st_kv(settings_serialize(settings_default()))
			missing := 0
			for k in keys {
				has := false
				for kc in SHEET_KEY_CTL {if kc.key == k {has = true}}
				for f in SHEET_FILE_ONLY {if f[0] == k {has = true}}
				if !has {
					missing += 1
					fmt.printfln("  FAIL key %q has no control on the sheet and is not listed as file-only", k)
				}
			}
			st_chk(&bad, missing == 0 && len(keys) == 28, fmt.tprintf("each of the %d keys in settings.txt has a control (%d) or is file-only with a reason (%d)", len(keys), len(SHEET_KEY_CTL), len(SHEET_FILE_ONLY)))
			absent := 0
			for kc in SHEET_KEY_CTL {
				if _, _, ok := st_find_anywhere(&a, kc.ctl); !ok {
					absent += 1
					fmt.printfln("  FAIL the %v control (key %s) is on no page of the sheet", kc.ctl, kc.key)
				}
			}
			st_chk(&bad, absent == 0, "...and every one of those controls is on a page of the sheet")
		}

		// 2. Every control moves exactly its own key.
		{
			wrong := 0
			for kc in SHEET_KEY_CTL {
				before := a.settings
				before.theme_name = strings.clone(a.settings.theme_name, context.temp_allocator)
				before.font_family = strings.clone(a.settings.font_family, context.temp_allocator)
				before.preview_font = strings.clone(a.settings.preview_font, context.temp_allocator)
				if !st_act(&a, kc.ctl) {
					fmt.printfln("  note %v: nothing to change to on this PC, skipped", kc.ctl)
					continue
				}
				d := st_diff(before, a.settings)
				ok := len(d) == 1 && d[0] == kc.key
				if !ok {
					wrong += 1
					fmt.printfln("  FAIL %v changed %v, not just %s", kc.ctl, d, kc.key)
				}
				// The store has the new value: the control saved it.
				disk := settings_load()
				if st_kv(settings_serialize(disk))[kc.key] != st_kv(settings_serialize(a.settings))[kc.key] {
					wrong += 1
					fmt.printfln("  FAIL %v: settings.txt does not hold the new %s", kc.ctl, kc.key)
				}
			}
			st_chk(&bad, wrong == 0, fmt.tprintf("each of the %d controls moves exactly the key it names, and saves it", len(SHEET_KEY_CTL)))
		}

		// 3. Round trip: sheet -> store -> restart -> shown. Every control off its
		// default, then a fresh App loads the file and shows the same sheet.
		{
			a.settings = settings_default()
			for kc in SHEET_KEY_CTL {
				if kc.ctl == .More_Themes || kc.ctl == .Font_List {continue} // their keys are moved by Theme / Text font
				st_act(&a, kc.ctl)
			}
			changed := st_diff(settings_default(), a.settings)
			b: App
			menu_init(&b.menu)
			b.settings = settings_load()
			defer app_destroy(&b)
			same := len(st_diff(a.settings, b.settings)) == 0
			st_chk(&bad, same && len(changed) >= 15, fmt.tprintf("%d settings moved off their defaults through the sheet come back from settings.txt unchanged%s", len(changed), "" if same else fmt.tprintf(" -- differ: %v", st_diff(a.settings, b.settings))))
			shown_wrong := 0
			for f in ([]bool{false, true}) {
				for s in Sheet_Section {
					if f && s != .Appearance {continue}
					a.sheet.section, a.sheet.font = s, f
					b.sheet.section, b.sheet.font = s, f
					ma, mb: Sheet_Model
					sheet_model(&a, &ma)
					sheet_model(&b, &mb)
					for r in 0 ..< ma.n {
						for k in 0 ..< ma.rows[r].n {
							pa, pb := ma.rows[r].parts[k], mb.rows[r].parts[k]
							la := strings.join(pa.labels, "|", context.temp_allocator)
							lb := strings.join(pb.labels, "|", context.temp_allocator)
							if pa.on != pb.on || ma.sel[r][k] != mb.sel[r][k] || la != lb {
								shown_wrong += 1
								fmt.printfln("  FAIL after a restart %v shows on=%v sel=%d %q, before it showed on=%v sel=%d %q", ma.ctl[r][k], pb.on, mb.sel[r][k], lb, pa.on, ma.sel[r][k], la)
							}
						}
					}
				}
			}
			st_chk(&bad, shown_wrong == 0, "...and after the restart every control on every page shows what it showed before")
		}

		// 4. Settings files written by v0.117.0 and v0.124.0 load with every value.
		{
			V117 :: "newtpad-settings 1\nrestore_session 0\nshow_menu_bar 0\nwrap_default 1\nfont_size 18\nzoom_pct 125\ntab_width 2\nreflow_col 72\nfont_family Cascadia Mono\nfont_style 2\nui_font_family Segoe UI\nlink_style 1\nsplit_frac 0.4000\nmd_default 1\ntable_default 1\ntable_header_mode 1\nmd_column 0\nremember_views 0\ncaret_blink 0\ncurrent_line 1\ngutter 1\npreview_font Georgia\ntheme_name Obsidian Dark\nfield_wrap_types json,md\n"
			V124 :: "newtpad-settings 1\nrestore_session 0\nmenu_bar_row 1\nwrap_default 1\nfont_size 18\nzoom_pct 125\ntab_width 2\nreflow_col 72\nfont_family Cascadia Mono\nfont_style 2\nlink_style 2\nsplit_frac 0.4000\nmd_default 2\ntable_default 1\ntable_header_mode 2\nmd_column 3\nremember_views 0\ncaret_blink 0\ncurrent_line 1\ngutter 1\npreview_font Palatino Linotype\ntheme_name Light\nfield_wrap_types json\n"
			path, _ := settings_path()
			Legacy :: struct {
				name, body: string,
			}
			for v in ([]Legacy{{"v0.117.0", V117}, {"v0.124.0", V124}}) {
				plat.file_write_atomic(path, transmute([]u8)v.body)
				s := settings_load()
				want := st_kv(v.body)
				got := st_kv(settings_serialize(s))
				lost := 0
				for k, val in want {
					if k == "show_menu_bar" || k == "ui_font_family" {continue} // removed / the design: read and ignored
					// The theme's old name comes back as its new one (theme_name_now).
					if got[k] != ("Graphite Dark" if val == "Obsidian Dark" else val) {
						lost += 1
						fmt.printfln("  FAIL %s: %s %q comes back as %q", v.name, k, val, got[k])
					}
				}
				st_chk(&bad, lost == 0, fmt.tprintf("a %s settings.txt loads with every value it holds, and saves them back unchanged", v.name))
				// What the sheet shows for it.
				c: App
				menu_init(&c.menu)
				c.settings = s
				c.sheet.section = .Appearance
				m: Sheet_Model
				sheet_model(&c, &m)
				tr, tk := sheet_find(&m, .Theme)
				mr, mk := sheet_find(&m, .More_Themes)
				rr, rk := sheet_find(&m, .Reading_Font)
				ok := true
				if v.name == "v0.117.0" {
					// Obsidian Dark: no segment lit, the select names it; Georgia is Serif.
					ok = m.sel[tr][tk] == -1 && m.rows[mr].parts[mk].labels[0] == "Graphite Dark" && m.sel[rr][rk] == 1
				} else {
					// Light lit; Palatino is an older family: a third segment names it.
					rl := m.rows[rr].parts[rk].labels
					ok = m.sel[tr][tk] == 1 && m.rows[mr].parts[mk].labels[0] == "More themes" && m.sel[rr][rk] == 2 && len(rl) == 3 && rl[2] == "Palatino Linotype"
				}
				st_chk(&bad, ok, fmt.tprintf("...and the sheet shows its theme and reading font as they are (%s)", v.name))
			}
			settings_save(settings_default())
		}
		return
	}

	// The checked proc of a select's rows, reachable from here.
	@(private = "file")
	sheet_item_checked_for_test :: proc(app: ^App, it: Menu_Item) -> bool {
		return it.checked != nil && it.checked(app, it)
	}

	// --- sheettest ------------------------------------------------------------------

	@(private = "file")
	St_Gpu :: struct {
		h:  Headless_Gpu,
		a:  App,
		rc: Render_Ctx,
	}

	@(private = "file")
	st_gpu_app :: proc(g: ^St_Gpu, dpi: u32) {
		g.h.window.dpi = dpi
		menu_init(&g.a.menu)
		g.a.settings = settings_default()
		g.a.settings.theme_name = "Dark"
		g_theme = theme_resolve("Dark")
		app_new_scratch(&g.a)
		g.rc = Render_Ctx{&g.h.gfx, &g.h.text, &g.h.quads, &g.a, &g.h.window, 0, 0, 0, true}
		active_render_ctx = &g.rc
		BASE_PX = f32(clamp(g.a.settings.font_size, FONT_SIZE_MIN, FONT_SIZE_MAX))
		metrics_recompute(&g.rc)
	}

	// One frame's glyphs.
	@(private = "file")
	st_glyphs :: proc(g: ^St_Gpu) -> [dynamic]plat.Text_Instance {
		out := make([dynamic]plat.Text_Instance, context.temp_allocator)
		render_frame(&g.rc, false)
		plat.draw_capture(&out)
		render_frame(&g.rc, false)
		plat.draw_capture(nil)
		return out
	}

	// The Text font list: the real-click pass picked the row
	// labeled "MingLiU_MSCS-ExtB" and got MS Gothic in one instance and ISOCT in
	// another. Every row, in the select and on the Font screen, must set exactly the
	// family it names; the list has one order (sorted, case-folded) however the scan's
	// map iterates; and a scan landing while the sheet is open must not move a row
	// between the frame that drew it and the press that picks it.
	@(private = "file")
	st_font_rows :: proc(g: ^St_Gpu, W, H: f32) -> (bad: int) {
		fmt.println("-- the Text font list: one order, and every row sets its own label --")
		// Wait for the system scan, so the list holds the scanned families too (the
		// order bug lived in them: plat.font_scan returns a map's iteration order).
		font_scan_kick()
		for i := 0; i < 600 && !font_scan_landed(); i += 1 {time.sleep(100 * time.Millisecond)}
		landed := font_scan_landed()
		font_choices_refresh()
		// Heap, not temp: font_scan frees the temp allocator after every file it reads.
		first := make([]string, len(font_choices))
		defer delete(first)
		copy(first, font_choices[:])
		// A second scan is a second map with its own seed: its iteration order is
		// the one that differed between two starts. (Its strings are left to the
		// process: a test mode exits.)
		rescan := plat.font_scan(context.allocator)
		plat.font_scan_publish(rescan)
		font_choices_refresh_from(rescan)
		same := len(first) == len(font_choices)
		if same {for s, i in first {if s != font_choices[i] {same = false;break}}}
		st_chk(&bad, same, fmt.tprintf("two builds of the list, from two scans, give one order (%d families, scan landed: %v)", len(font_choices), landed))
		sorted := true
		for i in 1 ..< len(font_choices) {if font_name_less(font_choices[i], font_choices[i - 1]) {sorted = false}}
		st_chk(&bad, sorted, "the list is sorted, case-insensitively")
		plat.font_scan_publish(nil)

		// The select: every row, picked, sets exactly its own text.
		sheet_open(&g.a, false)
		sheet_section_set(&g.a, .Appearance)
		free_all(context.temp_allocator)
		L, m := sheet_layout_for(&g.a, &g.h.text, W, H)
		r, k := sheet_find(m, .Text_Font)
		box := L.rows[r].parts[k].r
		wrong, n := 0, 0
		first_wrong := ""
		for j := 0; ; j += 1 {
			sheet_select_open(&g.a, .Text_Font, box, false)
			if j >= g.a.sheet.menu_n {menu_close(&g.a);break}
			label := strings.clone(g.a.sheet.menu_items[j].text, context.temp_allocator)
			g.a.menu.ctx_payload = j
			command_dispatch(.Settings_Pick, {}, &g.a, &g.h.window, &g.h.text, 20)
			n += 1
			if g.a.settings.font_family != label {
				wrong += 1
				if first_wrong == "" {first_wrong = fmt.tprintf(" -- first: row %d %q set %q", j, label, g.a.settings.font_family)}
			}
			menu_close(&g.a)
		}
		st_chk(&bad, wrong == 0 && n == min(len(font_choices), SHEET_MENU_MAX), fmt.tprintf("each of %d rows of the Text font select sets exactly its own label%s", n, first_wrong))
		sheet_close(&g.a)

		// The Font screen: a press on each shown row sets the family drawn there, at
		// three scroll positions -- and with a rebuild of the list pending. A marker
		// family put in front of the list stands for "a scan landed after the open":
		// the sheet must not rebuild the list until it is opened again.
		sheet_open(&g.a, true)
		inject_at(&font_choices, 0, "!marker, not a font")
		wrong, n = 0, 0
		first_wrong = ""
		for pass in 0 ..< 3 {
			free_all(context.temp_allocator)
			L2, m2 := sheet_layout_for(&g.a, &g.h.text, W, H)
			r2, k2 := sheet_find(m2, .Font_List)
			p := L2.rows[r2].parts[k2]
			for c in 0 ..< p.n_items {
				j := p.first + c
				if j >= len(m2.fonts) {break}
				want := font_choices[m2.fonts[j]]
				if want == "!marker, not a font" {continue}
				want = strings.clone(want, context.temp_allocator)
				st_press(g, p.items[c].x + p.items[c].w * 0.5, p.items[c].y + p.items[c].h * 0.5)
				n += 1
				if g.a.settings.font_family != want {
					wrong += 1
					if first_wrong == "" {first_wrong = fmt.aprintf(" -- first: pass %d row %d drawn %q set %q", pass, c, want, g.a.settings.font_family)} // heap: the next pass frees temp
				}
			}
			g.a.sheet.font_first += 7 * (pass + 1)
		}
		// The keyboard reads the rows the list SHOWS (it gives rows up to fit the
		// first screen): with the last family selected, the reveal puts it on a
		// drawn row, and a page is the rows shown.
		if len(font_choices) > 12 {
			g.a.sheet.font_first = 0
			sheet_font_set(&g.a, len(font_choices) - 1)
			sheet_font_reveal(&g.a)
			free_all(context.temp_allocator)
			L3, m3 := sheet_layout_for(&g.a, &g.h.text, W, H)
			r3, k3 := sheet_find(m3, .Font_List)
			if r3 < 0 {
				// (A press above that missed the list closed the screen.)
				st_chk(&bad, false, "the Font screen is still open after a press on each of its rows")
				return
			}
			p3 := L3.rows[r3].parts[k3]
			sel := m3.sel[r3][k3]
			st_chk(&bad, sheet_font_vis(&g.a) == p3.vis && p3.vis < SHEET_FONT_VIS, fmt.tprintf("at 1280 x 800 the list shows %d rows (asked for %d), and the keyboard reads that number (%d)", p3.vis, SHEET_FONT_VIS, sheet_font_vis(&g.a)))
			st_chk(&bad, sel == len(m3.fonts) - 1 && sel >= p3.first && sel < p3.first + p3.n_items, fmt.tprintf("the last family, selected, is on a row that is drawn (row %d, rows %d..%d drawn)", sel, p3.first, p3.first + p3.n_items - 1))
			g.a.sheet.focus = .Font_List
			st_key(g, .Home)
			st_key(g, .Page_Down)
			_, m4 := sheet_layout_for(&g.a, &g.h.text, W, H)
			st_chk(&bad, m4.sel[r3][k3] == p3.vis, fmt.tprintf("Page Down from the first family moves by the rows shown (to row %d, %d shown)", m4.sel[r3][k3], p3.vis))
		}
		kept := len(font_choices) > 0 && font_choices[0] == "!marker, not a font"
		st_chk(&bad, wrong == 0 && n > 0, fmt.tprintf("a press on each of %d shown Font screen rows sets the family drawn there%s", n, first_wrong))
		st_chk(&bad, kept, "the list is not rebuilt while the sheet is open (a scan that lands shows at the next open)")
		sheet_close(&g.a)
		sheet_open(&g.a, false)
		gone := len(font_choices) == 0 || font_choices[0] != "!marker, not a font"
		st_chk(&bad, gone, "the next open rebuilds it")
		sheet_close(&g.a)
		return
	}

	// A press at (x, y) through the frame's own input path.
	@(private = "file")
	st_press :: proc(g: ^St_Gpu, x, y: f32) -> Command_Id {
		w := &g.h.window
		w.mouse_x, w.mouse_y = i32(x), i32(y)
		w.mouse_pressed = true
		w.mouse_down = true
		cmd := test_frame_input(&g.a, w, &g.h.text)
		w.mouse_down = false
		test_frame_input(&g.a, w, &g.h.text) // the release
		return cmd
	}

	@(private = "file")
	st_key :: proc(g: ^St_Gpu, key: plat.Key, ctrl := false, shift := false) {
		w := &g.h.window
		test_key(w, key, ctrl, shift)
		test_frame_input(&g.a, w, &g.h.text)
	}

	@(private = "file")
	st_char :: proc(g: ^St_Gpu, r: rune) {
		w := &g.h.window
		test_char(w, r)
		test_frame_input(&g.a, w, &g.h.text)
	}

	@(private = "file")
	r_in :: proc(r: ui.Rect, x, y: f32) -> bool {return x >= r.x && x < r.x + r.w && y >= r.y && y < r.y + r.h}

	// The seam at one window size and DPI: every page, three scrolls.
	@(private = "file")
	st_seam_case :: proc(bad: ^int, W, H: i32, dpi: u32, first: ^string) -> (n_ok, n_all: int) {
		g := new(St_Gpu)
		defer free(g)
		if !headless_gpu_init(&g.h, W, H, "sheettest") {bad^ += 1;return}
		defer headless_gpu_destroy(&g.h)
		st_gpu_app(g, dpi)
		defer {active_render_ctx = nil;app_destroy(&g.a)}
		Gk :: struct {pos, size, uv_min, uv_max: [2]f32}
		base_g := make(map[Gk]int, 256, context.temp_allocator)
		for gl in st_glyphs(g) {base_g[Gk{gl.pos, gl.size, gl.uv_min, gl.uv_max}] += 1}
		fW, fH := f32(W), f32(H)
		pages := 0
		// The last page: About again, licensed with a business key,
		// whose License line is the longest a realistic key gives.
		BUSINESS :: len(Sheet_Section) + 1
		for page in 0 ..= BUSINESS {
			if page == len(Sheet_Section) {
				sheet_open(&g.a, true)
			} else if page == BUSINESS {
				seed := LICENSE_TEST_SEED
				lic, lok := base.license_sign(seed[:], "t1", "Dana Smith-Okonkwo", "txn_01business", {2026, 12, 19}, {2029, 12, 19}, "Acme Widgets International LLC", 250)
				g.a.license = {have = lok, lic = lic}
				sheet_open(&g.a, false)
				sheet_section_set(&g.a, .About)
			} else {
				sheet_open(&g.a, false)
				sheet_section_set(&g.a, Sheet_Section(page))
			}
			L0, m0 := sheet_layout_for(&g.a, &g.h.text, fW, fH)
			if page == BUSINESS {
				// The business line wraps but is never cut (ellipsized).
				lr := -1
				for r in 0 ..< m0.n {if m0.rows[r].label == "License" {lr = r}}
				n_all += 1
				ok := g.a.license.have && lr >= 0 && strings.contains(m0.rows[lr].desc, "Acme Widgets International LLC (250 seats)") && !L0.rows[lr].cut
				if ok {n_ok += 1} else {st_chk(bad, false, fmt.tprintf("%dx%d @%d%% About, a business key: the License line is shown whole (%q, row %d)", W, H, dpi * 100 / 96, m0.rows[lr].desc if lr >= 0 else "", lr))}
			}
			// The Font screen at 1280 x 800 (DIP): the preview and the whole family
			// list are on the first screen, the preview above the list. (The preview
			// was the last row, below the fold, under a seven-row list.)
			if page == len(Sheet_Section) && f32(W) >= 1280 * f32(dpi) / 96 {
				pr, pk := sheet_find(m0, .Font_Preview)
				lr, lk := sheet_find(m0, .Font_List)
				n_all += 1
				ok := pr >= 0 && lr >= 0
				if ok {
					pv, ls := L0.rows[pr].parts[pk], L0.rows[lr].parts[lk]
					ok = pv.inside && ls.inside && pv.r.y + pv.r.h <= ls.r.y && ls.vis >= ui.SHEET_LIST_MIN && ls.n_items == min(ls.vis, len(m0.fonts))
					st_chk(bad, ok, fmt.tprintf("%dx%d @%d%% Font screen, not scrolled: the preview (%.0f..%.0f) and the list (%.0f..%.0f, %d rows) are both shown in the body (%.0f..%.0f), the preview first", W, H, dpi * 100 / 96, pv.r.y, pv.r.y + pv.r.h, ls.r.y, ls.r.y + ls.r.h, ls.vis, L0.body.y, L0.body.y + L0.body.h))
				} else {
					st_chk(bad, false, "the Font screen has a preview and a list")
				}
				if ok {n_ok += 1}
			}
			for which in 0 ..< 3 {
				scrolls := [3]f32{0, L0.max_scroll * 0.5, L0.max_scroll}
				g.a.sheet.scroll = scrolls[which]
				if which > 0 && L0.max_scroll <= 0 {continue}
				L, m := sheet_layout_for(&g.a, &g.h.text, fW, fH)
				glyphs := st_glyphs(g)
				why := ""
				bg := base_g
				used := make(map[Gk]int, 64, context.temp_allocator)
				// Glyphs the sheet drew: everything not in the frame under it.
				out_card, straddle, cut := 0, 0, 0
				inked := make(map[[2]int]int, 64, context.temp_allocator)
				for gl in glyphs {
					if gl.size.x <= 0 || gl.size.y <= 0 {continue}
					key := Gk{gl.pos, gl.size, gl.uv_min, gl.uv_max}
					if n, under := bg[key]; under && used[key] < n {used[key] += 1;continue}
					x0, y0, x1, y1 := gl.pos.x, gl.pos.y, gl.pos.x + gl.size.x, gl.pos.y + gl.size.y
					c := L.sheet
					if x0 < c.x - 1 || x1 > c.x + c.w + 1 || y0 < c.y - 1 || y1 > c.y + c.h + 1 {
						out_card += 1
						if why == "" {why = fmt.tprintf("glyph %.0f..%.0f x %.0f..%.0f outside the sheet", x0, x1, y0, y1)}
						continue
					}
					// Inside the body's columns: wholly inside the body's viewport, or
					// it would be a clipped line (there is no scissor).
					b := L.body
					if x0 >= b.x && x1 <= b.x + b.w && y1 > b.y && y0 < b.y + b.h {
						if y0 < b.y - 1 || y1 > b.y + b.h + 1 {
							cut += 1
							if why == "" {why = fmt.tprintf("glyph %.0f..%.0f straddles the body's edge %.0f..%.0f", y0, y1, b.y, b.y + b.h)}
						}
					}
					// Which control it inks: wholly inside, or straddling one.
					for ri in 0 ..< L.n_rows {
						for k in 0 ..< L.rows[ri].n {
							p := L.rows[ri].parts[k]
							if !p.inside || p.kind == .Box || p.kind == .List {continue}
							r := p.r
							if !(x0 < r.x + r.w && x1 > r.x && y0 < r.y + r.h && y1 > r.y) {continue}
							if x0 >= r.x - 1 && x1 <= r.x + r.w + 1 && y0 >= r.y - 1 && y1 <= r.y + r.h + 1 {
								inked[{ri, k}] += 1
							} else {
								straddle += 1
								if why == "" {why = fmt.tprintf("%v: a glyph %.1f..%.1f x %.1f..%.1f straddles its edge %.1f..%.1f x %.1f..%.1f", m.ctl[ri][k], x0, x1, y0, y1, r.x, r.x + r.w, r.y, r.y + r.h)}
							}
						}
					}
				}
				// Each shown control with a label holds ink; each answers a press at
				// its center (the producer's word, through ui.sheet_hit); a hidden one
				// answers nothing.
				empty, missed, leaked := 0, 0, 0
				for ri in 0 ..< L.n_rows {
					for k in 0 ..< L.rows[ri].n {
						p := L.rows[ri].parts[k]
						cx, cy := p.r.x + p.r.w * 0.5, p.r.y + p.r.h * 0.5
						h := ui.sheet_hit(L, cx, cy)
						hits := h.kind == .Part && h.row == ri && h.part == k
						if p.inside {
							if !hits {missed += 1;if why == "" {why = fmt.tprintf("%v: its center answers %v", m.ctl[ri][k], h)}}
							has_text := p.kind == .Segments || p.kind == .Stepper || p.kind == .Select || p.kind == .Button || p.kind == .Primary || p.kind == .Link
							if has_text && inked[{ri, k}] == 0 {empty += 1;if why == "" {why = fmt.tprintf("%v holds no glyph", m.ctl[ri][k])}}
						} else if hits && r_in(L.body, cx, cy) {
							leaked += 1
							if why == "" {why = fmt.tprintf("%v is not drawn but answers a press", m.ctl[ri][k])}
						}
					}
				}
				// Nav, close: inside the sheet and answering.
				nav_ok := true
				for i in 0 ..< L.n_nav {
					r := L.nav_items[i]
					h := ui.sheet_hit(L, r.x + r.w * 0.5, r.y + r.h * 0.5)
					if h.kind != .Nav || h.index != i {nav_ok = false}
				}
				hc := ui.sheet_hit(L, L.close.x + L.close.w * 0.5, L.close.y + L.close.h * 0.5)
				close_ok := hc.kind == .Close && L.close.x >= L.sheet.x && L.close.x + L.close.w <= L.sheet.x + L.sheet.w
				in_win := L.sheet.x >= 0 && L.sheet.y >= 0 && L.sheet.x + L.sheet.w <= fW && L.sheet.y + L.sheet.h <= fH
				if !nav_ok && why == "" {why = "a section does not answer at its center"}
				if !close_ok && why == "" {why = "the close button does not answer"}
				if !in_win && why == "" {why = "the sheet leaves the window"}
				ok := out_card == 0 && straddle == 0 && cut == 0 && empty == 0 && missed == 0 && leaked == 0 && nav_ok && close_ok && in_win && L.shown
				n_all += 1
				if ok {n_ok += 1} else if first^ == "" {first^ = fmt.aprintf("%dx%d @%d%% page %d scroll %d: %s", W, H, dpi * 100 / 96, page, which, why)}
				if !ok {
					st_chk(bad, false, fmt.tprintf("%dx%d @%3d%% page %d scroll %.0f/%.0f: %d outside, %d straddling, %d cut, %d empty, %d missed, %d hidden-but-live -- %s", W, H, dpi * 100 / 96, page, L.scroll, L.max_scroll, out_card, straddle, cut, empty, missed, leaked, why))
				}
				pages += 1
			}
			// Every row can be brought into view: some scroll shows all of its controls.
			for ri in 0 ..< L0.n_rows {
				seen := false
				step := max(1, L0.body.h * 0.25)
				for s := f32(0); s < L0.max_scroll + step && !seen; s += step {
					g.a.sheet.scroll = min(s, L0.max_scroll) // the last step is the bottom itself
					L2, _ := sheet_layout_for(&g.a, &g.h.text, fW, fH)
					all := true
					for k in 0 ..< L2.rows[ri].n {
						p := L2.rows[ri].parts[k]
						// A list or a preview taller than the body is enough when its top shows.
						if !p.inside {all = false}
					}
					if all {seen = true}
				}
				if !seen {
					n_all += 1
					st_chk(bad, false, fmt.tprintf("%dx%d @%d%% page %d: row %d can never be scrolled into view", W, H, dpi * 100 / 96, page, ri))
				}
			}
			sheet_close(&g.a)
			g.a.license = {}
		}
		return
	}

	sheet_test :: proc() -> (bad: int) {
		font_choices_refresh()
		// The HTML reader on (the test-only route), so its "Images from the internet"
		// row is in the seam and gets a real press like every other control.
		html_was := FILE_TYPES[.Html].reader
		FILE_TYPES[.Html].reader = .Html
		defer FILE_TYPES[.Html].reader = html_was
		// --- 1. the seam -----------------------------------------------------------
		{
			fmt.println("-- the seam: drawn == clickable, 4 DPIs x 3 sizes, every page, 3 scrolls --")
			n_ok, n_all := 0, 0
			first := ""
			for dpi in ([]u32{96, 120, 144, 192}) {
				mw, mh := plat.window_min_size(dpi)
				s := f32(dpi) / 96
				for sz in ([][2]i32{{mw, mh}, {i32(640 * s), i32(480 * s)}, {i32(1280 * s), i32(800 * s)}}) {
					a, b := st_seam_case(&bad, sz[0], sz[1], dpi, &first)
					n_ok += a
					n_all += b
				}
			}
			st_chk(&bad, n_ok == n_all && n_all > 0, fmt.tprintf("%d of %d page x scroll x size x DPI cases drawn exactly where they are clicked%s%s", n_ok, n_all, " -- first: " if first != "" else "", first))
		}

		g := new(St_Gpu)
		defer free(g)
		if !headless_gpu_init(&g.h, 1280, 800, "sheettest") {return bad + 1}
		defer headless_gpu_destroy(&g.h)
		st_gpu_app(g, 96)
		defer {active_render_ctx = nil;app_destroy(&g.a)}
		W, H := f32(1280), f32(800)

		// --- 2. a real press on every control moves its key -------------------------
		{
			fmt.println("-- a press on each control, through the frame's input --")
			wrong, n := 0, 0
			for kc in SHEET_KEY_CTL {
				if kc.ctl == .More_Themes || kc.ctl == .Text_Font || kc.ctl == .Links {continue} // selects: below
				sec, font, ok := st_find_anywhere(&g.a, kc.ctl)
				if !ok {continue}
				sheet_open(&g.a, font)
				if !font {sheet_section_set(&g.a, sec)}
				g.a.sheet.focus = kc.ctl
				sheet_reveal(&g.a, &g.h.text, W, H)
				free_all(context.temp_allocator)
				L, m := sheet_layout_for(&g.a, &g.h.text, W, H)
				r, k := sheet_find(m, kc.ctl)
				p := L.rows[r].parts[k]
				x, y := p.r.x + p.r.w * 0.5, p.r.y + p.r.h * 0.5
				#partial switch p.kind {
				case .Segments:
					cur := m.sel[r][k]
					c := 1 if cur == 0 else 0
					x, y = p.seg.cells[c].x + p.seg.cells[c].w * 0.5, p.seg.cells[c].y + p.seg.cells[c].h * 0.5
				case .Stepper:
					b := p.st.minus if m.hi[r][k] else p.st.plus
					x, y = b.x + b.w * 0.5, b.y + b.h * 0.5
				case .List:
					for c in 0 ..< p.n_items {
						j := p.first + c
						if j < len(m.fonts) && font_choices[m.fonts[j]] != g.a.settings.font_family {
							x, y = p.items[c].x + p.items[c].w * 0.5, p.items[c].y + p.items[c].h * 0.5
							break
						}
					}
				}
				before := g.a.settings
				before.theme_name = strings.clone(g.a.settings.theme_name, context.temp_allocator)
				before.font_family = strings.clone(g.a.settings.font_family, context.temp_allocator)
				before.preview_font = strings.clone(g.a.settings.preview_font, context.temp_allocator)
				st_press(g, x, y)
				d := st_diff(before, g.a.settings)
				n += 1
				if !(len(d) == 1 && d[0] == kc.key) {
					wrong += 1
					fmt.printfln("  FAIL a press on %v at %.0f,%.0f changed %v, not %s", kc.ctl, x, y, d, kc.key)
				}
				sheet_close(&g.a)
			}
			st_chk(&bad, wrong == 0 && n >= 15, fmt.tprintf("a press on each of %d controls changes exactly its own key", n))

			// The selects: a press opens the panel under the box; a press on a row picks it.
			sel_wrong := 0
			for ctl in ([]Sheet_Ctl{.Links, .More_Themes, .Text_Font}) {
				sec, _, _ := st_find_anywhere(&g.a, ctl)
				sheet_open(&g.a, false)
				sheet_section_set(&g.a, sec)
				g.a.sheet.focus = ctl
				sheet_reveal(&g.a, &g.h.text, W, H)
				free_all(context.temp_allocator)
				L, m := sheet_layout_for(&g.a, &g.h.text, W, H)
				r, k := sheet_find(m, ctl)
				p := L.rows[r].parts[k]
				st_press(g, p.r.x + p.r.w * 0.5, p.r.y + p.r.h * 0.5)
				if !sheet_menu_open(&g.a) {
					sel_wrong += 1
					fmt.printfln("  FAIL a press on %v opens no panel", ctl)
					sheet_close(&g.a)
					continue
				}
				C := menu_chain(&g.h.text, &g.a, W, H)
				// Inside the sheet: a panel wider than its box does not run past it.
				if C.n > 0 && (C.L[0].x0 < L.sheet.x || C.L[0].x0 + C.L[0].w > L.sheet.x + L.sheet.w) {
					sel_wrong += 1
					fmt.printfln("  FAIL %v's panel %.0f..%.0f runs past the sheet %.0f..%.0f", ctl, C.L[0].x0, C.L[0].x0 + C.L[0].w, L.sheet.x, L.sheet.x + L.sheet.w)
				}
				// Below the box, or above it when it does not fit below (a menu panel's
				// own rule, spec); never over it.
				below := C.n > 0 && (C.L[0].y0 >= p.r.y + p.r.h - 1 || C.L[0].y0 + C.L[0].h <= p.r.y + 1)
				if !below {sel_wrong += 1;fmt.printfln("  FAIL %v's panel %.0f..%.0f covers its box %.0f..%.0f", ctl, C.L[0].y0, C.L[0].y0 + C.L[0].h, p.r.y, p.r.y + p.r.h)}
				// Pick a row that is not checked, as the menu would.
				picked := false
				for j in 0 ..< g.a.sheet.menu_n {
					it := g.a.sheet.menu_items[j]
					if it.cmd != .Settings_Pick || sheet_item_checked_for_test(&g.a, it) {continue}
					before := g.a.settings
					before.theme_name = strings.clone(g.a.settings.theme_name, context.temp_allocator)
					before.font_family = strings.clone(g.a.settings.font_family, context.temp_allocator)
					g.a.menu.ctx_payload = j
					command_dispatch(.Settings_Pick, {}, &g.a, &g.h.window, &g.h.text, 20)
					d := st_diff(before, g.a.settings)
					if !(len(d) == 1 && d[0] == st_key_of(ctl)) {sel_wrong += 1;fmt.printfln("  FAIL picking %q in %v changed %v", it.text, ctl, d)}
					picked = true
					break
				}
				if !picked {fmt.printfln("  note %v: one option only on this PC", ctl)}
				menu_close(&g.a)
				sheet_close(&g.a)
			}
			st_chk(&bad, sel_wrong == 0, "a press on each select opens its panel under the box and inside the sheet, and a row sets its key")
			// About says which build this is.
			{
				sheet_open(&g.a, false)
				sheet_section_set(&g.a, .About)
				_, am := sheet_layout_for(&g.a, &g.h.text, W, H)
				want := fmt.tprintf("Built %s.", build_date())
				st_chk(&bad, am.n > 0 && strings.has_suffix(am.rows[0].desc, want) && len(build_date()) == 10 && strings.has_prefix(build_date(), "20"), fmt.tprintf("About names the version and the build date (%q)", am.rows[0].desc if am.n > 0 else ""))
				sheet_close(&g.a)
			}
			bad += st_font_rows(g, W, H)
			g.a.settings = settings_default()
			g.a.settings.theme_name = "Dark"
			g_theme = theme_resolve("Dark")
			settings_save(g.a.settings)
		}

		// --- 3. the keyboard -----------------------------------------------------------
		{
			fmt.println("-- the keyboard --")
			ctl_ok := resolve_key(.Comma, true, false, .Editor) == .Settings_Open
			st_chk(&bad, ctl_ok, "Ctrl+, is bound to Settings")
			sheet_open(&g.a, false)
			sheet_section_set(&g.a, .General)
			st_key(g, .Tab)
			t1 := g.a.sheet.focus
			st_key(g, .Tab)
			t2 := g.a.sheet.focus
			st_chk(&bad, t1 == .Nav && t2 == .Restore_Session && g.a.sheet.kbd, fmt.tprintf("Tab goes to the sections, then the first control (%v, %v), and shows the ring", t1, t2))
			was := g.a.settings.restore_session
			st_char(g, ' ')
			st_chk(&bad, g.a.settings.restore_session == !was, "Space toggles the focused switch")
			st_key(g, .Tab)
			st_key(g, .Tab)
			md0 := g.a.settings.md_default
			st_key(g, .Right)
			st_chk(&bad, g.a.sheet.focus == .Md_Default && g.a.settings.md_default != md0, fmt.tprintf("Tab, Tab, Right moves the Markdown segments (%v -> %v)", md0, g.a.settings.md_default))
			st_key(g, .Tab, shift = true)
			st_chk(&bad, g.a.sheet.focus == .Remember_Views, "Shift+Tab goes back")
			g.a.sheet.focus = .Nav
			st_key(g, .Down)
			st_chk(&bad, g.a.sheet.section == .Appearance, "Down on the sections goes to the next one")
			st_key(g, .Escape)
			st_chk(&bad, !g.a.sheet.open, "Esc closes the sheet")
			// Esc on the Font screen goes back to Appearance first.
			sheet_open(&g.a, true)
			st_char(g, 'c')
			st_chk(&bad, string(g.a.sheet.search[:]) == "c", "typing on the Font screen goes into its search")
			st_key(g, .Escape)
			st_chk(&bad, g.a.sheet.open && !g.a.sheet.font && g.a.sheet.section == .Appearance && g.a.sheet.focus == .Font_Options, "Esc on the Font screen goes back to Appearance, onto Font options")
			st_key(g, .Comma, ctrl = true)
			st_chk(&bad, !g.a.sheet.open, "Ctrl+, closes it again")
			clear(&g.a.sheet.search)
			g.a.settings = settings_default()
			g.a.settings.theme_name = "Dark"
			g_theme = theme_resolve("Dark")
			settings_save(g.a.settings)
		}

		// --- 4. the pointer closes it: the scrim, the x ---------------------------------
		{
			fmt.println("-- closing --")
			sheet_open(&g.a, false)
			free_all(context.temp_allocator)
			L, _ := sheet_layout_for(&g.a, &g.h.text, W, H)
			st_press(g, L.sheet.x + 4, L.sheet.y + 4)
			on_card := g.a.sheet.open
			st_press(g, L.sheet.x - 10, L.sheet.y + L.sheet.h * 0.5)
			st_chk(&bad, on_card && !g.a.sheet.open, "a press on the card keeps it; a press on the scrim closes it")
			sheet_open(&g.a, false)
			st_press(g, L.close.x + L.close.w * 0.5, L.close.y + L.close.h * 0.5)
			st_chk(&bad, !g.a.sheet.open, "a press on x closes it")
			// A press on the scrim must not reach the editor under it.
			sheet_open(&g.a, false)
			d := app_active(&g.a)
			c0 := d.cursor if d != nil else 0
			w := &g.h.window
			w.mouse_x, w.mouse_y = i32(L.sheet.x - 10), i32(H - 60)
			w.mouse_pressed, w.mouse_down = true, true
			test_frame_input(&g.a, w, &g.h.text)
			sheet_after_menus(&g.a, w)
			st_chk(&bad, !w.mouse_pressed && !w.mouse_down && w.scroll_delta == 0 && (d == nil || d.cursor == c0), "...and that press is used up: nothing under the sheet sees it")
		}

		// --- 5. Follow Windows while the sheet shows --------------------------------------
		{
			fmt.println("-- Follow Windows, live --")
			old_light := g_system_light
			defer g_system_light = old_light
			g.a.settings.theme_name = THEME_FOLLOW_WINDOWS
			g_system_light = false
			g_theme = theme_resolve(THEME_FOLLOW_WINDOWS)
			sheet_open(&g.a, false)
			sheet_section_set(&g.a, .Appearance)
			dark0 := g_theme == theme_dark()
			g_system_light = true
			g.h.window.theme_changed = true
			re := theme_follow_system(&g.a, &g.h.window, false)
			m: Sheet_Model
			sheet_model(&g.a, &m)
			r, k := sheet_find(&m, .Theme)
			st_chk(&bad, dark0 && re && g_theme == theme_light() && m.sel[r][k] == 0, "a system flip to light re-themes the window under the open sheet, and Follow Windows stays lit")
			// The segments themselves: Light, then Dark, live.
			sheet_seg_pick(&g.a, .Theme, 2)
			dk := g_theme == theme_dark() && g.a.settings.theme_name == "Dark"
			sheet_seg_pick(&g.a, .Theme, 1)
			st_chk(&bad, dk && g_theme == theme_light() && g.a.settings.theme_name == "Light", "the Dark and Light segments switch the theme at once")
			sheet_close(&g.a)
		}

		// --- 6. a question over the sheet ---------------------------------------------------
		{
			fmt.println("-- a question over the sheet --")
			sheet_open(&g.a, false)
			d := app_active(&g.a)
			question_ask(&g.a, Question{kind = .Lossy_Encoding, enc = .CP1252, lost = 3}, d)
			free_all(context.temp_allocator)
			glyphs := st_glyphs(g)
			QL, _ := question_layout_for(&g.a, &g.h.text, W, H)
			// The question's card holds glyphs drawn AFTER the sheet's: it is on top.
			last_in_card := false
			for i := len(glyphs) - 1; i >= 0; i -= 1 {
				gl := glyphs[i]
				if gl.size.x <= 0 {continue}
				last_in_card = r_in(QL.card, gl.pos.x + 1, gl.pos.y + 1)
				break
			}
			st_chk(&bad, QL.shown && last_in_card, "the question draws over the sheet")
			w := &g.h.window
			test_key(w, .Escape)
			test_frame_input(&g.a, w, &g.h.text)
			answered := g.a.question.answer != .None
			question_pump(&g.a, w)
			st_chk(&bad, answered && g.a.sheet.open && !question_active(&g.a), "Esc answers the question, and the sheet under it stays open")
			question_drop_all(&g.a)
			sheet_close(&g.a)
		}
		settings_save(settings_default())
		return
	}
}
