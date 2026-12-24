#+build-project-name !product
// Layer: program -- `firstminutestest` (plan row 5, 2026-12-23): the names of texts with no
// file, the messages of a tab, the cards that belong to a tab, and the colors laid over
// syntax. What meets only in main()'s loop is tools/drive/firstminutestest.py.
//
// The dispatch arm is in test_modes.odin.
package main

import "core:fmt"
import "core:math/rand"
import "core:slice"
import "core:strings"
import "core:unicode"
import base "src:base"
import plat "src:platform"
import ui "src:ui"

when NEWTPAD_TESTS {

	@(private = "file")
	fm_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	fm_eq :: proc(bad: ^int, got, want, label: string) {fm_chk(bad, got == want, label if got == want else fmt.tprintf("%s: %q, want %q", label, got, want))}

	@(private = "file")
	fm_doc :: proc(app: ^App, src: string, name := "") -> ^Document {
		d := new(Document)
		doc_from_content_into(d, transmute([]u8)strings.clone(src), "", .UTF8)
		if name != "" {d.path = strings.clone(name)}
		app_activate(app, app_add(app, d))
		return d
	}

	first_minutes_test :: proc() -> (bad: int) {
		fmt.println("firstminutestest:")
		g_theme = theme_dark()
		bad += fm_names()
		bad += fm_kept_names()
		bad += fm_notes()
		bad += fm_seam()
		bad += fm_cards()
		bad += fm_marks()
		bad += fm_pixels()
		bad += fm_footer_says()
		bad += fm_focus()
		bad += fm_save_first()
		bad += fm_low()
		bad += fm_selected()
		return
	}

	// --- 1. the name follows the text ------------------------------------------------
	@(private = "file")
	fm_names :: proc() -> (bad: int) {
		fmt.println("-- a text with no file is called by its first words --")
		app: App
		app.settings = settings_default()
		defer app_destroy(&app)
		d := fm_doc(&app, "")
		fm_eq(&bad, tab_label(&app, d), "Untitled", "no words")
		fm_eq(&bad, save_as_name(d), "", "...and Save As suggests nothing")
		doc_insert_text(d, transmute([]u8)string("# Plan"))
		fm_eq(&bad, tab_label(&app, d), "Plan", "after an insert")
		doc_insert_text(d, transmute([]u8)string(" B?"))
		fm_eq(&bad, tab_label(&app, d), "Plan B?", "after another, of the same revision's length or not")
		fm_eq(&bad, save_as_name(d), "Plan B.txt", "a name that Windows takes")
		fm_eq(&bad, doc_name_said(d), "“Plan B?”", "in a sentence it has quotation marks")
		doc_undo(d)
		doc_undo(d)
		fm_eq(&bad, tab_label(&app, d), "Untitled", "undone to nothing")
		// Same length, another text: the length alone is no key.
		doc_insert_text(d, transmute([]u8)string("cat"))
		fm_eq(&bad, tab_label(&app, d), "cat", "cat")
		d.anchor, d.cursor = 0, 3
		doc_insert_text(d, transmute([]u8)string("dog"))
		fm_eq(&bad, tab_label(&app, d), "dog", "dog over cat")
		f := fm_doc(&app, "Words\n", "C:\\x\\notes.txt")
		fm_eq(&bad, tab_label(&app, f), "notes.txt", "a file keeps the file's name")
		fm_eq(&bad, doc_name_said(f), "notes.txt", "...with no quotation marks")
		fm_eq(&bad, save_as_name(f), "", "...and Save As does as before")
		return
	}

	// --- 2. where the name goes when the tab is gone -----------------------------------
	@(private = "file")
	fm_kept_names :: proc() -> (bad: int) {
		fmt.println("-- the file names in the Recovered folder --")
		root, ok := session_root()
		if !ok {fm_chk(&bad, false, "a session folder");return}
		store := pjoin({root, "firstminutes-store"})
		bdir := pjoin({store, "backups"})
		plat.dir_create(store)
		plat.dir_create(bdir)
		plat.file_write_atomic(pjoin({bdir, "backup-3"}), transmute([]u8)string("\n- call Anna: keys?\n"))
		plat.file_write_atomic(pjoin({bdir, "backup-4"}), transmute([]u8)string("...\n"))
		pinned := session_rescue_backups(store, nil, nil)
		rdir, _ := recovered_dir(false)
		names, _ := plat.dir_entries(rdir, context.temp_allocator)
		has :: proc(names: []string, tail: string) -> bool {
			for n in names {if strings.has_suffix(n, tail) {return true}}
			return false
		}
		fm_chk(&bad, len(pinned) == 0 && has(names, " 3 call Anna keys.txt"), fmt.tprintf("a backup that no tab holds is named by its words (%v)", names))
		fm_chk(&bad, has(names, " 4 Untitled.txt"), "...and Untitled with no words")
		for n in names {
			nm, shaped := recovered_shape(n)
			if strings.has_suffix(n, " 3 call Anna keys.txt") {fm_chk(&bad, shaped && nm == "call Anna keys", fmt.tprintf("the next start reads the name back (%q)", nm))}
			if shaped {plat.file_delete(pjoin({rdir, n}))}
		}
		return
	}

	// --- 3. which messages a tab has, and how they speak ---------------------------------
	@(private = "file")
	fm_notes :: proc() -> (bad: int) {
		fmt.println("-- the messages of a tab --")
		app: App
		app.settings = settings_default()
		defer app_destroy(&app)
		d := fm_doc(&app, "text\n", "C:\\x\\notes.txt")
		d.saved_id = d.state_id // read from its file, not edited
		one :: proc(d: ^Document) -> Tab_Note_Kind {
			l, n := tab_notes(d, nil)
			return l[0] if n == 1 else .None
		}
		_, n := tab_notes(d, nil)
		fm_chk(&bad, n == 0, "a sound tab has none")
		d.modified = true
		d.backup_failed = true
		fm_chk(&bad, one(d) == .Backup_Failed, fmt.tprintf("no backup (%v)", one(d)))
		d.disk_kept = true
		fm_chk(&bad, one(d) == .Backup_Failed, "...which \"Keep mine\" never puts away")
		d.disk_changed = true
		fm_chk(&bad, one(d) == .Backup_Failed && tab_note_disk_kept(d), "a changed file that was kept is the footer's to say")
		d.disk_kept = false
		l, k := tab_notes(d, nil)
		fm_chk(&bad, k == 2 && l[0] == .Changed_Old && l[1] == .Backup_Failed, fmt.tprintf("both: two rows (%v %d)", l, k))
		// The two that lose text for sure cannot be put away.
		d.disk_kept, d.backup_failed = true, false
		d.disk_gone = true
		fm_chk(&bad, one(d) == .Gone, "a file that is gone is said although its change was kept")
		d.src_damaged = true
		fm_chk(&bad, one(d) == .Damaged, "a damaged original goes before that")

		// A card that says the same makes the row wait, and only that row and only then.
		d.src_damaged, d.disk_gone, d.disk_changed, d.disk_kept, d.backup_failed = false, false, false, false, true
		notice_error(&app, "Newtpad could not back up", .Backup_Failed, nil, d.gen)
		fm_chk(&bad, tab_note_on_card(&app, d, .Backup_Failed) && !tab_note_on_card(&app, d, .Large), "the card for this tab: its row waits")
		notice_next(&app)
		fm_chk(&bad, !tab_note_on_card(&app, d, .Backup_Failed), "...and shows when the card is closed")
		notice_error(&app, "Newtpad could not back up", .Backup_Failed, nil, d.gen + 1)
		fm_chk(&bad, !tab_note_on_card(&app, d, .Backup_Failed), "a card about another tab says nothing for this one")
		notice_next(&app)
		d.backup_failed, d.modified = false, false

		// THE WORDS. Every message: a sentence or two, no bracket, no word in capitals, a
		// button; and a way to put it away only where nothing can be lost by it.
		for kind in Tab_Note_Kind {
			if kind == .None || kind == .Saving || kind == .Line_Ends || kind == .Table_Order {continue} // (saveruntest, freezetest and tablelargetest have those rows)
			N := tab_note_of(d, kind)
			shout := false
			for w in strings.fields(N.text, context.temp_allocator) {
				if strings.contains(w, "+") {continue} // Ctrl+L
				up := 0
				for r in w {if unicode.is_upper(r) {up += 1}}
				if up > 1 {shout = true}
			}
			away := false
			for a in N.acts[:N.n] {if a.cmd == .None {away = true}}
			calm := !shout && !strings.contains_any(N.text, "[]>|") && strings.has_suffix(N.text, ".") && N.n > 0 && len(N.text) <= 110
			fm_chk(&bad, calm && away == (kind == .Changed || kind == .Changed_Old || kind == .Log_Hint), fmt.tprintf("%v: %q, %d button(s), %s", kind, N.text, N.n, "can be put away" if away else "stays"))
		}
		return
	}

	// --- 4. what is drawn is what is clickable, and the text ends above it -----------------
	@(private = "file")
	fm_seam :: proc() -> (bad: int) {
		fmt.println("-- the rows: drawn against clickable, over sizes and scales --")
		h: Headless_Gpu
		if !headless_gpu_init(&h, 1400, 800, "firstminutestest") {return bad + 1}
		defer headless_gpu_destroy(&h)
		app: App
		app.settings = settings_default()
		defer app_destroy(&app)
		rc := Render_Ctx{&h.gfx, &h.text, &h.quads, &app, &h.window, 0, 0, 0, true}
		active_render_ctx = &rc
		defer active_render_ctx = nil
		BASE_PX = f32(clamp(app.settings.font_size, FONT_SIZE_MIN, FONT_SIZE_MAX))
		d := fm_doc(&app, strings.repeat("line\n", 200, context.temp_allocator), "C:\\x\\notes.txt")
		// A table keeps its header and two rows, or the messages wait (reported in v0.143.7).
		tb := fm_doc(&app, strings.repeat("a,b,c\n", 200, context.temp_allocator), "C:\\x\\t.csv")
		tb.table, tb.table_delim = true, ','
		few, shown := 0, 0
		for dpi in ([]u32{96, 144, 192}) {
			h.window.dpi = dpi
			metrics_recompute(&rc)
			for hh in ([]i32{220, 260, 300, 340, 400, 800}) {
				for card in ([]bool{false, true}) {
					W, H := f32(420), f32(hh)
					tb.modified, tb.disk_changed, tb.backup_failed = true, !card, !card
					if card {notice_error(&app, "Could not save t.csv. The file is read-only.", .Save_Failed, {{"Save as…", .Save_As, ""}}, tb.gen)}
					tab_note_settle(&app, tb, &h.text, W, H)
					L := notice_layout_for(&app, &h.text, W, H)
					V := tab_note_view(&app, tb, &h.text, W, H)
					if L.shown || V.n > 0 {
						shown += 1
						if table_visible_rows(tb, H, rc.px) < 2 || L.shown && L.card.y < table_row_rect_y(rc.px, 2) {few += 1}
					} else if tab_note_waiting(&app, tb, &h.text, W, H) == "" {few += 1}
					app_error_dismiss(&app)
				}
			}
		}
		fm_chk(&bad, few == 0 && shown > 5, fmt.tprintf("a table keeps two rows above a message, or the footer says it (%d wrong, %d shown)", few, shown))
		for x, i in app.docs {if x == d {app_activate(&app, i)}}
		n, off, wrong, low := 0, 0, 0, 0
		for dpi in ([]u32{96, 144, 192}) {
			h.window.dpi = dpi
			metrics_recompute(&rc)
			for w in ([]i32{420, 640, 1280, 1400}) {
				for hh in ([]i32{200, 400, 800}) {
					for kinds in 0 ..< 3 {
						free_all(context.temp_allocator)
						h.window.width, h.window.height = w, hh
						W, H := f32(w), f32(hh)
						d.modified, d.disk_changed, d.backup_failed = true, kinds != 1, kinds != 0
						tab_note_settle(&app, d, &h.text, W, H)
						V := tab_note_view(&app, d, &h.text, W, H)
						ct, cb := doc_content_box(d, H)
						if cb - ct < 2 * line_height(rc.px) - 0.5 && V.n > 0 {off += 1}
						if V.n == 0 {
							// Too low for one: the footer says it.
							if V.n_waits == 0 || tab_note_waiting(&app, d, &h.text, W, H) == "" {off += 1}
							continue
						}
						if V.rows[0].row.y != cb || V.rows[V.n - 1].row.y + V.rows[V.n - 1].row.h != H - STATUS_BAR_H {off += 1}
						for r in 0 ..< V.n {
							for k in 0 ..< V.rows[r].n_acts {
								b := V.rows[r].acts[k]
								n += 1
								rr, kk, hit := ui.tab_note_hit(V.L, b.x + 0.5, b.y + 0.5)
								_, _, out := ui.tab_note_hit(V.L, b.x + b.w * 0.5, b.y - 1)
								lw := chrome_text_w(&h.text, V.notes[r].acts[k].label, UI_PX)
								if !hit || rr != r || kk != k || out || lw > b.w {wrong += 1}
								if b.h < sx(24) || b.x + b.w > W {low += 1}
							}
						}
					}
				}
			}
		}
		fm_chk(&bad, off == 0, fmt.tprintf("the rows fill the room between two lines of text or more and the footer, or the footer says them (%d wrong)", off))
		fm_chk(&bad, n > 100 && wrong == 0, fmt.tprintf("%d buttons, each clickable where its words are and not above (%d wrong)", n, wrong))
		fm_chk(&bad, low == 0, fmt.tprintf("...24 px high and inside the window (%d not)", low))

		// The stops of F6 are those buttons, and the ring's rects are theirs.
		h.window.dpi = 96
		metrics_recompute(&rc)
		h.window.width, h.window.height = 1280, 800
		d.disk_changed, d.backup_failed = true, true
		tab_note_settle(&app, d, &h.text, 1280, 800)
		notice_error(&app, "Could not save notes.txt. The file is read-only.", .Save_Failed, {{"Save as…", .Save_As, ""}}, d.gen)
		stops := notice_focus_stops(&app, d, &h.text, 1280, 800)
		V := tab_note_view(&app, d, &h.text, 1280, 800)
		L := notice_layout_for(&app, &h.text, 1280, 800)
		same := len(stops) == 5 && stops[0].rect == L.acts[0] && stops[1].rect == L.close && stops[2].rect == V.rows[0].acts[0] && stops[3].rect == V.rows[0].acts[1] && stops[4].rect == V.rows[1].acts[0]
		fm_chk(&bad, same, fmt.tprintf("F6 stops at the card's button, its close, and each row's buttons (%d stops)", len(stops)))
		fm_chk(&bad, L.card.y + L.card.h <= V.rows[0].row.y, "the card floats above the rows, not over them")
		return
	}

	// --- 5. a card shows with its tab --------------------------------------------------------
	@(private = "file")
	fm_cards :: proc() -> (bad: int) {
		fmt.println("-- cards and tabs --")
		app: App
		app.settings = settings_default()
		defer app_destroy(&app)
		a := fm_doc(&app, "a", "C:\\x\\a.txt")
		b := fm_doc(&app, "b", "C:\\x\\b.txt")
		go :: proc(app: ^App, d: ^Document) {
			for x, i in app.docs {if x == d {app_activate(app, i)}}
			notice_tick(app, false)
		}
		go(&app, a)
		app_note(&app, "Formatted.")
		notice_tick(&app, false)
		fm_eq(&bad, app.notice, "Formatted.", "a note of tab a")
		go(&app, b)
		fm_chk(&bad, app.notice == "" && len(app.notice_wait) == 0, "...ends when b comes to the front")
		// A command that opens a tab and speaks: the note is about the new one.
		app_note(&app, "Opened.")
		go(&app, a)
		fm_eq(&bad, app.notice, "Opened.", "a note belongs to the tab in front at the end of its frame")
		notice_next(&app)
		app_error(&app, "Could not copy.")
		notice_tick(&app, false)
		app_note(&app, "Waiting behind it.")
		notice_tick(&app, false)
		go(&app, b)
		fm_chk(&bad, app.notice == "" && len(app.notice_wait) == 1, fmt.tprintf("an Error of a waits while b is in front, and a note behind it goes (%q, %d)", app.notice, len(app.notice_wait)))
		app_note(&app, "Of b.")
		notice_tick(&app, false)
		fm_eq(&bad, app.notice, "Of b.", "...b has its own card meanwhile")
		go(&app, a)
		fm_eq(&bad, app.notice, "Could not copy.", "...and a's comes back with a")
		notice_next(&app)
		// Text that can be lost, and the program's own news: over every tab.
		for id in ([]Notice_Id{.Save_Failed, .Save_Read_Only, .Backup_Failed, .File_Remade, .File_Damaged, .Open_Failed, .Recovered_Stuck, .No_Store, .Update_Ready, .Program}) {
			notice_post(&app, "over every tab", .Error, id, nil, a.gen)
			go(&app, b)
			ok := app.notice == "over every tab"
			go(&app, a)
			if !ok {fm_chk(&bad, false, fmt.tprintf("%v shows over every tab", id))}
			for app.notice != "" {notice_next(&app)}
		}
		app_note_program(&app, "Checking for updates...")
		notice_tick(&app, false)
		go(&app, b)
		fm_eq(&bad, app.notice, "Checking for updates...", "a note about the program stays")
		notice_next(&app)
		// The tab closes: what waited for it goes too.
		go(&app, a)
		app_error(&app, "Could not copy.")
		notice_tick(&app, false)
		go(&app, b)
		gen := a.gen
		notice_clear_gen(&app, gen)
		fm_chk(&bad, len(app.notice_wait) == 0, "a closed tab leaves no Error behind")
		return
	}

	// --- 6. the text on a selection or a hit --------------------------------------------------
	@(private = "file")
	fm_marks :: proc() -> (bad: int) {
		fmt.println("-- colors laid over syntax, against a letter by letter model --")
		N :: 40
		wrong := 0
		for seed in 0 ..< 3000 {
			free_all(context.temp_allocator)
			st := rand.create(u64(seed + 1))
			context.random_generator = rand.default_random_generator(&st)
			mk :: proc(color: f32, n: int) -> []plat.Text_Span {
				out := make([dynamic]plat.Text_Span, context.temp_allocator)
				at := rand.int_max(4)
				for at < n {
					l := 1 + rand.int_max(9)
					l = min(l, n - at)
					append(&out, plat.Text_Span{start = at, len = l, color = {color + f32(len(out)) / 1000, 0, 0, 1}})
					at += l + rand.int_max(5)
				}
				return out[:]
			}
			spans, marks := mk(0.1, N), mk(0.5, N)
			want: [N]f32
			for s in spans {for i in s.start ..< s.start + s.len {want[i] = s.color.r}}
			for s in marks {for i in s.start ..< s.start + s.len {want[i] = s.color.r}}
			got: [N]f32
			last, ok := 0, true
			for s in highlight_marks_over(spans, marks) {
				if s.start < last || s.len <= 0 {ok = false}
				for i in s.start ..< s.start + s.len {got[i] = s.color.r}
				last = s.start + s.len
			}
			if !ok || got != want {wrong += 1}
		}
		fm_chk(&bad, wrong == 0, fmt.tprintf("3,000 rows: each letter has the color of what lies on top, in order, with no overlap (%d wrong)", wrong))

		// The marks of a row: every hit on it, cut at the row and at the selection.
		app: App
		app.settings = settings_default()
		defer app_destroy(&app)
		d := fm_doc(&app, "aa bb aa bb aa\naa bb\n")
		find_open(d, false, true)
		for r in "aa" {find_input_rune(d, r)}
		find_wait(d)
		say :: proc(m: [dynamic]plat.Text_Span) -> string {
			s := ""
			for x in m {s = fmt.tprintf("%s[%d %d]", s, x.start, x.len)}
			return s
		}
		fm_eq(&bad, say(find_row_marks(d, 0, 14, 0, 0, {})), "[0 2][6 2][12 2]", "three hits on the first line")
		fm_eq(&bad, say(find_row_marks(d, 15, 20, 0, 0, {})), "[0 2]", "one on the second, counted from its start")
		fm_eq(&bad, say(find_row_marks(d, 7, 13, 0, 0, {})), "[0 1][5 1]", "a wrapped row has its part of a hit")
		fm_eq(&bad, say(find_row_marks(d, 0, 14, 1, 7, {})), "[0 1][7 1][12 2]", "the selection lies over them")
		return
	}

	// --- 7. what the frame shows ----------------------------------------------------------------
	@(private = "file")
	fm_near :: proc(px: []u8, i: int, c: [4]f32, by: int) -> bool {
		return abs(int(px[i + 2]) - int(c.r * 255 + 0.5)) <= by && abs(int(px[i + 1]) - int(c.g * 255 + 0.5)) <= by && abs(int(px[i]) - int(c.b * 255 + 0.5)) <= by
	}

	@(private = "file")
	fm_pixels :: proc() -> (bad: int) {
		fmt.println("-- the frame: text on a selection, the weight of dark text, names in a full row --")
		h: Headless_Gpu
		if !headless_gpu_init(&h, 1280, 600, "firstminutestest") {return bad + 1}
		defer headless_gpu_destroy(&h)
		app: App
		app.settings = settings_default()
		menu_init(&app.menu)
		defer app_destroy(&app)
		rc := Render_Ctx{&h.gfx, &h.text, &h.quads, &app, &h.window, 0, 0, 0, true}
		active_render_ctx = &rc
		defer active_render_ctx = nil
		BASE_PX = f32(clamp(app.settings.font_size, FONT_SIZE_MIN, FONT_SIZE_MAX))
		metrics_recompute(&rc)
		frame :: proc(rc: ^Render_Ctx, h: ^Headless_Gpu) -> []u8 {
			render_frame(rc, false)
			render_frame(rc, false)
			buf, _ := plat.gfx_readback_bgra(&h.gfx, context.temp_allocator)
			return buf
		}
		quart: [2]f32
		for light in ([]bool{false, true}) {
			g_theme = theme_light() if light else theme_dark()
			name := "Light" if light else "Dark"
			d := fm_doc(&app, "ERROR the disk is slow and full\nWARN one\nINFO two\nthe quick brown fox jumps over the lazy dog\n", "C:\\x\\app.log")
			d.file_type = .Log
			d.anchor, d.cursor = 0, 0
			// WARN's color, asked of the procedure that colors a row.
			sp: [8]plat.Text_Span
			n, _ := highlight_row_spans(d, transmute([]u8)string("WARN one"), .Normal, sp[:])
			fm_chk(&bad, n == 1 && sp[0].color == g_theme[.Warning], fmt.tprintf("%s: WARN is drawn in Warning", name))
			n, _ = highlight_row_spans(d, transmute([]u8)string("INFO one"), .Normal, sp[:])
			fm_chk(&bad, n == 1 && sp[0].color == g_theme[.Syn_Keyword], fmt.tprintf("%s: ...and INFO is not", name))

			W := int(h.gfx.width)
			count :: proc(px: []u8, W: int, row: int, x1: int, c: [4]f32, rc: ^Render_Ctx) -> (n: int) {
				y0 := int(row_rect_y(rc.px, row))
				for y in y0 ..< y0 + int(line_height(rc.px)) {
					for x in int(col_x(rc.char_w, 0, 0)) ..< x1 {if fm_near(px, (y * W + x) * 4, c, 12) {n += 1}}
				}
				return
			}
			x5 := int(col_x(rc.char_w, 5, 0))
			plain := count(frame(&rc, &h), W, 0, x5, g_theme[.Danger], &rc)
			d.anchor, d.cursor = 0, 9 // over the end of the token and the space after it
			px := frame(&rc, &h)
			red, white, fill := count(px, W, 0, x5, theme_on_selection(g_theme[.Danger]), &rc), count(px, W, 0, x5, g_theme[.On_Selection], &rc), count(px, W, 0, x5, g_theme[.Selection_Doc], &rc)
			fm_chk(&bad, plain > 20 && red * 2 > plain && fill > 100, fmt.tprintf("%s: a selected ERROR stays red on the selection (%d px of red without, %d red, %d of the color, %d of the fill with)", name, plain, red, white, fill))

			// The contrast that the darker quarter of the drawn text reaches.
			d.anchor, d.cursor = 0, 0
			px = frame(&rc, &h)
			con := make([dynamic]f32, context.temp_allocator)
			y0 := int(row_rect_y(rc.px, 3))
			for y in y0 ..< y0 + int(line_height(rc.px)) {
				for x in int(col_x(rc.char_w, 0, 0)) ..< int(col_x(rc.char_w, 43, 0)) {
					i := (y * W + x) * 4
					c := theme_contrast({f32(px[i + 2]) / 255, f32(px[i + 1]) / 255, f32(px[i]) / 255, 1}, g_theme[.Bg_Base])
					if c > 1.5 {append(&con, c)}
				}
			}
			slice.sort(con[:])
			if len(con) > 0 {quart[1 if light else 0] = con[len(con) / 4]}
		}
		fm_chk(&bad, quart[1] > 2.4, fmt.tprintf("the thinnest quarter of dark text reaches %.2f:1 in Light (Dark: %.2f)", quart[1], quart[0]))

		// Names in a row with no room: whole while nothing is in the close slot.
		g_theme = theme_dark()
		for app_live_count(&app) > 0 && len(app.docs) > 0 {
			k := -1
			for x, i in app.docs {if x != nil && x.path != "" {k = i}}
			if k < 0 {break}
			app_close(&app, k)
		}
		for f in ([]string{"sample.md", "people.csv", "readme.md", "config.json", "notes.txt", "values.yaml", "a.py", "server.log", "todo.txt"}) {fm_doc(&app, "x", fmt.tprintf("C:\\x\\%s", f))}
		cut, whole, moved := 0, 0, 0
		for w := f32(600); w <= 1280; w += 40 {
			B := title_bar(&app, &h.window, &h.text, w)
			for v in B.views {
				full := tab_label(&app, app.docs[v.slot])
				if v.title != full {
					cut += 1
					if v.rest == full {whole += 1}
				}
				if v.parts.rest.x != v.parts.label.x || v.parts.rest.x + v.parts.rest.w > v.card.x + v.card.w {moved += 1}
			}
		}
		fm_chk(&bad, cut >= 10 && whole == cut && moved == 0, fmt.tprintf("full rows cut %d names beside a close button; %d of them are whole without it, from the same place (%d moved)", cut, whole, moved))
		return
	}

	@(private = "file")
	Fm_Gpu :: struct {
		h:  Headless_Gpu,
		rc: Render_Ctx,
	}

	@(private = "file")
	fm_gpu :: proc(g: ^Fm_Gpu, app: ^App, w, h: i32) -> bool {
		if !headless_gpu_init(&g.h, w, h, "firstminutestest") {return false}
		app.settings = settings_default()
		menu_init(&app.menu)
		g.rc = Render_Ctx{&g.h.gfx, &g.h.text, &g.h.quads, app, &g.h.window, 0, 0, 0, true}
		active_render_ctx = &g.rc
		BASE_PX = f32(clamp(app.settings.font_size, FONT_SIZE_MIN, FONT_SIZE_MAX))
		metrics_recompute(&g.rc)
		return true
	}

	// --- 8. the last warning keeps its room ------------------------------------------------------
	@(private = "file")
	fm_footer_says :: proc() -> (bad: int) {
		fmt.println("-- after Keep mine the footer always says it --")
		app: App
		g: Fm_Gpu
		if !fm_gpu(&g, &app, 1300, 700) {return bad + 1}
		defer {app_destroy(&app);headless_gpu_destroy(&g.h);active_render_ctx = nil}
		n, gone, over := 0, 0, 0
		first := ""
		for f in ([]string{"C:\\x\\a.txt", "C:\\x\\a.md", "C:\\x\\a.csv", "C:\\x\\a.log"}) {
			d := fm_doc(&app, strings.repeat("a,b,c and more of it\n", 40, context.temp_allocator), f)
			doc_type_resolve(d, .Open)
			d.disk_changed, d.modified, d.disk_kept = true, true, true
			for dpi in ([]u32{96, 144}) {
				g.h.window.dpi = dpi
				metrics_recompute(&g.rc)
				for sel in ([]int{0, 1, 70, 800}) {
					for revealed in ([]bool{false, true}) {
						for w := f32(300); w <= 1300; w += 10 {
							free_all(context.temp_allocator)
							d.anchor, d.cursor = 0, sel
							app.saved_on, app.saved_started = sel == 0, app_now()
							app.footer.over = revealed
							F := doc_footer_layout(&app, d, &g.h.text, w, 700)
							c := footer_cell_of(&F, .Message)
							n += 1
							if c == nil || c.label != "Changed on disk" || c.o.box.x < 0 || c.o.box.x + c.o.box.w > w {
								gone += 1
								if first == "" {first = fmt.aprintf("%s at %.0f, %d %%, %d selected", f, w, dpi * 100 / 96, sel)}
							}
							for &x in F.cells {
								if c != nil && &x != c && x.o.hit.x < c.o.hit.x + c.o.hit.w && c.o.hit.x < x.o.hit.x + x.o.hit.w {over += 1}
							}
						}
					}
				}
			}
		}
		app.footer.over = false
		fm_chk(&bad, gone == 0 && over == 0, fmt.tprintf("Changed on disk is there and whole in %d footers from 300 px on, with and without a selection (%d without it, %d over another cell%s%s)", n, gone, over, "; first: " if first != "" else "", first))
		return
	}

	// --- 9. the keyboard is on a button of a message, not on a number -----------------------------
	@(private = "file")
	fm_focus :: proc() -> (bad: int) {
		fmt.println("-- F6: a certain button of a certain message --")
		app: App
		g: Fm_Gpu
		if !fm_gpu(&g, &app, 1280, 800) {return bad + 1}
		defer {app_destroy(&app);headless_gpu_destroy(&g.h);active_render_ctx = nil}
		t, win := &g.h.text, &g.h.window
		d := fm_doc(&app, "text\n", "C:\\x\\a.txt")
		settle :: proc(app: ^App, d: ^Document, t: ^plat.Text) {_ = tab_note_frame(app, d, t, 1280, 800, 24)}
		f6 :: proc(app: ^App, d: ^Document, t: ^plat.Text, win: ^plat.Window) {
			settle(app, d, t)
			focus_region_set(app, d, .Notice, t, win)
			settle(app, d, t)
			app.focus.seen = true // the frame was drawn
		}
		d.modified, d.backup_failed = true, true
		f6(&app, d, t, win)
		fm_chk(&bad, app.focus.button.row == .Backup_Failed, fmt.tprintf("the ring is on the backup's Save (%v)", app.focus.button))
		d.disk_changed = true // a row comes in above it
		settle(&app, d, t)
		r, _, _, _, on, _ := focus_ring(&app, d, t, win, 1280, 800, true)
		V := tab_note_view(&app, d, t, 1280, 800)
		fm_chk(&bad, V.n == 2 && on && r == V.rows[1].acts[0], "a row that comes up above does not take it: the ring went down with its button")
		fm_chk(&bad, focus_activate(&app, d, t, win) == .Save, "...and Enter runs that one, Save, and not the first row's Reload")

		// Each button of each row, by its own Enter.
		want := [?]Command_Id{.Reload, .None, .Save}
		for w, i in want {
			d.disk_kept = false
			f6(&app, d, t, win)
			for _ in 0 ..< i {focus_step(&app, d, t, win, 1)}
			app.focus.seen = true
			got := focus_activate(&app, d, t, win)
			fm_chk(&bad, got == w && d.disk_kept == (i == 1), fmt.tprintf("button %d of the two rows runs %v (%v)", i, w, got))
		}

		// Not before the ring was seen there.
		d.disk_kept = false
		f6(&app, d, t, win)
		app.focus.seen = false
		fm_chk(&bad, focus_activate(&app, d, t, win) == .None && app.focus.region == .Notice, "an Enter that came before the ring was drawn does nothing")

		// A card comes up over it: still the row's.
		app.focus.seen = true
		app_error(&app, "Could not copy.")
		settle(&app, d, t)
		fm_chk(&bad, app.focus.button.row == .Changed && focus_activate(&app, d, t, win) == .Reload, "a card that comes up does not take it either")

		// The card goes, and another one is there: not that one's button.
		f6(&app, d, t, win)
		on_card := app.focus.button.card != 0
		notice_next(&app)
		app_error(&app, "Could not copy.")
		settle(&app, d, t)
		fm_chk(&bad, on_card && app.focus.region == .None && app.focus_lost, "the card it was on is gone: back to the text, although another card is up")

		// ...and a key on its way to it does nothing, for a moment.
		key :: proc(k: plat.Key, ctrl := false) -> plat.Input_Event {
			ev: plat.Input_Event
			ev.kind, ev.key, ev.ctrl = .Key, k, ctrl
			return ev
		}
		fm_chk(&bad, focus_lost_key(&app, key(.Enter)) && focus_lost_key(&app, key(.Tab)) && !focus_lost_key(&app, key(.Down)) && !focus_lost_key(&app, key(.S, true)), "Enter and Tab do nothing then; other keys do")
		app.focus_lost_at = {}
		fm_chk(&bad, !focus_lost_key(&app, key(.Enter)) && !app.focus_lost, "...and after that Enter is the text's again")

		// The same row of another tab is another message.
		notice_next(&app)
		e := fm_doc(&app, "text\n", "C:\\x\\b.txt")
		e.modified, e.disk_changed = true, true
		for x, i in app.docs {if x == d {app_activate(&app, i)}}
		f6(&app, d, t, win)
		for x, i in app.docs {if x == e {app_activate(&app, i)}}
		settle(&app, e, t)
		fm_chk(&bad, app.focus.region == .None, "another tab with the same row: the keyboard is in its text")
		return
	}

	// --- 10. a failed save comes first and is never folded ----------------------------------------
	@(private = "file")
	fm_save_first :: proc() -> (bad: int) {
		fmt.println("-- the queue: a failed save first, and by its name --")
		app: App
		app.settings = settings_default()
		defer app_destroy(&app)
		docs: [12]^Document
		for i in 0 ..< len(docs) {
			docs[i] = fm_doc(&app, "x", fmt.tprintf("C:\\x\\%d.md", i))
			notice_tick(&app, false)
			notice_error(&app, fmt.tprintf("Could not find %d.", i), .Link_Failed)
			notice_tick(&app, false)
		}
		last := docs[len(docs) - 1]
		notice_error(&app, "Could not save 11.md. The file is read-only.", .Save_Read_Only, nil, last.gen)
		fm_eq(&bad, app.notice, "Could not save 11.md. The file is read-only.", "ten links to nothing in other tabs, then a save that fails: it shows at once")
		notice_error(&app, "Could not save 11.md. The disk is full.", .Save_Failed, nil, last.gen)
		fm_eq(&bad, app.notice, "Could not save 11.md. The disk is full.", "the newest reason takes the place of the old one")
		for i in 0 ..< 10 {notice_error(&app, fmt.tprintf("Could not save %d.md. The disk is full.", i), .Save_Failed, nil, docs[i].gen)}
		said := 0
		others := false
		for app.notice != "" {
			if strings.has_prefix(app.notice, "Could not save") {
				said += 1
				if others {said -= 100} // after another Error
			} else {others = true}
			notice_next(&app)
		}
		fm_chk(&bad, said == 11, fmt.tprintf("eleven files not saved: eleven cards with their names, before every other Error (%d)", said))
		for i in 0 ..< len(app.notice_wait) {delete(app.notice_wait[i].text)}
		clear(&app.notice_wait)

		// A note about a file waits for its tab.
		go :: proc(app: ^App, d: ^Document) {
			for x, i in app.docs {if x == d {app_activate(app, i)}}
			notice_tick(app, false)
		}
		go(&app, docs[0])
		notice_post(&app, "1 byte in this file is not UTF-8 text.", .Info, .Open_Damaged, gen = docs[0].gen)
		go(&app, docs[1]) // opened right after it, before a frame
		fm_eq(&bad, app.notice, "", "a note about the bytes of a file is not over the next file")
		go(&app, docs[0])
		fm_eq(&bad, app.notice, "1 byte in this file is not UTF-8 text.", "...and is there with its own")
		app_note(&app, "Path copied.")
		notice_tick(&app, false)
		notice_next(&app)
		fm_eq(&bad, app.notice, "1 byte in this file is not UTF-8 text.", "...also after another note there")
		return
	}

	// --- 11. a low window ---------------------------------------------------------------------------
	@(private = "file")
	fm_low :: proc() -> (bad: int) {
		fmt.println("-- a low window keeps two lines of text --")
		app: App
		g: Fm_Gpu
		if !fm_gpu(&g, &app, 420, 200) {return bad + 1}
		defer {app_destroy(&app);headless_gpu_destroy(&g.h);active_render_ctx = nil}
		t := &g.h.text
		d := fm_doc(&app, strings.repeat("line\n", 50, context.temp_allocator), "C:\\x\\a.txt")
		n, few, silent, hidden, over := 0, 0, 0, 0, 0
		for dpi in ([]u32{96, 144}) {
			g.h.window.dpi = dpi
			metrics_recompute(&g.rc)
			for hh := f32(150); hh <= 500; hh += 10 {
				for kinds in 0 ..< 6 {
					free_all(context.temp_allocator)
					W, H := sx(420), sx(hh)
					for app.notice != "" {notice_next(&app)}
					app.note_more = false
					d.modified, d.disk_changed, d.backup_failed = true, kinds % 3 != 1, kinds % 3 != 0
					if kinds >= 3 {notice_error(&app, "Could not save a.txt. The file is read-only.", .Save_Read_Only, {{"Remove read-only and save", .Save, ""}, {"Save as…", .Save_As, ""}}, d.gen)}
					tab_note_settle(&app, d, t, W, H)
					top, bot := doc_content_box(d, H)
					V := tab_note_view(&app, d, t, W, H)
					L := notice_layout_for(&app, t, W, H)
					if L.shown {bot = min(bot, L.card.y)}
					n += 1
					if bot - top < 2 * line_height(g.rc.px) - 0.5 {few += 1}
					waits := V.n_waits > 0 || kinds >= 3 && !L.shown
					F := doc_footer_layout(&app, d, t, W, H)
					if (footer_cell_of(&F, .Message) != nil) != waits {silent += 1}
					// Asked for, all of it is there.
					app.note_more = true
					tab_note_settle(&app, d, t, W, H)
					V, L = tab_note_view(&app, d, t, W, H), notice_layout_for(&app, t, W, H)
					if hh >= 180 && (kinds < 3 && V.n == 0 || kinds >= 3 && !L.shown) || hh >= 300 && V.n_waits > 0 {
						hidden += 1
						fmt.printfln("       %.0f high at %d dpi, case %d: rows %d of %d, card %v", hh, dpi, kinds, V.n, V.n + V.n_waits, L.card)
					}
					if V.n > 0 && L.shown && L.card.y + L.card.h > V.rows[0].row.y {over += 1}
				}
			}
		}
		fm_chk(&bad, few == 0, fmt.tprintf("%d windows from 150 to 500 high: two lines of the text in sight (%d with less)", n, few))
		fm_chk(&bad, silent == 0, fmt.tprintf("...and what waits is in the footer, only then (%d wrong)", silent))
		fm_chk(&bad, hidden == 0, fmt.tprintf("a click there or F6 shows the card, or else the rows, and from 300 on all of it (%d not)", hidden))
		fm_chk(&bad, over == 0, fmt.tprintf("...never one over the other (%d)", over))
		return
	}

	// --- 12. the colors on a selection -----------------------------------------------------------------
	@(private = "file")
	fm_selected :: proc() -> (bad: int) {
		fmt.println("-- the colors on a selection, against a letter by letter model --")
		defer g_theme = theme_dark()
		wrong := 0
		for seed in 0 ..< 3000 {
			free_all(context.temp_allocator)
			g_theme = theme_light() if seed % 2 == 0 else theme_dark()
			st := rand.create(u64(seed + 1))
			context.random_generator = rand.default_random_generator(&st)
			N :: 40
			roles := [?]Color_Role{.Syn_Comment, .Syn_Type, .Danger, .Syn_String, .Text_Primary}
			spans := make([dynamic]plat.Text_Span, context.temp_allocator)
			for at := rand.int_max(4); at < N; {
				l := min(1 + rand.int_max(9), N - at)
				append(&spans, plat.Text_Span{start = at, len = l, color = g_theme[rand.choice(roles[:])]})
				at += l + rand.int_max(5)
			}
			lo := rand.int_max(N)
			hi := lo + 1 + rand.int_max(N - lo)
			fg := g_theme[.Text_Muted] if seed % 3 == 0 else g_theme[.Text_Primary]
			want, got: [N][4]f32
			for i in 0 ..< N {want[i], got[i] = fg, fg}
			for s in spans {for i in s.start ..< s.start + s.len {want[i] = s.color}}
			for i in lo ..< hi {want[i] = theme_on_selection(want[i])}
			last, ok := 0, true
			for s in highlight_selected(spans[:], lo, hi, fg) {
				if s.start < last || s.len <= 0 {ok = false}
				for i in s.start ..< s.start + s.len {got[i] = s.color}
				last = s.start + s.len
			}
			if !ok || got != want {wrong += 1}
		}
		fm_chk(&bad, wrong == 0, fmt.tprintf("3,000 rows with a selection anywhere (%d wrong)", wrong))

		// Read view: the same colors, seen in the frame.
		{
			g_theme = theme_dark()
			ra: App
			g: Fm_Gpu
			if !fm_gpu(&g, &ra, 800, 500) {return bad + 1}
			defer {app_destroy(&ra);headless_gpu_destroy(&g.h);active_render_ctx = nil}
			d := fm_doc(&ra, "Text\n\n```c\n// a comment that is long enough to see\nint x = 1;\n```\n", "C:\\x\\a.md")
			d.md_mode = .Preview
			look :: proc(g: ^Fm_Gpu, c: [4]f32) -> (n: int) {
				render_frame(&g.rc, false)
				render_frame(&g.rc, false)
				buf, _ := plat.gfx_readback_bgra(&g.h.gfx, context.temp_allocator)
				for i := 0; i + 3 < len(buf); i += 4 {if fm_near(buf, i, c, 6) {n += 1}}
				return
			}
			raw := g_theme[.Syn_Comment]
			before := look(&g, raw)
			md_preview_select_all(d)
			after, toned := look(&g, raw), look(&g, theme_on_selection(raw))
			fm_chk(&bad, before > 20 && after == 0 && toned > 20, fmt.tprintf("Read view: a selected comment has the color for a selection (%d px of its own before, %d after, %d of the other)", before, after, toned))
		}

		// Find hits in high contrast: readable on the highlight.
		app: App
		app.settings = settings_default()
		defer app_destroy(&app)
		d := fm_doc(&app, "aa bb aa\n")
		find_open(d, false, true)
		for r in "aa" {find_input_rune(d, r)}
		find_wait(d)
		g_theme = theme_high_contrast(HC_NIGHT_SKY)
		m := find_row_marks(d, 0, 8, 0, 0, g_theme[.Text_Primary])
		fm_chk(&bad, len(m) == 2 && theme_contrast(m[0].color, g_theme[.Find_Match_Bg]) >= 4.5, "high contrast: the text on every find hit can be read")
		return
	}
}
