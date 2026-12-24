#+build-project-name !product
// Layer: program -- `latertabstest`: a start reads the file of the tab in front, and the
// others' after the first picture (tab_later.odin). Until then such a tab is a full member
// everywhere, and it is never written as an empty one.
//
// The store helpers are test_manytabs.odin's. A worker is held inside a file by
// g_later_hook. The dispatch arm is in test_modes.odin; real starts, and kills in the middle
// of them, are in tools/drive/manytabstest.py.
package main

import "base:intrinsics"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	lt_hold: bool // atomic: the workers wait in front of the next file
	@(private = "file")
	lt_in: i32 // atomic: how many wait there

	@(private = "file")
	lt_read: i32 // atomic: files that a worker began with
	@(private = "file")
	lt_order: [3]string // the first of them
	@(private = "file")
	lt_slow: string // files with this in their name are on a share that does not answer

	@(private = "file")
	lt_hook :: proc(path: string) {
		if lt_slow != "" && !strings.contains(path, lt_slow) {return}
		if k := intrinsics.atomic_add(&lt_read, 1); int(k) < len(lt_order) {lt_order[k] = path} // the job's own, until it is freed
		intrinsics.atomic_add(&lt_in, 1)
		for intrinsics.atomic_load(&lt_hold) {time.sleep(time.Millisecond)}
		intrinsics.atomic_sub(&lt_in, 1)
	}

	// A start as main.odin makes it.
	@(private = "file")
	lt_start :: proc() -> ^App {
		a := new(App)
		a.settings = settings_default()
		a.later.on = true
		menu_init(&a.menu)
		session_start_restore(a, true)
		return a
	}

	@(private = "file")
	lt_waiting :: proc(a: ^App) -> (n: int) {
		for d in a.docs {if d != nil && d.later != nil {n += 1}}
		return
	}

	// Frames until no tab waits.
	@(private = "file")
	lt_frames :: proc(a: ^App) -> bool {
		for _ in 0 ..< 4000 {
			tabs_later_frame(a)
			if len(a.later.jobs) == 0 {return true}
			time.sleep(time.Millisecond)
		}
		return false
	}

	@(private = "file")
	lt_txt :: proc(store: string) -> string {
		t := mt_read(fmt.tprintf("%s\\session.txt", store))
		if at := strings.last_index(t, "seq "); at >= 0 {return t[:at]}
		return t
	}

	// `n` files of ten lines and unsaved texts, each with a place and a view of its own, and
	// session.txt about them.
	@(private = "file")
	lt_store :: proc(name: string, n: int, unsaved: []int, active: int) -> string {
		store := mt_store(name)
		a := mt_app(store, n, unsaved)
		for d, i in a.docs {
			if d.path == "" {continue}
			body := fmt.tprintf("file %03d\nline two\nline three\nline four, a little longer\nlast\n", i)
			mt_write(d.path, body)
			doc_reload(d)
			d.cursor, d.anchor, d.top = 9 + i % 5, 9, 9
			d.wrap = i % 2 == 0
			append(&d.bookmarks, 9, 18)
		}
		app_activate(a, active)
		session_save(a)
		mt_end(a)
		return store
	}

	later_tabs_test :: proc() -> int {
		bad := 0
		defer mt_cleanup()
		g_later_hook = lt_hook
		defer g_later_hook = nil
		lt_start_part(&bad)
		lt_front_part(&bad)
		lt_missing_part(&bad)
		lt_close_part(&bad)
		lt_find_part(&bad)
		lt_other_part(&bad)
		return bad
	}

	@(private = "file")
	lt_start_part :: proc(bad: ^int) {
		fmt.println("-- a start, a save while the tabs wait, and a crash --")
		N :: 90
		un := []int{4, 50, 88}
		store := lt_store("start", N, un, 30)
		was := lt_txt(store)
		a := lt_start()
		mt_chk(bad, app_live_count(a) == N && lt_waiting(a) == N - len(un) - 1 && a.active == 30 && app_active(a).pt.length > 0, fmt.tprintf("%d tabs, %d wait for their file, tab %d in front has %d bytes", app_live_count(a), lt_waiting(a), a.active, app_active(a).pt.length))
		texts := true
		for i in un {if a.docs[i].later != nil || mt_text(a.docs[i]) != mt_unsaved(i) {texts = false}}
		mt_chk(bad, texts, "every unsaved text is there before the first picture")
		names := true
		for d, i in a.docs {if !slice.contains(un, i) && (doc_display_name(d) != fmt.tprintf("file %d.txt", i) || doc_unsaved(d)) {names = false}}
		mt_chk(bad, names, "each waiting tab has its name, and nothing unsaved")

		// The save of the session, at once, and in the middle of a read.
		mt_chk(bad, session_save(a) && lt_txt(store) == was, "a save while they wait writes the same session.txt, byte for byte")
		intrinsics.atomic_store(&lt_hold, true)
		tabs_later_frame(a)
		for intrinsics.atomic_load(&lt_in) == 0 {time.sleep(time.Millisecond)}
		mt_chk(bad, session_save(a) && lt_txt(store) == was, "...and while a file is being read")
		kept := session_keep(a, true, true)
		mt_chk(bad, len(kept) == 0, "a close asks about nothing")
		// A crash now: the journal, and the start after it.
		emergency_prepare(a)
		wrote := emergency_write(a)
		emergency_close()
		b := lt_start()
		// The journal knows which texts are unsaved, and one is past the 64th tab.
		mt_chk(bad, strings.contains(mt_read(fmt.tprintf("%s\\session.txt", store)), "\norder "), "session.txt out of the crash journal has the order line")
		ok := lt_frames_free(b)
		whole := ok && app_live_count(b) == N && b.active == 30
		for d, i in b.docs {
			want := mt_unsaved(i) if slice.contains(un, i) else mt_read(mt_file(store, i))
			if d == nil || mt_text(d) != want {whole = false}
		}
		mt_chk(bad, wrote && whole, fmt.tprintf("a crash while they wait: %d tabs are back, each with its text", app_live_count(b)))
		mt_end(b)

		intrinsics.atomic_store(&lt_hold, false)
		gens := make([]u64, N, context.temp_allocator)
		revs := make([]u64, N, context.temp_allocator)
		at := make([]^Document, N, context.temp_allocator)
		for d, i in a.docs {gens[i], revs[i], at[i] = d.gen, d.revision, d}
		mt_chk(bad, lt_frames(a) && lt_waiting(a) == 0, "after some frames no tab waits")
		member := true
		for d, i in a.docs {
			if d != at[i] || d.gen != gens[i] || (d.revision == revs[i]) != (slice.contains(un, i) || i == 30) {member = false}
		}
		mt_chk(bad, member, "each is the same tab as before (address and number), with a text of another revision")
		same := true
		for d, i in a.docs {
			if slice.contains(un, i) {continue}
			if mt_text(d) != mt_read(mt_file(store, i)) || d.cursor != 9 + i % 5 || d.anchor != 9 || d.top != 9 || d.wrap != (i % 2 == 0) || len(d.bookmarks) != 2 || !d.disk_stamp.ok || d.modified {same = false}
		}
		mt_chk(bad, same, "each has its text, place, view and bookmarks")
		mt_chk(bad, session_save(a) && lt_txt(store) == was, "...and session.txt is still the same")
		mt_end(a)
	}

	// lt_frames, with the hook out of the way for this App's workers.
	@(private = "file")
	lt_frames_free :: proc(a: ^App) -> bool {
		tabs_load_all(a)
		return lt_waiting(a) == 0
	}

	@(private = "file")
	lt_front_part :: proc(bad: ^int) {
		fmt.println("-- a waiting tab is brought to the front --")
		store := lt_store("front", 20, {}, 0)
		a := lt_start()
		app_activate(a, 7)
		mt_chk(bad, a.active == 7 && mt_text(app_active(a)) == mt_read(mt_file(store, 7)) && app_active(a).cursor == 11, "before any worker runs: its text and its place are there")
		app_switch_relative(a, 1)
		mt_chk(bad, a.active == 8 && app_active(a).pt.length > 0, "the next tab too")
		// While a worker is in the middle of this very file: the nearest in the list, tab 0's
		// neighbor.
		intrinsics.atomic_store(&lt_hold, true)
		tabs_later_frame(a)
		for intrinsics.atomic_load(&lt_in) == 0 {time.sleep(time.Millisecond)}
		slot := -1
		for d, i in a.docs {if d.later != nil && intrinsics.atomic_load(&d.later.state) == .Taken {slot = i}}
		intrinsics.atomic_store(&lt_hold, false)
		if slot >= 0 {app_activate(a, slot)}
		mt_chk(bad, slot >= 0 && a.active == slot && mt_text(app_active(a)) == mt_read(mt_file(store, slot)), fmt.tprintf("tab %d, whose file a worker was reading", slot))
		mt_chk(bad, app_open_path(a, mt_file(store, 12)) && a.active == 12 && app_live_count(a) == 20 && app_active(a).pt.length > 0, "opened again from Explorer: the same tab, with its text")
		lt_frames(a)
		mt_end(a)
	}

	@(private = "file")
	lt_missing_part :: proc(bad: ^int) {
		fmt.println("-- files that are not there any more --")
		store := lt_store("missing", 12, {5}, 6)
		for i in ([]int{6, 7, 2, 9}) {os.remove(mt_file(store, i))}
		a := lt_start()
		mt_chk(bad, app_active(a) != nil && a.active == 5, fmt.tprintf("the file in front and its right neighbor are gone: tab %d is in front", a.active))
		app_activate(a, 2)
		mt_chk(bad, a.active == 5 && a.docs[2] == nil, "a gone one that is clicked: the tab goes, and the one in front stays")
		lt_frames(a)
		mt_chk(bad, app_live_count(a) == 8 && len(a.open_failed) == 4, fmt.tprintf("%d tabs are left, and %d files are named", app_live_count(a), len(a.open_failed)))
		open_fails_say(a)
		mt_chk(bad, strings.contains(a.notice, "4 files"), fmt.tprintf("%q", a.notice))
		mt_end(a)

		// Most of a session's files are away, a stick that is not in: one card, whatever frame
		// each of them was found out in.
		store = lt_store("many-missing", 40, {}, 20)
		for i in 0 ..< 40 {if i % 2 == 1 {os.remove(mt_file(store, i))}}
		a = lt_start()
		cards := 0
		for i := 0; i < 4000 && (len(a.later.jobs) > 0 || i < 3); i += 1 {
			tabs_later_frame(a)
			before := a.notice_serial
			open_fails_say(a)
			if a.notice_serial != before {cards += 1}
			time.sleep(time.Millisecond)
		}
		open_fails_say(a)
		waiting := len(a.notice_wait)
		mt_chk(bad, cards == 1 && waiting == 0 && app_live_count(a) == 20 && strings.contains(a.notice, "20 files") && strings.contains(a.notice, "and 17 more"), fmt.tprintf("20 of 40 files are away: %d card, %d behind it: %q", cards, waiting, a.notice))
		mt_end(a)

		// Every file gone.
		store = lt_store("nothing", 5, {}, 2)
		for i in 0 ..< 5 {os.remove(mt_file(store, i))}
		a = lt_start()
		mt_chk(bad, app_live_count(a) == 0, "every file is gone: no tab, and the start opens an empty one")
		mt_end(a)
		// ...or gone after the start.
		store = lt_store("nothing-later", 5, {}, 2)
		a = lt_start()
		for i in 0 ..< 5 {os.remove(mt_file(store, i))}
		app_close(a, 2)
		mt_chk(bad, app_live_count(a) == 1 && app_active(a) != nil && app_active(a).path == "", "the last one that can be read is closed: an empty tab")
		mt_end(a)
	}

	@(private = "file")
	lt_close_part :: proc(bad: ^int) {
		fmt.println("-- a waiting tab is closed --")
		store := lt_store("close", 10, {}, 0)
		a := lt_start()
		request_close_tab(a, 4, nil)
		mt_chk(bad, a.docs[4] == nil && !question_active(a) && lt_waiting(a) == 8, "no question, and it is gone")
		r, _ := closed_reopen(a)
		mt_chk(bad, r == .Reopened && app_active(a).path == mt_file(store, 4) && app_active(a).cursor == 13, fmt.tprintf("Reopen Closed Tab: at its place (%d)", app_active(a).cursor))
		// One whose file is being read at this moment, and then the whole window.
		intrinsics.atomic_store(&lt_hold, true)
		tabs_later_frame(a)
		for intrinsics.atomic_load(&lt_in) == 0 {time.sleep(time.Millisecond)}
		slot := -1
		for d, i in a.docs {if d != nil && d.later != nil && intrinsics.atomic_load(&d.later.state) == .Taken {slot = i}}
		request_close_tab(a, slot, nil)
		mt_chk(bad, a.docs[slot] == nil, fmt.tprintf("tab %d, whose file was being read", slot))
		intrinsics.atomic_store(&lt_hold, false)
		mt_chk(bad, lt_frames(a) && app_live_count(a) == 9, "what was read for it is dropped")
		mt_end(a)

		store = lt_store("quit", 30, {3}, 0)
		was := lt_txt(store)
		a = lt_start()
		tabs_later_frame(a)
		session_save(a)
		mt_end(a) // joins the workers wherever they are
		mt_chk(bad, lt_txt(store) == was, "a window that closes at once leaves the same session.txt")
	}

	@(private = "file")
	lt_find_part :: proc(bad: ^int) {
		fmt.println("-- Find and Replace in all tabs --")
		store := lt_store("find", 12, {5}, 0)
		a := lt_start()
		src := app_active(a)
		find_open_seeded(src, true, "two", true)
		append(&src.find.replace, "2")
		a.find_all = true
		find_merge(src)
		find_all_tick(a)
		t := find_all_totals(a)
		mt_chk(bad, t.partial && find_all_running(a), fmt.tprintf("while tabs wait the count goes on (%d so far)", t.total))
		lt_frames(a)
		for _ in 0 ..< 200 {find_all_tick(a);if !find_all_running(a) {break};time.sleep(time.Millisecond)}
		t = find_all_totals(a)
		mt_chk(bad, t.total == 11 && t.tabs == 11 && !t.partial, fmt.tprintf("then it is %d in %d tabs", t.total, t.tabs))
		mt_end(a)

		a = lt_start()
		src = app_active(a)
		find_open_seeded(src, true, "two", true)
		append(&src.find.replace, "2")
		a.find_all = true
		find_merge(src)
		r := find_all_replace_all(a)
		right := r.replaced == 11 && r.tabs == 11
		for d, i in a.docs {if i != 5 && !strings.contains(mt_text(d), "line 2\n") {right = false}}
		mt_chk(bad, right, fmt.tprintf("Replace All before they were read: %d in %d tabs", r.replaced, r.tabs))
		session_save(a)
		mt_end(a)
		b := lt_start()
		right = app_live_count(b) == 12 && lt_waiting(b) == 0
		for d, i in b.docs {if i != 5 && (d == nil || !strings.contains(mt_text(d), "line 2\n") || !d.modified) {right = false}}
		mt_chk(bad, right, "...and all of it is back at the next start")
		mt_end(b)

		// Pressed while tabs wait: the question comes when all are counted, and its number is
		// what is replaced.
		store = lt_store("ask", 12, {5}, 0)
		a = lt_start()
		src = app_active(a)
		find_open_seeded(src, true, "two", true)
		append(&src.find.replace, "2")
		a.find_all = true
		find_merge(src)
		replace_tabs_start(a, src)
		early := question_active(a)
		for i := 0; i < 4000 && !question_active(a); i += 1 {
			tabs_later_frame(a)
			find_all_tick(a)
			time.sleep(time.Millisecond)
		}
		q := question_head(a)
		asked, tabs, n := 0, 0, 0
		if q != nil && !q.partial {asked, tabs, n = q.total, q.tabs, find_all_replace_all(a, q.set).replaced}
		mt_chk(bad, !early && asked == 11 && tabs == 11 && n == 11, fmt.tprintf("Replace All while tabs wait: it asks later (%v), about %d in %d tabs, and replaces %d", !early, asked, tabs, n))
		question_drop_all(a)
		mt_end(a)

		// The same while memory is short: their files are not read, for nobody knows how long.
		store = lt_store("ask-short", 12, {5}, 0)
		a = lt_start()
		src = app_active(a)
		find_open_seeded(src, true, "line", true)
		append(&src.find.replace, "2")
		a.find_all = true
		find_merge(src)
		plat.memory_free_test = 0
		replace_tabs_start(a, src)
		for i := 0; i < 300 && !question_active(a); i += 1 {
			tabs_later_frame(a)
			find_all_tick(a)
			time.sleep(time.Millisecond)
		}
		q = question_head(a)
		waiting := lt_waiting(a)
		body := question_view(a, q).body if q != nil else ""
		mt_chk(bad, q != nil && q.partial && waiting > 0 && q.unread == waiting && strings.has_prefix(body, fmt.tprintf("%d tabs are not read yet", waiting)), fmt.tprintf("...and while memory is short: it asks, and names the %d tabs that are not read: %q", waiting, body))
		tabs = find_all_replace_all(a, q.set).tabs if q != nil else 0
		plat.memory_free_test = -1
		mt_chk(bad, tabs == 11, fmt.tprintf("...and replaces in them too (%d tabs)", tabs))
		question_drop_all(a)
		mt_end(a)
		_ = store
	}

	@(private = "file")
	lt_other_part :: proc(bad: ^int) {
		fmt.println("-- the watcher, a changed file, a large one, the Recovered folder --")
		store := lt_store("other", 8, {}, 0)
		mt_write(mt_file(store, 3), "other text\n") // changed while Newtpad was closed
		{
			b := make([]u8, 300_000, context.temp_allocator)
			for &c, i in b {c = '\n' if i % 50 == 49 else 'a' + u8(i % 26)}
			_ = os.write_entire_file(mt_file(store, 4), b)
		}
		was := doc_source_threshold
		doc_source_threshold = 200_000 // file 4 is read in blocks
		defer doc_source_threshold = was
		a := lt_start()
		w: Watcher
		watcher_start(&w)
		watcher_publish(&w, a)
		n0 := len(w.want)
		lt_frames(a)
		watcher_publish(&w, a)
		mt_chk(bad, n0 == 1 && len(w.want) == 8, fmt.tprintf("the watcher has %d file while they wait, and %d after", n0, len(w.want)))
		watcher_stop(&w)
		d := a.docs[3]
		mt_chk(bad, mt_text(d) == "other text\n" && len(d.bookmarks) == 0 && d.cursor == d.pt.length && !d.disk_changed, "a file that changed: its new text, no old bookmarks")
		big := a.docs[4]
		app_activate(a, 4)
		mt_chk(bad, big.fsrc != nil && mt_text(big) == mt_read(mt_file(store, 4)), "a large file: read in blocks, by the main thread now")
		mt_end(a)

		// A share that does not answer keeps only its own files waiting.
		store = lt_store("share", 12, {}, 0)
		a = lt_start()
		for j in a.later.jobs {j.remote = strings.contains(j.path, "file 1.txt") || strings.contains(j.path, "file 2.txt")}
		lt_slow = "file 1.txt"
		intrinsics.atomic_store(&lt_hold, true)
		for i := 0; i < 2000 && lt_waiting(a) > 1; i += 1 {
			tabs_later_frame(a)
			time.sleep(time.Millisecond)
		}
		left := lt_waiting(a)
		intrinsics.atomic_store(&lt_hold, false)
		mt_chk(bad, left == 1 && lt_frames(a), fmt.tprintf("a file on a share that does not answer: %d tab waits for it, and the others do not", left))
		lt_slow = ""
		mt_end(a)

		// The nearest to the one in front first, and one slow file of this PC holds up nobody.
		store = lt_store("near", 30, {}, 15)
		a = lt_start()
		intrinsics.atomic_store(&lt_read, 0)
		intrinsics.atomic_store(&lt_hold, true)
		tabs_later_frame(a)
		for intrinsics.atomic_load(&lt_in) < 3 {time.sleep(time.Millisecond)}
		near := 0
		for p in lt_order {for n in ([]int{14, 16, 17}) {if p == mt_file(store, n) {near += 1}}}
		lt_slow = "file 16.txt"
		intrinsics.atomic_store(&lt_hold, false)
		lt_frames(a)
		mt_chk(bad, near == 3, fmt.tprintf("tab 15 is in front: 14, 16 and 17 are read first (%d of 3)", near))
		mt_end(a)
		a = lt_start()
		intrinsics.atomic_store(&lt_hold, true)
		for i := 0; i < 2000 && lt_waiting(a) > 1; i += 1 {
			tabs_later_frame(a)
			time.sleep(time.Millisecond)
		}
		left = lt_waiting(a)
		intrinsics.atomic_store(&lt_hold, false)
		mt_chk(bad, left == 1 && lt_frames(a), fmt.tprintf("the first file is slow: %d tab waits", left))
		lt_slow = ""
		mt_end(a)

		// A tab that is dragged out while it waits: with its text, or not at all.
		store = lt_store("drag", 6, {}, 0)
		a = lt_start()
		os.remove(mt_file(store, 3))
		h := fmt.aprintf("%s\\handover-1-1", store)
		mt_chk(bad, tab_hand_over(a, 2, h) && a.docs[2] != nil && tab_has_text(a.docs[2]), "a tab that waits is handed over: its file is read first")
		os.remove(h)
		gone := !tab_hand_over(a, 3, h)
		ex, _ := plat.path_exists(h)
		mt_chk(bad, gone && !ex && a.docs[3] == nil && len(a.open_failed) == 1, "its file is gone: nothing goes to another window, and it is said")
		mt_end(a)

		// No memory to spare: the workers wait, and a tab that is shown is read all the same.
		store = lt_store("short", 10, {}, 0)
		plat.memory_free_test, plat.memory_total_test = 1 << 30, 16 << 30
		a = lt_start()
		for _ in 0 ..< 50 {
			tabs_later_frame(a)
			time.sleep(time.Millisecond)
		}
		_, soon := tabs_later_wait_ms(a)
		paused := lt_waiting(a) == 9 && !soon
		app_activate(a, 5)
		shown := app_active(a).pt.length > 0 && lt_waiting(a) == 8
		plat.memory_free_test = -1
		mt_chk(bad, paused && shown && lt_frames(a) && lt_waiting(a) == 0, "memory is short: the others wait until it is not, one that is shown is read")
		mt_end(a)

		// ...and when it gets short while they read: the file in hand is the last one.
		store = lt_store("short-later", 12, {}, 0)
		a = lt_start()
		intrinsics.atomic_store(&lt_hold, true)
		tabs_later_frame(a)
		for intrinsics.atomic_load(&lt_in) < 3 {time.sleep(time.Millisecond)}
		plat.memory_free_test = 1 << 30
		intrinsics.atomic_store(&lt_hold, false)
		for _ in 0 ..< 50 {
			tabs_later_frame(a)
			time.sleep(time.Millisecond)
		}
		left = lt_waiting(a)
		plat.memory_free_test = -1
		mt_chk(bad, left == 8 && lt_frames(a), fmt.tprintf("memory gets short on the way: %d of 11 still wait", left))
		mt_end(a)

		// A file of the Recovered folder that a waiting tab has open, under another spelling.
		store = mt_store("recovered")
		dir, _ := recovered_dir()
		p := fmt.tprintf("%s\\2026-01-02 030405 1 Untitled.txt", dir)
		mt_write(p, "kept text\n")
		link := fmt.tprintf("%s\\f\\same.txt", store)
		if !plat.file_hard_link_for_test(link, p) {
			mt_chk(bad, false, "a hard link for the case")
			return
		}
		c := mt_app(store, 2, {})
		d2 := new(Document)
		doc_open_into(d2, link)
		app_add(c, d2)
		app_activate(c, 0)
		session_save(c)
		mt_end(c)
		c = lt_start()
		mt_chk(bad, app_live_count(c) == 3 && lt_waiting(c) == 2, fmt.tprintf("its file is not opened a second time (%d tabs)", app_live_count(c)))
		mt_end(c)
	}
}
