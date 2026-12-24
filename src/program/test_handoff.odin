#+build-project-name !product
// Layer: program -- `handofftest`: what Newtpad hands to Windows' shell.
//
// NOTHING IS OPENED. shell_execute's calls are recorded (plat.shell_last) and
// stop there, a server's zone is test_zone_fake's, a drive letter's answer is
// hf_drive's, and server names end in `.test` or `.invalid`.
//
//   1. the call: Explorer by its full path, the exact command line, and what the
//      three procedures refuse from any caller;
//   2. a program is started by its full path only;
//   3. the address a browser or a mail program gets, with Windows' own punycode;
//   4. a document's link, from its text to the call, for a Markdown, an HTML and
//      an editor link: a target no file can have is refused with a notice, a good
//      one still works, and the text the server question judges is the text that
//      is handed over.
//
// The rules' own tables are in base (shell_text_test.odin). The dispatch arm is in
// test_modes.odin (modeguardtest and the sweep read it there).
package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	hf_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	// N: is a network drive on an intranet server; C: a fixed disk; the letter of
	// this test's own folder is a fixed disk too.
	@(private = "file")
	hf_drive :: proc(letter: u8) -> (kind: u32, target: string) {
		if letter == 'N' {return plat.DRIVE_REMOTE, `\Device\LanmanRedirector\;N:00000000000abcde\files.intranet.test\share`}
		if letter == 'C' || letter == hf_letter {return plat.DRIVE_FIXED, ""}
		return 1, "" // DRIVE_NO_ROOT_DIR
	}
	@(private = "file")
	hf_letter: u8

	handoff_test_run :: proc() -> int {
		bad := 0
		dir := fmt.aprintf("%s\\newtpad-handofftest-%d", os.get_env("TEMP", context.temp_allocator), time.tick_now()._nsec % 1000000007)
		os.make_directory(dir)
		defer {os.remove(dir);delete(dir)}
		hf_letter = dir[0] &~ 32
		plat.g_drive_fake = hf_drive
		plat.drive_cache_reset()
		defer {plat.g_drive_fake = nil;plat.drive_cache_reset()}
		plat.shell_reveal_set_silent(true)
		plat.message_error_set_silent(true)
		defer plat.shell_reveal_set_silent(false)
		defer plat.message_error_set_silent(false)

		hf_call_part(&bad, dir)
		hf_program_part(&bad)
		hf_url_part(&bad)
		hf_link_part(&bad, dir)
		when HTML_VIEW {hf_html_part(&bad, dir)}
		hf_editor_part(&bad, dir)
		return bad
	}

	@(private = "file")
	hf_call_part :: proc(bad: ^int, dir: string) {
		fmt.println("-- 1. Explorer: the full path and the exact command line --")
		exe := plat.explorer_exe()
		want := fmt.tprintf("%s\\explorer.exe", os.get_env("SystemRoot", context.temp_allocator))
		exists, is_dir := plat.path_exists(exe)
		hf_chk(bad, strings.equal_fold(exe, want) && exists && !is_dir, fmt.tprintf("Explorer is %q (want %q, there %v)", exe, want, exists))

		p := `C:\Users\John Doe\a,b (1).txt`
		n := plat.shell_calls
		ok := plat.shell_reveal(p)
		target, args := plat.shell_last()
		hf_chk(bad, ok && plat.shell_calls == n + 1 && target == exe && args == fmt.tprintf("/select,\"%s\"", p), fmt.tprintf("shell_reveal starts %q with %q", target, args))
		n = plat.shell_calls
		ok = plat.shell_open_folder(dir)
		target, args = plat.shell_last()
		hf_chk(bad, ok && plat.shell_calls == n + 1 && target == exe && args == fmt.tprintf("\"%s\"", dir), fmt.tprintf("shell_open_folder starts %q with %q", target, args))

		// From any caller: a path that cannot stand between quotes.
		n = plat.shell_calls
		count := plat.shell_reveal_count
		took := make([dynamic]string, context.temp_allocator)
		if plat.shell_reveal("") {append(&took, "the empty path")}
		if plat.shell_reveal(`\\one.test\s\a.txt","\\two.test\s\b.txt`) {append(&took, "a quote mark")}
		for c in 0 ..< 0x80 {
			if c >= 0x20 && c != 0x7F {continue}
			raw := [?]u8{'C', ':', '\\', 'a', u8(c), 'b'}
			if plat.shell_reveal(string(raw[:])) {append(&took, fmt.tprintf("byte %d", c))}
		}
		hf_chk(bad, len(took) == 0 && plat.shell_calls == n && plat.shell_reveal_count == count, fmt.tprintf("shell_reveal refuses a quote mark, every control character and nothing at all (took %v; %d calls)", took[:], plat.shell_calls - n))
		n = plat.shell_calls
		raw := [?]u8{'C', ':', '\\', 'a', 0xFF, 'b'}
		hf_chk(bad, !plat.shell_reveal(string(raw[:])) && plat.shell_calls == n, fmt.tprintf("text that is not UTF-8 starts nothing (%d calls)", plat.shell_calls - n))
	}

	@(private = "file")
	hf_program_part :: proc(bad: ^int) {
		fmt.println("-- 2. a program is started by its full path --")
		// where.exe with nothing to find: no window, no output, code 1.
		none := []string{"/q", "newtpad-no-such-program"}
		full := fmt.tprintf("%s\\System32\\where.exe", os.get_env("SystemRoot", context.temp_allocator))
		code, ok := plat.process_run_wait(full, none, 20_000)
		hf_chk(bad, ok && code == 1, fmt.tprintf("control: %q runs (%v, code %d)", full, ok, code))
		code, ok = plat.process_run_wait("where.exe", none, 20_000)
		hf_chk(bad, !ok, fmt.tprintf("process_run_wait does not look up \"where.exe\" (%v, code %d)", ok, code))
		hf_chk(bad, !plat.process_spawn("where.exe", none), "process_spawn does not look up \"where.exe\"")
		armed := plat.exit_restart_arm("newtpad.exe")
		cmd := plat.exit_restart_command_for_test()
		plat.exit_restart_disarm()
		hf_chk(bad, !armed && cmd == "", fmt.tprintf("a restart is not armed for a bare name (%v, %q)", armed, cmd))
		armed = plat.exit_restart_arm(plat.exe_path())
		cmd = plat.exit_restart_command_for_test()
		plat.exit_restart_disarm()
		hf_chk(bad, armed && cmd == fmt.tprintf("\"%s\"", plat.exe_path()), fmt.tprintf("control: it is for this exe (%v, %q)", armed, cmd))
	}

	@(private = "file")
	hf_url_part :: proc(bad: ^int) {
		fmt.println("-- 3. the address that is handed over --")
		Row :: struct {
			url, want: string, // want "": refused
		}
		for r in ([]Row {
				{"https://example.com/a?b=c%20d#e", "https://example.com/a?b=c%20d#e"},
				{`https://example.com/a" --marker "b`, "https://example.com/a%22%20--marker%20%22b"},
				{`mailto:a@example.com" /marker "b`, "mailto:a@example.com%22%20/marker%20%22b"},
				{"https://de.wikipedia.org/wiki/Köln", "https://de.wikipedia.org/wiki/K%C3%B6ln"},
				{"https://München.de/ä", "https://xn--mnchen-3ya.de/%C3%A4"},
				{"https://пример.рф", "https://xn--e1afmkfd.xn--p1ai"},
				{"https://例え.jp:8080/", "https://xn--r8jz45g.jp:8080/"},
				// As written: Windows says strasse.de, a browser does not...
				{"https://straße.de/ä", "https://straße.de/%C3%A4"},
				{"https://βόλος.gr/", "https://βόλος.gr/"},
				{"https://a\u200cb.example/", "https://a\u200cb.example/"},
				{"https://a_b.münchen.de/", "https://a_b.münchen.de/"}, // ...and has no form for this one
				{`https://exa"mple.com/`, ""},
				{"https://straße＂.de/", ""},
				{"ms-msdt:/id x", ""},
			}) {
			n := plat.shell_calls
			ok := plat.shell_open_url(r.url)
			target, args := plat.shell_last()
			if r.want == "" {
				hf_chk(bad, !ok && plat.shell_calls == n, fmt.tprintf("%q is refused (%v, %d calls)", r.url, ok, plat.shell_calls - n))
				continue
			}
			hf_chk(bad, ok && plat.shell_calls == n + 1 && target == r.want && args == "", fmt.tprintf("%q goes as %q", r.url, target))
		}
	}

	HF_BAD_PATH :: "Could not open the link: its path has a character that a file name cannot have."
	HF_BAD_URL :: "Could not open the link: its web address has a character that a site name cannot have."

	// Follow `l` and say what came of it. The notice and the question queue are
	// cleared first.
	@(private = "file")
	hf_follow :: proc(a: ^App, d: ^Document, text: string, l: Link) -> (calls: int, asked: int, note: string) {
		notice_clear_for_test(a)
		question_drop_all(a)
		n := plat.shell_calls
		link_follow(a, nil, nil, d, text, l)
		calls, asked, note = plat.shell_calls - n, len(a.question.queue), strings.clone(a.notice, context.temp_allocator)
		question_drop_all(a)
		return
	}

	@(private = "file")
	notice_clear_for_test :: proc(a: ^App) {
		for i := 0; a.notice != "" && i < 16; i += 1 {notice_next(a)}
	}

	// Every link of a one-line preview, found the way a click finds it.
	@(private = "file")
	hf_preview_hit :: proc(h: ^Headless_Gpu, d: ^Document) -> (hit: Md_Link_Hit, ok: bool) {
		hits := md_preview_links(&h.gfx, &h.text, md_pdoc(d), 16, 1000, 700, 0.5)
		if len(hits) == 0 {return}
		return hits[0], true
	}

	@(private = "file")
	hf_tab :: proc(src, path: string) -> ^Document {
		d := new(Document)
		doc_from_content_into(d, transmute([]u8)strings.clone(src), path, .UTF8)
		d.md_mode = .Preview
		return d
	}

	@(private = "file")
	hf_link_part :: proc(bad: ^int, dir: string) {
		fmt.println("-- 4. a Markdown link, from its text to the call --")
		h: Headless_Gpu
		if !headless_gpu_init(&h, 1000, 700, "handofftest") {
			hf_chk(bad, false, "an offscreen device came up")
			return
		}
		defer headless_gpu_destroy(&h)
		a: App
		a.settings = settings_default()
		app_new_scratch(&a)
		defer app_destroy(&a)
		real := fmt.tprintf("%s\\real.txt", dir)
		plat.file_write_atomic(real, transmute([]u8)string("real\n"))
		defer plat.file_delete(real)
		// The zone answers land first, so an allowed server is not asked about.
		for host in ([]string{"files.intranet.test", "second.invalid"}) {
			_ = plat.trust_server_state(host)
			plat.trust_zone_wait(host, 2 * time.Second)
		}

		Row :: struct {
			label, target: string,
			shown:         string, // the path Explorer must be given; "" for none
			note:          string,
		}
		rows := []Row {
			{"a server path", `\\files.intranet.test\team\plan 1.pdf`, `\\files.intranet.test\team\plan 1.pdf`, ""},
			{"a mapped network drive", `N:\plan.pdf`, `N:\plan.pdf`, ""},
			{"the extended form of a server path", `\\?\UNC\files.intranet.test\team\plan.pdf`, `\\?\UNC\files.intranet.test\team\plan.pdf`, ""},
			{"smb://", `smb://files.intranet.test/team/plan.pdf`, `\\files.intranet.test\team\plan.pdf`, ""},
			{"a second path after a quote mark", `\\files.intranet.test\team\plan.txt","\\second.invalid\share\x`, "", HF_BAD_PATH},
			{"the same on a mapped network drive", `N:\plan.txt","\\second.invalid\share\x`, "", HF_BAD_PATH},
			{"the same through smb://", `smb://files.intranet.test/team/plan.txt","//second.invalid/share/x`, "", HF_BAD_PATH},
			{"the same on a drive that is not there", `Q:\plan.txt","\\second.invalid\share\x`, "", HF_BAD_PATH},
			{"a control character", "\\\\files.intranet.test\\team\\a\x01b.txt", "", HF_BAD_PATH},
			{"a wildcard", `\\files.intranet.test\team\*.txt`, "", HF_BAD_PATH},
			{"a question mark in a name", `./real.txt?x=1`, "", HF_BAD_PATH},
			{"a question mark after the extended prefix", `\\?\UNC\files.intranet.test\team\a?.txt`, "", HF_BAD_PATH},
			{"a web address with no valid host", `https://exa"mple.com/`, "", HF_BAD_URL},
		}
		for r in rows {
			d := hf_tab(fmt.tprintf("[a](%s)\n", r.target), fmt.tprintf("%s\\note.md", dir))
			defer {doc_close(d);free(d)}
			hit, ok := hf_preview_hit(&h, d)
			if !ok {
				hf_chk(bad, false, fmt.tprintf("%s: %q is a link that can be clicked", r.label, r.target))
				continue
			}
			calls, asked, note := hf_follow(&a, d, hit.text, hit.link)
			target, args := plat.shell_last()
			if r.shown != "" {
				hf_chk(bad, calls == 1 && asked == 0 && note == "" && target == plat.explorer_exe() && args == fmt.tprintf("/select,\"%s\"", r.shown), fmt.tprintf("%s: Explorer gets %q (calls %d, asked %d, notice %q)", r.label, args, calls, asked, note))
			} else {
				hf_chk(bad, calls == 0 && asked == 0 && note == r.note, fmt.tprintf("%s: refused with a notice (calls %d, asked %d, notice %q)", r.label, calls, asked, note))
			}
		}

		// The question names the server of the text that is handed over: ask, open,
		// and compare the two.
		{
			ln := `\\second.invalid\share\x.pdf`
			d := a.docs[a.active]
			question_drop_all(&a)
			n := plat.shell_calls
			link_follow(&a, nil, nil, d, ln, Link{len = len(ln), kind = .Path, target_len = len(ln)})
			host := strings.clone(net_link_host(&a), context.temp_allocator)
			asked := len(a.question.queue) == 1 && plat.shell_calls == n
			if asked {
				q := a.question.queue[0]
				question_drop_all(&a)
				question_run(&a, &q, .Primary, nil)
			}
			_, args := plat.shell_last()
			hf_chk(bad, asked && host == "second.invalid" && plat.shell_calls == n + 1 && args == fmt.tprintf("/select,\"%s\"", ln), fmt.tprintf("a server that is not allowed: asked about %q, then Explorer gets %q", host, args))
			question_drop_all(&a)
		}
		// THE ANSWER hands over the path that was judged, never the link's own text:
		// here the two differ. First smb://, then a relative link in a note on a share.
		for c in ([][3]string{{`smb://second.invalid/share/x.pdf`, `C:\note.md`, `\\second.invalid\share\x.pdf`}, {`./sub/x.pdf`, `\\second.invalid\share\note.md`, `\\second.invalid\share\sub/x.pdf`}}) {
			d := a.docs[a.active]
			path := d.path
			d.path = c[1]
			question_drop_all(&a)
			n := plat.shell_calls
			link_follow(&a, nil, nil, d, c[0], Link{len = len(c[0]), kind = .Path, target_len = len(c[0])})
			asked := len(a.question.queue) == 1 && plat.shell_calls == n
			if asked {
				q := a.question.queue[0]
				question_drop_all(&a)
				question_run(&a, &q, .Primary, nil)
			}
			_, args := plat.shell_last()
			hf_chk(bad, asked && plat.shell_calls == n + 1 && args == fmt.tprintf("/select,\"%s\"", c[2]), fmt.tprintf("%s in %s: after Open, Explorer gets %q", c[0], c[1], args))
			question_drop_all(&a)
			d.path = path
		}
		// The same refused link, five clicks: one notice.
		{
			d := a.docs[a.active]
			notice_clear_for_test(&a)
			bad_link := `\\files.intranet.test\team\a?.txt`
			for _ in 0 ..< 5 {link_follow(&a, nil, nil, d, bad_link, Link{len = len(bad_link), kind = .Path, target_len = len(bad_link)})}
			hf_chk(bad, a.notice == HF_BAD_PATH && len(a.notice_wait) == 0, fmt.tprintf("five clicks on one refused link: %q, and %d more behind it", a.notice, len(a.notice_wait)))
			link_follow(&a, nil, nil, d, "https://exa\"mple.com/", Link{len = 21, kind = .URL, target_len = 21})
			hf_chk(bad, a.notice == HF_BAD_PATH && len(a.notice_wait) == 1 && a.notice_wait[0].text == HF_BAD_URL, fmt.tprintf("another link's reason still waits behind it (%d)", len(a.notice_wait)))
			notice_clear_for_test(&a)
		}

		// `\\?\` in a link to a local file still opens it in a tab.
		{
			target := fmt.tprintf(`\\?\%s`, real)
			d := hf_tab(fmt.tprintf("[a](%s)\n", target), fmt.tprintf("%s\\note.md", dir))
			defer {doc_close(d);free(d)}
			hit, ok := hf_preview_hit(&h, d)
			t: Link_Target
			rok := false
			if ok {t, rok = link_resolve(d, hit.text, hit.link)}
			hf_chk(bad, ok && rok && t.path == target && link_refusal(d, hit.text, hit.link) == "", fmt.tprintf("a link with the extended prefix resolves (%q)", t.path))
		}
		// A wikilink and a picture take the same rule: no such file, and no read.
		{
			d := hf_tab("x\n", fmt.tprintf("%s\\note.md", dir))
			defer {doc_close(d);free(d)}
			good := md_wiki_hit(d, "real.txt", {}, 0)
			hit := md_wiki_hit(d, `real.txt","x.txt`, {}, 0)
			hf_chk(bad, good.text == real && good.missing == "" && hit.missing == `real.txt","x.txt` && hit.text == "", fmt.tprintf("a wikilink with a quote mark names no file (%q; control %q)", hit.missing, good.text))
			abs, aok := link_target_path(d, `a?.png`)
			hf_chk(bad, !aok && abs == "", fmt.tprintf("a picture whose name has a question mark has no path (%q)", abs))
		}
	}

	when HTML_VIEW {
		@(private = "file")
		hf_html_part :: proc(bad: ^int, dir: string) {
			fmt.println("-- 4. an HTML link: %22 is a quote mark --")
			h: Headless_Gpu
			if !headless_gpu_init(&h, 1000, 700, "handofftest") {
				hf_chk(bad, false, "an offscreen device came up")
				return
			}
			defer headless_gpu_destroy(&h)
			a: App
			a.settings = settings_default()
			app_new_scratch(&a)
			defer app_destroy(&a)
			Row :: struct {
				href, shown, note: string,
			}
			for r in ([]Row {
					{"N:/team/plan%201.pdf", `N:\team\plan 1.pdf`, ""},
					{"N:/team/plan.txt%22,%22%5C%5Csecond.invalid%5Cshare%5Cx", "", HF_BAD_PATH},
					{"N:/team/a%3Fb.txt", "", HF_BAD_PATH},
				}) {
				d := hf_tab(fmt.tprintf("<p><a href=\"%s\">a</a></p>", r.href), fmt.tprintf("%s\\page.html", dir))
				defer {doc_close(d);free(d)}
				html_view_build_sync(d)
				hit, ok := hf_preview_hit(&h, d)
				if !ok {
					hf_chk(bad, false, fmt.tprintf("%q is a link that can be clicked", r.href))
					continue
				}
				calls, asked, note := hf_follow(&a, d, hit.text, hit.link)
				_, args := plat.shell_last()
				if r.shown != "" {
					hf_chk(bad, calls == 1 && asked == 0 && args == fmt.tprintf("/select,\"%s\"", r.shown), fmt.tprintf("%q: Explorer gets %q (calls %d, asked %d)", r.href, args, calls, asked))
				} else {
					hf_chk(bad, calls == 0 && asked == 0 && note == r.note, fmt.tprintf("%q (%q): refused with a notice (calls %d, asked %d, notice %q)", r.href, hit.text, calls, asked, note))
				}
			}
		}
	}

	@(private = "file")
	hf_editor_part :: proc(bad: ^int, dir: string) {
		fmt.println("-- 4. an editor link --")
		a: App
		a.settings = settings_default()
		app_new_scratch(&a)
		defer app_destroy(&a)
		tt: plat.Text
		plat.text_load_faces(&tt)
		Row :: struct {
			src, target, args: string,
		}
		for r in ([]Row {
				// A log with color codes: the path ends before the ESC.
				{"see \\\\files.intranet.test\\team\\a.pdf\x1b[0m now\n", plat.explorer_exe(), `/select,"\\files.intranet.test\team\a.pdf"`},
				{"see https://example.com/x\x1b[0m\n", "https://example.com/x", ""},
				{"see https://straße.de/x now\n", "https://straße.de/x", ""},
			}) {
			d := hf_tab(r.src, fmt.tprintf("%s\\note.txt", dir))
			defer {doc_close(d);free(d)}
			d.md_mode = .Off
			d.view_cols, d.view_rows = 200, 10
			hits := links_layout(d, &tt, 10)
			if len(hits) != 1 {
				hf_chk(bad, false, fmt.tprintf("%q has one link (%d)", r.src, len(hits)))
				continue
			}
			calls, asked, note := hf_follow(&a, d, hits[0].text, hits[0].link)
			target, args := plat.shell_last()
			hf_chk(bad, calls == 1 && asked == 0 && note == "" && target == r.target && args == r.args, fmt.tprintf("%q: %q %q (calls %d, asked %d, notice %q)", r.src, target, args, calls, asked, note))
		}
	}
}
