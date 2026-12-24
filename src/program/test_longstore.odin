#+build-project-name !product
// Layer: program -- the last part of `longpathtest`: a settings folder whose path is longer
// than Windows' old limit of 260 characters. keys.txt, rules.txt, the log and the timing
// file are made, read and rolled there.
package main

import "core:fmt"
import "core:os"
import "core:strings"
import plat "src:platform"

when NEWTPAD_TESTS {

	long_store_test :: proc() -> (bad: int) {
		chk :: proc(bad: ^int, ok: bool, label: string) {
			if !ok {bad^ += 1}
			fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
		}
		fmt.println("--- a settings folder with a long path ---")
		was := strings.clone(os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator))
		defer delete(was)
		if was == "" {
			fmt.println("  FAIL NEWTPAD_SESSION_DIR is not set")
			return 1
		}
		dirs: [dynamic]string
		defer delete(dirs)
		dir := fmt.tprintf("%s\\longstore", was)
		for k := 0; k == 0 || len(dir) < 300; k += 1 {
			if k > 0 {dir = fmt.tprintf("%s\\%s", dir, strings.repeat("d", 60, context.temp_allocator))}
			plat.dir_create(dir)
			append(&dirs, dir)
		}
		defer #reverse for d in dirs {plat.dir_remove_all(d)}
		os.set_env("NEWTPAD_SESSION_DIR", dir)
		defer os.set_env("NEWTPAD_SESSION_DIR", was)
		exists :: proc(dir, name: string) -> bool {
			ok, _ := plat.path_exists(fmt.tprintf("%s\\%s", dir, name))
			return ok
		}
		has :: proc(app: ^App, name: string) -> bool {
			for d in app.docs {if d != nil && doc_display_name(d) == name && d.pt.length > 0 {return true}}
			return false
		}

		app := new(App)
		app.settings = settings_default()
		defer {
			app_destroy(app)
			free(app)
		}
		chk(&bad, keymap_edit_current(app) && exists(dir, "keys.txt") && has(app, "keys.txt"), fmt.tprintf("Edit Keybindings makes keys.txt in a folder of %d characters, and opens it", len(dir)))
		plat.file_write_atomic(fmt.tprintf("%s\\keys.txt", dir), transmute([]u8)string("ctrl+k = Undo\n"))
		bound, refused := keymap_load()
		chk(&bad, bound + refused == 1, fmt.tprintf("keys.txt is read there (%d bound, %d refused)", bound, refused))
		keymap_reset()

		chk(&bad, rules_edit_current(app) && exists(dir, "rules.txt") && has(app, "rules.txt"), "Edit Color Rules makes rules.txt, and opens it")
		plat.file_write_atomic(fmt.tprintf("%s\\rules.txt", dir), transmute([]u8)string("no rule\n"))
		on, off := rules_load()
		chk(&bad, on + off == 1, fmt.tprintf("rules.txt is read there (%d on, %d refused)", on, off))
		rules_reset()

		log := fmt.tprintf("%s\\newtpad.log", dir)
		diag_log_for_test(log, "one\n")
		diag_log_for_test(log, "two\n")
		got, _ := plat.file_read_all(log, context.temp_allocator)
		chk(&bad, string(got) == "one\ntwo\n", fmt.tprintf("the log grows at its end (%q)", string(got)))
		big := make([]u8, LOG_FILE_MAX + 1)
		defer delete(big)
		plat.file_write_atomic(log, big)
		plat.file_write_atomic(fmt.tprintf("%s.old", log), transmute([]u8)string("older"))
		diag_log_for_test(log, "new\n")
		got, _ = plat.file_read_all(log, context.temp_allocator)
		old := plat.file_stamp(fmt.tprintf("%s.old", log))
		chk(&bad, string(got) == "new\n" && old.size == i64(len(big)), fmt.tprintf("a large log becomes the old one (%d bytes), and a new one starts (%q)", old.size, string(got[:min(len(got), 20)])))

		perf_for_test(fmt.tprintf("%s\\perf.txt", dir))
		chk(&bad, exists(dir, "perf.txt"), "the timing file is written")
		return
	}
}
