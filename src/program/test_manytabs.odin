#+build-project-name !product
// Layer: program -- `manytabstest`: a window with hundreds of tabs. All of them come back at
// the next start and all of their files are watched; an older Newtpad that reads the new
// session.txt keeps every unsaved text; a damaged session.txt costs no text.
//
// Everything goes through the real session_save and session_start_restore, over a store of
// its own under the mode's scratch NEWTPAD_SESSION_DIR. The dispatch arm is in test_modes.odin.
package main

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:time"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	mt_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	mt_root: string
	@(private = "file")
	mt_seq: int

	// A store of its own for one case, with a folder `f` for its files.
	mt_store :: proc(name: string) -> string {
		if mt_root == "" {mt_root = fmt.aprintf("%s\\newtpad-manytabs-%d", os.get_env("TEMP", context.temp_allocator), plat.process_id())}
		mt_seq += 1
		plat.dir_create(mt_root)
		dir := fmt.aprintf("%s\\%d-%s", mt_root, mt_seq, name)
		plat.dir_create(dir)
		plat.dir_create(fmt.tprintf("%s\\f", dir))
		os.set_env("NEWTPAD_SESSION_DIR", dir)
		return dir
	}

	mt_cleanup :: proc() {if mt_root != "" {plat.dir_remove_all(mt_root)}}

	mt_text :: proc(d: ^Document) -> string {return string(base.pt_collect(&d.pt, context.temp_allocator))}
	mt_write :: proc(p, s: string) {_ = os.write_entire_file(p, transmute([]u8)s)}
	mt_read :: proc(p: string) -> string {
		b, ok := plat.file_read_all(p, context.temp_allocator)
		return string(b) if ok else "<missing>"
	}

	// `n` tabs: files, but for the numbers in `unsaved`, which are texts with no file.
	mt_app :: proc(store: string, n: int, unsaved: []int) -> ^App {
		a := new(App)
		a.settings = settings_default()
		for i in 0 ..< n {
			d := new(Document)
			if slice.contains(unsaved, i) {
				doc_from_content_into(d, transmute([]u8)strings.clone(mt_unsaved(i)), "", .UTF8)
			} else {
				p := mt_file(store, i)
				mt_write(p, fmt.tprintf("file %d\n", i))
				doc_open_into(d, p)
			}
			app_add(a, d)
		}
		return a
	}
	mt_file :: proc(store: string, i: int) -> string {return fmt.tprintf("%s\\f\\file %d.txt", store, i)}
	mt_unsaved :: proc(i: int) -> string {return fmt.tprintf("unsaved text %d\n", i)}

	mt_end :: proc(a: ^App) {
		app_destroy(a)
		free(a)
		session_store_reset("")
	}

	mt_start :: proc() -> ^App {
		a := new(App)
		a.settings = settings_default()
		session_start_restore(a, true)
		return a
	}

	// Is every tab of mt_app back, in its place?
	@(private = "file")
	mt_whole :: proc(a: ^App, store: string, n: int, unsaved: []int) -> (ok: bool, why: string) {
		if app_live_count(a) != n {return false, fmt.tprintf("%d tabs", app_live_count(a))}
		for d, i in a.docs {
			want := mt_unsaved(i) if slice.contains(unsaved, i) else fmt.tprintf("file %d\n", i)
			if got := mt_text(d); got != want {return false, fmt.tprintf("tab %d is %q", i, got)}
		}
		return true, ""
	}

	// What a build up to 0.142.2 did with a session.txt: it opened every line, and wrote the
	// first 64 of them. The backup numbers that were still named then.
	@(private = "file")
	mt_old_build :: proc(txt: string) -> (named: [dynamic]int, tabs: int) {
		named = make([dynamic]int, context.temp_allocator)
		for line, i in strings.split_lines(txt, context.temp_allocator) {
			if i < 2 {continue}
			parts := strings.split_n(line, " ", 15, context.temp_allocator)
			if len(parts) < 6 {continue}
			tabs += 1
			b := 0
			neg := strings.has_prefix(parts[5], "-")
			for c in parts[5] {if c >= '0' && c <= '9' {b = b * 10 + int(c - '0')}}
			if !neg && tabs <= 64 {append(&named, b)}
		}
		return
	}

	many_tabs_test :: proc() -> int {
		bad := 0
		defer mt_cleanup()
		mt_session_part(&bad)
		mt_damage_part(&bad)
		mt_label_part(&bad)
		mt_watch_part(&bad)
		return bad
	}

	@(private = "file")
	mt_session_part :: proc(bad: ^int) {
		Row :: struct {
			n, active: int,
			unsaved:   []int,
			order:     bool, // session.txt has an `order` line
		}
		rows := []Row {
			{64, 63, {0, 63}, false},
			{65, 64, {}, false},
			{65, 64, {64}, true},
			{400, 200, {3, 70, 399}, true},
			{MAX_SESSION_TABS, 999, {0, 64, 500, 999}, true},
		}
		for r in rows {
			fmt.printfln("-- %d tabs, unsaved %v, tab %d in front --", r.n, r.unsaved, r.active)
			store := mt_store("session")
			a := mt_app(store, r.n, r.unsaved)
			app_activate(a, r.active)
			mt_chk(bad, session_save(a), "saved")
			mt_end(a)
			txt := mt_read(fmt.tprintf("%s\\session.txt", store))
			mt_chk(bad, strings.contains(txt, "\norder ") == r.order, fmt.tprintf("an order line: %v", r.order))
			named, _ := mt_old_build(txt)
			mt_chk(bad, len(named) == len(r.unsaved), fmt.tprintf("a build of 64 tabs still names %d of %d unsaved texts", len(named), len(r.unsaved)))
			t0 := time.tick_now()
			b := mt_start()
			ms := time.duration_milliseconds(time.tick_since(t0))
			ok, why := mt_whole(b, store, r.n, r.unsaved)
			mt_chk(bad, ok && b.active == r.active, fmt.tprintf("all are back in %.0f ms, tab %d in front %s", ms, b.active, why))
			// ...and the same again from what that start writes.
			session_save(b)
			mt_end(b)
			c := mt_start()
			ok, why = mt_whole(c, store, r.n, r.unsaved)
			mt_chk(bad, ok && c.active == r.active, fmt.tprintf("and after a second save %s", why))
			mt_end(c)
		}

		fmt.println("-- more tabs than a start opens --")
		N :: MAX_SESSION_TABS + 5
		store := mt_store("over")
		a := mt_app(store, N, {N - 2})
		app_activate(a, 0)
		session_save(a)
		mt_end(a)
		b := mt_start()
		last := b.docs[len(b.docs) - 1]
		mt_chk(bad, app_live_count(b) == MAX_SESSION_TABS + 1 && mt_text(last) == mt_unsaved(N - 2), fmt.tprintf("%d tabs are back, the last one with the unsaved text %q", app_live_count(b), mt_text(last)))
		mt_end(b)
	}

	// session.txt as damage, another build or a person can leave it.
	@(private = "file")
	mt_damage_part :: proc(bad: ^int) {
		fmt.println("-- a session.txt that is wrong --")
		N :: 70
		UN := []int{2, 69}
		base_of :: proc(store: string) -> string {
			a := mt_app(store, N, {2, 69})
			app_activate(a, 5)
			session_save(a)
			mt_end(a)
			return mt_read(fmt.tprintf("%s\\session.txt", store))
		}
		order :: proc(txt, with: string) -> string {
			at := strings.index(txt, "\norder ") + 1
			end := at + strings.index_byte(txt[at:], '\n')
			return strings.concatenate({txt[:at], with, txt[end:]}, context.temp_allocator)
		}
		Row :: struct {
			name: string,
			make: proc(txt: string) -> string,
		}
		@(static) odr: proc(txt, with: string) -> string
		odr = order
		rows := []Row {
			{"no order line", proc(t: string) -> string {return odr(t, "x")}},
			{"an order that is short", proc(t: string) -> string {return odr(t, "order 0,1,2")}},
			{"an order with one twice", proc(t: string) -> string {return odr(t, fmt.tprintf("order %s0", strings.repeat("0,", N - 1, context.temp_allocator)))}},
			{"an order with numbers out of range", proc(t: string) -> string {return odr(t, "order -1,99999999999999999999,7")}},
			{"an order that is no numbers", proc(t: string) -> string {return odr(t, "order a,,b")}},
			{"an active tab that is not there", proc(t: string) -> string {
					s, _ := strings.replace(t, "\nactive ", "\nactive 99999999999", 1, context.temp_allocator)
					return s
				}},
			{"100,000 tabs whose files are not there", proc(t: string) -> string {
					line := "0 0 0 0 0 -1 0 0 0 0 0 0 - 0 Q:\\nothing\\there.txt\n"
					cut := strings.index(t, "\norder ") + 1
					return strings.concatenate({t[:cut], strings.repeat(line, 100_000, context.temp_allocator), t[cut:]}, context.temp_allocator)
				}},
			{"wrong numbers in every field of a tab", proc(t: string) -> string {
					cut := strings.index(t, "\norder ") + 1
					return strings.concatenate({t[:cut], "-5 99999999999999999999 x 77 99 -1 -1 -1 9 99 99 9 5,3,,x,-1,99999999999999999999 99 Q:\\n.txt\n", t[cut:]}, context.temp_allocator)
				}},
			{"cut in the middle", proc(t: string) -> string {return t[:strings.index(t, "\norder ") - 10]}},
		}
		for r in rows {
			store := mt_store("damage")
			txt := base_of(store)
			mt_write(fmt.tprintf("%s\\session.txt", store), r.make(txt))
			t0 := time.tick_now()
			b := mt_start()
			ms := time.duration_milliseconds(time.tick_since(t0))
			got := 0
			for d in b.docs {
				if d == nil {continue}
				t := mt_text(d)
				for i in UN {if t == mt_unsaved(i) {got += 1}}
			}
			mt_chk(bad, got == len(UN) && app_active(b) != nil && app_live_count(b) >= N - 1, fmt.tprintf("%s: %d of %d unsaved texts, %d tabs, %.0f ms", r.name, got, len(UN), app_live_count(b), ms))
			mt_end(b)
		}
	}

	// The labels of a whole row are what each tab's own label is, and take no time with 1,000.
	@(private = "file")
	mt_label_part :: proc(bad: ^int) {
		fmt.println("-- the names in the title row --")
		N :: 1000
		a := new(App)
		slots := make([]int, N, context.temp_allocator)
		labels := make([]string, N, context.temp_allocator)
		for i in 0 ..< N {
			d := new(Document)
			doc_new_into(d)
			// Every tenth name is open twice, and some texts have no file.
			if i % 50 != 7 {d.path, d.path_owned = fmt.aprintf("C:\\folder %d\\sub\\name %d.txt", i, i - i % 10 if i % 10 == 1 else i), true}
			slots[i] = app_add(a, d)
		}
		t0 := time.tick_now()
		one := make([]string, N, context.temp_allocator)
		for s, i in slots {one[i] = tab_label(a, a.docs[s])}
		t1 := time.tick_now()
		tab_labels(a, slots, labels)
		t2 := time.tick_now()
		same := true
		twice := 0
		for l, i in labels {
			if l != one[i] {same = false}
			if strings.contains(l, "/") {twice += 1}
		}
		slow, fast := time.duration_milliseconds(time.tick_diff(t0, t1)), time.duration_milliseconds(time.tick_diff(t1, t2))
		mt_chk(bad, same && twice >= 100, fmt.tprintf("all %d are the same as one by one, %d with their folder", N, twice))
		mt_chk(bad, fast * 5 < slow, fmt.tprintf("together %.2f ms, one by one %.1f ms", fast, slow))
		mt_end(a)
	}

	@(private = "file")
	mt_watch_part :: proc(bad: ^int) {
		fmt.println("-- the watcher's turns --")
		for n in ([]int{0, 1, 5, 64, 65, 400, 1001}) {
			for leads in ([]bool{false, true}) {
				if leads && n == 0 {continue}
				seen := make([]int, n, context.temp_allocator)
				next, most, front := 0, 0, 0
				cycles := 1 + (n + WATCH_PER_CYCLE) / (WATCH_PER_CYCLE - 1)
				for _ in 0 ..< cycles {
					out := make([dynamic]int, context.temp_allocator)
					watch_turn(n, leads, &next, &out)
					most = max(most, len(out))
					for i in out {seen[i] += 1}
					if len(out) > 0 && out[0] == 0 {front += 1}
				}
				all := true
				for s in seen {if s == 0 {all = false}}
				mt_chk(bad, all && most <= WATCH_PER_CYCLE && (!leads || front == cycles), fmt.tprintf("%d files%s: each is looked at in %d cycles, at most %d in one", n, ", one in front" if leads else "", cycles, most))
			}
		}

		fmt.println("-- 300 real files, and the last one changes --")
		store := mt_store("watch")
		N :: 300
		a := mt_app(store, N, {})
		a.active = 0
		w: Watcher
		w.interval_ms = 5
		watcher_start(&w)
		watcher_publish(&w, a)
		sync.mutex_lock(&w.mu)
		kept := raw_data(w.want[N - 1].path)
		sync.mutex_unlock(&w.mu)
		watcher_publish(&w, a)
		sync.mutex_lock(&w.mu)
		same := raw_data(w.want[N - 1].path) == kept
		sync.mutex_unlock(&w.mu)
		mt_chk(bad, same, "a frame with nothing new copies no path")
		// The path stays, and what the tab knows about its file does not.
		a.docs[N - 1].disk_stamp.size += 1
		watcher_publish(&w, a)
		sync.mutex_lock(&w.mu)
		now := w.want[N - 1].stamp == a.docs[N - 1].disk_stamp
		sync.mutex_unlock(&w.mu)
		a.docs[N - 1].disk_stamp.size -= 1
		watcher_publish(&w, a)
		mt_chk(bad, now, "...and takes the version that the tab knows by now")
		mt_write(mt_file(store, N - 1), "another program wrote this\n")
		hit := -1
		out: [dynamic]Watch_Entry
		defer delete(out)
		for _ in 0 ..< 400 {
			time.sleep(5 * time.Millisecond)
			watcher_take(&w, &out)
			for e in out {
				hit = e.slot
				delete(e.path)
			}
			clear(&out)
			if hit >= 0 {break}
		}
		mt_chk(bad, hit == N - 1, fmt.tprintf("its tab is told (slot %d)", hit))
		watcher_stop(&w)
		mt_end(a)
	}
}
