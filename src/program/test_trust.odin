// Layer: program -- `trusttest`, the trusted servers mode (HANDOFF §6ey; design
// docs/superpowers/specs/2026-12-13-trusted-servers.md).
//
// NOTHING HERE TOUCHES THE NETWORK. The zone of every name is test_zone_fake's
// (set by test_mode_dispatch; mode_zone_guard fails the mode if Windows was asked),
// a drive letter's answer is tt_drive's, a picture on a share is tt_share's bytes,
// and Explorer is silenced. Server names end in `.test` or `.invalid`, which
// cannot resolve anyway.
//
// It covers: the producer row by row (every §6eu spelling refused for a server
// that is not allowed; allowed for an intranet / trusted / safe-listed server;
// device paths always refused); the list's normal form and its settings round
// trip; the image door through md_img_request to the NETWORK worker, counted;
// the zone's first answer arriving after the picture was asked; a server removed
// from the list taking its pictures; link decoration by shape with no stat; the
// link question's continuation (Open, Always, a changed tab); the down cache and
// the watchdog; and a slow share that must not delay a local picture.
//
// The dispatch arm is in test_modes.odin (modeguardtest and the sweep read it there).
package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:time"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	tt_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	// N: is a network drive on an intranet server, M: one on a server that is not
	// allowed, C: a fixed disk. Every other letter is "no such drive".
	@(private = "file")
	tt_drive :: proc(letter: u8) -> (kind: u32, target: string) {
		switch letter {
		case 'N':
			return plat.DRIVE_REMOTE, `\Device\LanmanRedirector\;N:00000000000abcde\files.intranet.test\share`
		case 'M':
			return plat.DRIVE_REMOTE, `\Device\LanmanRedirector\;M:00000000000abcde\evil.invalid\share`
		case 'C':
			return plat.DRIVE_FIXED, ""
		}
		return 1, "" // DRIVE_NO_ROOT_DIR
	}

	@(private = "file")
	TT_PNG := #load("../../tools/obsidian-ref/fixtures/img-small.png", []u8)

	// How long a read on `slow.intranet.test` takes: a share that has gone away.
	@(private = "file")
	TT_SLOW :: 1500 * time.Millisecond

	// The fake share: a PNG for any file on a `.test` or `.invalid` server; `slow.`
	// sleeps first. A name with `absent` in it is a missing FILE on a live server
	// (ERROR_FILE_NOT_FOUND); a `dead.` server, or any other, is not there at all
	// (ERROR_BAD_NETPATH). Runs on the network worker.
	@(private = "file")
	tt_share :: proc(path: string) -> (data: []u8, ok: bool, err: u32) {
		buf: [plat.SERVER_BUF]u8
		host, _ := plat.path_net_server(path, buf[:])
		if strings.has_prefix(host, "slow.") {time.sleep(TT_SLOW)}
		absent := strings.contains(path, "absent")
		live := (strings.has_suffix(host, ".test") || strings.has_suffix(host, ".invalid")) && !strings.has_prefix(host, "dead.")
		switch {
		case !live:
			err = 53 // ERROR_BAD_NETPATH
		case absent:
			err = 2 // ERROR_FILE_NOT_FOUND
		case:
			data = make([]u8, len(TT_PNG))
			copy(data, TT_PNG)
			ok = true
		}
		return
	}

	// Merge zone answers until `host` has one (or 2 s). Pictures waiting on it are
	// dropped so they ask again, as trust_frame does.
	@(private = "file")
	tt_zone_settle :: proc(host: string) -> bool {
		t0 := time.tick_now()
		for plat.trust_zone_of(host) < 0 {
			if plat.trust_zone_merge() {md_images_trust_changed()}
			if time.tick_since(t0) > 2 * time.Second {return false}
			time.sleep(1 * time.Millisecond)
		}
		md_images_trust_changed()
		return true
	}

	@(private = "file")
	tt_settle :: proc(gfx: ^plat.Gfx, limit: time.Duration = 5 * time.Second) -> bool {
		t0 := time.tick_now()
		for md_images_pending() {
			md_images_merge(gfx)
			if time.tick_since(t0) > limit {return false}
			time.sleep(2 * time.Millisecond)
		}
		md_images_merge(gfx)
		return true
	}

	trust_test_run :: proc() -> int {
		bad := 0
		if os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator) == "" {
			fmt.println("  FAIL trusttest writes settings.txt: set NEWTPAD_SESSION_DIR to a temp folder first")
			return 1
		}
		plat.g_drive_fake = tt_drive
		plat.drive_cache_reset()
		defer {plat.g_drive_fake = nil;plat.drive_cache_reset()}
		md_img_net_fake = tt_share
		defer md_img_net_fake = nil
		plat.trust_zone_reset()
		plat.trust_safe_set(nil)
		md_net_down_reset()

		// THE OWNER'S RULE (2026-12-13, §6ey): a picture loads with no click only on
		// a mapped network drive or a server on the safe list. The zone is never asked
		// for a picture; it only skips the question on a Ctrl+click.
		fmt.println("-- pictures never ask the zone; links do --")
		{
			p := `\\files.intranet.test\share\x.png`
			n0 := plat.trust_zone_count()
			first := plat.path_auto_read(p)
			tt_chk(&bad, first == .Refused && !plat.path_auto_readable(p), fmt.tprintf("a picture on an intranet server, not on the list: %v", first))
			tt_chk(&bad, plat.trust_zone_count() == n0 && plat.trust_zone_of("files.intranet.test") == -2, "...and its zone was never asked")
			for h in ([]string{"files.intranet.test", "evil.invalid", "host.trusted.test", "10.1.2.3", "localhost"}) {
				_ = plat.trust_server_state(h) // the link side asks
				tt_chk(&bad, tt_zone_settle(h), fmt.tprintf("the zone answer for %s lands (a link asked)", h))
			}
			tt_chk(&bad, plat.trust_server_state("files.intranet.test") == .Allowed && plat.trust_server_state("host.trusted.test") == .Allowed && plat.trust_server_state("evil.invalid") == .Refused, "for a link: intranet and trusted are allowed, Internet is not")
			tt_chk(&bad, plat.path_auto_read(p) == .Refused, "with the zone answer in, the picture is still refused")
		}

		fmt.println("-- the producer, row by row --")
		Row :: struct {
			p:    string,
			want: plat.Auto_Read,
		}
		rows_plain := []Row {
			// A server that is not allowed: every §6eu spelling is refused.
			{`\\evil.invalid\share\x.png`, .Refused},
			{`//evil.invalid/share/x.png`, .Refused},
			{`\/evil.invalid/share/x.png`, .Refused},
			{`\\?\UNC\evil.invalid\share\x.png`, .Refused},
			{`//?/UNC/evil.invalid/share/x.png`, .Refused},
			{`\\EVIL.Invalid\share\x.png`, .Refused},
			{`\\evil.invalid@SSL\share\x.png`, .Refused},
			{`\\evil.invalid@SSL@443\share\x.png`, .Refused},
			{`\\10.1.2.3\share\x.png`, .Refused},
			{`\\0x0a010203\share\x.png`, .Refused}, // the same server, another spelling
			{`\\localhost\c$\x.png`, .Refused},
			// A server the zone allows (intranet, trusted) is NOT enough for a picture.
			{`\\files.intranet.test\share\x.png`, .Refused},
			{`\\FILES.Intranet.TEST\share\x.png`, .Refused},
			{`//files.intranet.test/share/x.png`, .Refused},
			{`\\?\UNC\files.intranet.test\share\x.png`, .Refused},
			{`\\files.intranet.test@SSL\share\x.png`, .Refused},
			{`\\host.trusted.test\share\x.png`, .Refused},
			// A mapped network drive is: the user mapped it, whatever its server.
			{`N:\x.png`, .Network},
			{`n:/dir/x.png`, .Network},
			{`M:\x.png`, .Network},
			{`\\?\N:\x.png`, .Network},
			// Device paths and shapes that are never a server's file, allowed or not.
			{`\\.\pipe\files.intranet.test`, .Refused},
			{`\\?\GLOBALROOT\Device\Mup\files.intranet.test\share\x.png`, .Refused},
			{`\\files.intranet.test\pipe\x`, .Refused},
			{`\\files.intranet.test\IPC$\x`, .Refused},
			{`\\files.intranet.test\mailslot\x`, .Refused},
			{`\\files.intranet.test\share:stream\x.png`, .Refused},
			{`\\files.intranet.test\`, .Refused},
			{`\\files.intranet.test`, .Refused},
			{`\\files.intranet.test\share\COM1`, .Refused},
			{`\\files..intranet.test\share\x.png`, .Refused},
			{`\\.files.intranet.test\share\x.png`, .Refused},
			{`\\fi%6Ces.intranet.test\share\x.png`, .Refused},
			{`\\999.1.1.1\share\x.png`, .Refused},
			{`Q:\x.png`, .Refused}, // no such drive: not judged local (as before)
		}
		for r in rows_plain {
			got := plat.path_auto_read(r.p)
			tt_chk(&bad, got == r.want, fmt.tprintf("path_auto_read(%q) = %v (want %v)", r.p, got, r.want))
		}

		// §6ey review, attack 1: a `.` or `..` component lets a path walk out of an
		// allowed server's share onto ANOTHER server after the check
		// (`\\anything\share\..\..\attacker.example\s\x.txt` canonicalizes to
		// `\\attacker.example\s\x.txt`). Every spelling names NO server: refused.
		fmt.println("-- a `.` or `..` component on a network path is refused, and names no server --")
		{
			plat.trust_safe_set({"anything", "files.intranet.test"})
			dots := []string {
				`\\anything\share\..\..\attacker.example\s\x.txt`,
				`\\files.intranet.test\share\..\..\attacker.example\s\x.png`,
				`//anything/share/../../attacker.example/s/x.png`,
				`\\?\UNC\anything\..\attacker.example\s\x`,
				`\\?\UNC\anything\share\..\..\attacker.example\s\x`,
				`\\anything\share\.\x.png`,
				`\\anything\share\...\x.png`,
				`\\anything\share\. .\x.png`,
				`\\anything\share\dir\..`,
				`\\anything\..\x.png`,
				`N:\..\..\attacker.example\s\x.png`,
				`N:\dir\..\x.png`,
				`n:/a/./x.png`,
			}
			for p in dots {
				hb: [plat.SERVER_BUF]u8
				h, net := plat.path_net_server(p, hb[:])
				got := plat.path_auto_read(p)
				tt_chk(&bad, !net && got == .Refused, fmt.tprintf("%q: no server (%v %q), %v", p, net, h, got))
			}
			// `smb://` becomes UNC in link_target_path: the same rule.
			d: Document
			abs, aok := link_target_path(&d, "smb://anything/share/../../attacker.example/s/x.txt")
			hb: [plat.SERVER_BUF]u8
			_, snet := plat.path_net_server(abs, hb[:])
			tt_chk(&bad, aok && !snet && plat.path_auto_read(abs) == .Refused, fmt.tprintf("smb:// with `..` -> %q: no server, refused", abs))
			// Names with dots that are not a whole component stay allowed.
			for p in ([]string{`\\anything\share\a.b\x..png`, `\\anything\share\.hidden\x.png`}) {
				tt_chk(&bad, plat.path_auto_read(p) == .Network, fmt.tprintf("%q is still allowed (%v)", p, plat.path_auto_read(p)))
			}
			plat.trust_safe_set(nil)
		}

		fmt.println("-- the safe list allows a server in every spelling, never a device path --")
		plat.trust_safe_set({"evil.invalid", "10.1.2.3", ".", "?", "globalroot", "pipe"})
		rows_list := []Row {
			{`\\evil.invalid\share\x.png`, .Network},
			{`\\EVIL.INVALID\share\x.png`, .Network},
			{`//evil.invalid/share/x.png`, .Network},
			{`\\?\UNC\evil.invalid\share\x.png`, .Network},
			{`\\evil.invalid@SSL\share\x.png`, .Network},
			{`M:\x.png`, .Network},
			{`\\10.1.2.3\share\x.png`, .Network},
			{`\\0x0a010203\share\x.png`, .Network},
			{`\\10.66051\share\x.png`, .Network},
			{`\\.\pipe\x`, .Refused},
			{`\\?\GLOBALROOT\Device\x.png`, .Refused},
			{`\\?\pipe\x`, .Refused},
			{`\\pipe\share\x.png`, .Network}, // a SERVER named pipe: a name like any other
			{`\\evil.invalid\IPC$\x`, .Refused},
			{`\\evil.invalid\share\CON`, .Refused},
		}
		for r in rows_list {
			got := plat.path_auto_read(r.p)
			tt_chk(&bad, got == r.want, fmt.tprintf("with the list: path_auto_read(%q) = %v (want %v)", r.p, got, r.want))
		}
		plat.trust_safe_set(nil)
		tt_chk(&bad, plat.path_auto_read(`\\evil.invalid\share\x.png`) == .Refused, "the list emptied: refused again")

		fmt.println("-- the list's normal form and its settings round trip --")
		{
			n := trusted_normalize(" FILES.Intranet.Test, files.intranet.test,bad host,10.1.2.3,,0x0a010203,münchen.example,a..b,\\\\x,evil.invalid@SSL")
			want := "files.intranet.test,10.1.2.3,xn--mnchen-3ya.example,evil.invalid"
			tt_chk(&bad, n == want, fmt.tprintf("trusted_normalize -> %q (want %q)", n, want))
			many := make([dynamic]string, context.temp_allocator)
			for i in 0 ..< 20 {append(&many, fmt.tprintf("h%d.test", i))}
			capped := trusted_list(trusted_normalize(strings.join(many[:], ",", context.temp_allocator)))
			tt_chk(&bad, len(capped) == TRUSTED_SERVERS_MAX, fmt.tprintf("at most %d servers (%d)", TRUSTED_SERVERS_MAX, len(capped)))
			s := settings_default()
			s.trusted_servers = n
			tt_chk(&bad, settings_save(s), "settings_save")
			back := settings_load()
			tt_chk(&bad, back.trusted_servers == want, fmt.tprintf("settings.txt round trip -> %q", back.trusted_servers))
			s.trusted_servers = ""
			settings_save(s)
		}

		// Pictures. The local worker opens nothing outside this folder.
		W, H :: 900, 600
		h: Headless_Gpu
		if !headless_gpu_init(&h, W, H, "trusttest") {return bad + 1}
		defer headless_gpu_destroy(&h)
		dir := fmt.tprintf("%s\\newtpad-trusttest-%d", os.get_env("TEMP", context.temp_allocator), time.tick_now()._nsec % 1000000007)
		os.make_directory(dir)
		local_png := fmt.tprintf("%s\\ok.png", dir)
		_ = os.write_entire_file(local_png, TT_PNG)
		defer {os.remove(local_png);os.remove(dir)}
		md_img_test_root = strings.concatenate({dir, "\\"})
		defer {delete(md_img_test_root);md_img_test_root = ""}

		a: App
		a.settings = settings_default()
		app_new_scratch(&a)
		defer app_destroy(&a)
		plat.shell_reveal_set_silent(true)
		defer plat.shell_reveal_set_silent(false)

		note := new(Document)
		note^ = doc_from_content(transmute([]u8)strings.clone("x\n"), fmt.tprintf("%s\\note.md", dir), .UTF8)
		defer {doc_close(note);free(note)}

		fmt.println("-- the image door: an intranet server is not enough; the list or a mapped drive is --")
		{
			reads0 := sync.atomic_load(&md_img_test_net_reads)
			foreign0 := sync.atomic_load(&md_img_test_foreign)
			ok_p := `\\files.intranet.test\share\a.png`
			no_p := `\\evil.invalid\share\b.png`
			dev_p := `\\.\pipe\files.intranet.test`
			drv_p := `N:\pics\a.png`
			e1 := md_img_request(note, ok_p)
			e2 := md_img_request(note, no_p)
			e3 := md_img_request(note, dev_p)
			e4 := md_img_request(note, drv_p)
			tt_chk(&bad, e1.state == .Missing && e2.state == .Missing && e3.state == .Missing, fmt.tprintf("an intranet server not on the list, an Internet server and a device: Missing at once (%v %v %v)", e1.state, e2.state, e3.state))
			tt_chk(&bad, e4.state == .Pending && e4.net, fmt.tprintf("a mapped network drive's picture is queued on the network worker (%v)", e4.state))
			tt_chk(&bad, tt_settle(&h.gfx), "the read lands")
			got := md_img_peek(drv_p)
			reads := sync.atomic_load(&md_img_test_net_reads) - reads0
			tt_chk(&bad, got != nil && got.state == .Ready && got.tex.srv != nil, fmt.tprintf("the mapped drive's picture is a texture (%v)", got.state if got != nil else Md_Img_State.Missing))
			tt_chk(&bad, reads == 1, fmt.tprintf("exactly one network read, for the mapped drive (%d)", reads))
			tt_chk(&bad, sync.atomic_load(&md_img_test_foreign) == foreign0, "the local worker was handed no network path")

			// The same intranet server: its LINK opens with no question...
			d := a.docs[a.active]
			ln := `\\files.intranet.test\share\notes.txt`
			l := Link{len = len(ln), kind = .Path, target_len = len(ln)}
			plat.shell_reveal_count = 0
			link_follow(&a, nil, nil, d, ln, l)
			tt_chk(&bad, plat.shell_reveal_count == 1 && len(a.question.queue) == 0, fmt.tprintf("its link opens with no question (reveals %d, asked %d)", plat.shell_reveal_count, len(a.question.queue)))
			// ...and after "Always open from files.intranet.test" its pictures load.
			link_net_ask(&a, d, ln, l, "files.intranet.test")
			if len(a.question.queue) == 1 {
				q := a.question.queue[0]
				question_drop_all(&a)
				question_run(&a, &q, .Other, nil)
				trust_frame(&a, nil)
			}
			tt_chk(&bad, a.settings.trusted_servers == "files.intranet.test", fmt.tprintf("Always put it on the list (%q)", a.settings.trusted_servers))
			e := md_img_request(note, ok_p)
			tt_settle(&h.gfx)
			e = md_img_peek(ok_p)
			tt_chk(&bad, e != nil && e.state == .Ready, fmt.tprintf("now its picture loads (%v)", e.state if e != nil else Md_Img_State.Missing))
			trusted_remove(&a, 0)
			trust_frame(&a, nil)
			tt_chk(&bad, md_img_peek(ok_p) == nil && a.settings.trusted_servers == "", "removed from the list: the picture is dropped")
		}

		fmt.println("-- a picture never asks the zone --")
		{
			p := `\\pics.intranet.test\share\c.png`
			e := md_img_request(note, p)
			tt_chk(&bad, e.state == .Missing && !md_images_pending(), fmt.tprintf("an intranet server never seen before: Missing, nothing queued (%v)", e.state))
			tt_chk(&bad, plat.trust_zone_of("pics.intranet.test") == -2, "...and no zone question was asked for it")
		}

		fmt.println("-- the list adds a server, and removing it takes its pictures --")
		{
			p := `\\evil.invalid\share\b.png`
			_, full := trusted_add(&a, "evil.invalid")
			trust_frame(&a, nil)
			tt_chk(&bad, !full && a.settings.trusted_servers == "evil.invalid", fmt.tprintf("trusted_add -> %q", a.settings.trusted_servers))
			saved := settings_load()
			tt_chk(&bad, saved.trusted_servers == "evil.invalid", fmt.tprintf("...and it is in settings.txt (%q)", saved.trusted_servers))
			tt_chk(&bad, md_img_peek(p) == nil, "the Missing picture was dropped when the list changed")
			e := md_img_request(note, p)
			tt_settle(&h.gfx)
			e = md_img_peek(p)
			tt_chk(&bad, e != nil && e.state == .Ready, fmt.tprintf("now it loads (%v)", e.state if e != nil else Md_Img_State.Missing))
			reads0 := sync.atomic_load(&md_img_test_net_reads)
			trusted_remove(&a, 0)
			trust_frame(&a, nil)
			tt_chk(&bad, a.settings.trusted_servers == "" && settings_load().trusted_servers == "", "trusted_remove empties the list and settings.txt")
			tt_chk(&bad, md_img_peek(p) == nil, "the loaded picture is dropped")
			e = md_img_request(note, p)
			tt_settle(&h.gfx)
			tt_chk(&bad, e.state == .Missing && sync.atomic_load(&md_img_test_net_reads) == reads0, fmt.tprintf("asked again it is Missing, with no read (%v)", e.state))
		}

		fmt.println("-- links: decorated by shape, never stat'd --")
		{
			Lcase :: struct {
				s:   string,
				ok:  bool,
				net: bool,
			}
			for c in ([]Lcase{{`\\files.intranet.test\share\notes.txt`, true, true}, {`\\evil.invalid\share\notes.txt`, true, true}, {`N:\notes.txt`, true, true}, {`M:\notes.txt`, true, true}, {`\\.\pipe\x`, false, false}}) {
				link_stat_count = 0
				t, ok := link_resolve(note, c.s, Link{len = len(c.s), kind = .Path, target_len = len(c.s)})
				tt_chk(&bad, ok == c.ok && t.net == c.net && link_stat_count == 0, fmt.tprintf("link_resolve(%q): ok %v net %v, %d stats", c.s, ok, t.net, link_stat_count))
			}
		}

		fmt.println("-- the link question: Open, Always, a changed tab --")
		{
			plat.shell_reveal_count = 0
			d := a.docs[a.active]
			ln := `\\files.intranet.test\share\notes.txt`
			l := Link{len = len(ln), kind = .Path, target_len = len(ln)}
			link_follow(&a, nil, nil, d, ln, l)
			tt_chk(&bad, plat.shell_reveal_count == 1 && len(a.question.queue) == 0, fmt.tprintf("an allowed server is revealed with no question (reveals %d, asked %d)", plat.shell_reveal_count, len(a.question.queue)))

			ev := `\\evil.invalid\share\notes.txt`
			le := Link{len = len(ev), kind = .Path, target_len = len(ev)}
			plat.shell_reveal_count = 0
			link_follow(&a, nil, nil, d, ev, le)
			asked := len(a.question.queue) == 1 && a.question.queue[0].kind == .Open_Network
			tt_chk(&bad, asked && plat.shell_reveal_count == 0, fmt.tprintf("a server that is not allowed asks first (asked %v, reveals %d)", asked, plat.shell_reveal_count))
			if asked {
				v := question_view(&a, &a.question.queue[0])
				tt_chk(&bad, v.title == "Open a link to evil.invalid?" && v.labels[1] == "Always open from evil.invalid" && v.focus == 2 && v.destructive[0] && v.destructive[1], fmt.tprintf("the question names the server; Cancel has focus (%q, %q, focus %d)", v.title, v.labels[1], v.focus))
				tt_chk(&bad, v.plain, "every button is drawn plain: no filled Open beside the focused Cancel (owner Q06)")
				tt_chk(&bad, v.body == "To open the link, Windows sends your sign-in to evil.invalid. If you select Always open, pictures from it also show with no question. Open it only if you trust this computer.", fmt.tprintf("the body says Always also shows its pictures (%q)", v.body))
				link_follow(&a, nil, nil, d, ev, le)
				tt_chk(&bad, len(a.question.queue) == 1, "a second click while it is open asks nothing more")
				q := a.question.queue[0]
				question_drop_all(&a)
				question_run(&a, &q, .Primary, nil)
				tt_chk(&bad, plat.shell_reveal_count == 1 && a.settings.trusted_servers == "", fmt.tprintf("Open: revealed once, the list unchanged (reveals %d, %q)", plat.shell_reveal_count, a.settings.trusted_servers))
			}
			link_follow(&a, nil, nil, d, ev, le)
			if len(a.question.queue) == 1 {
				q := a.question.queue[0]
				question_drop_all(&a)
				d.revision += 1
				plat.shell_reveal_count = 0
				question_run(&a, &q, .Other, nil)
				tt_chk(&bad, plat.shell_reveal_count == 0 && a.settings.trusted_servers == "", "the tab changed meanwhile: nothing opens, nothing is added")
				d.revision -= 1
				question_run(&a, &q, .Other, nil)
				trust_frame(&a, nil)
				tt_chk(&bad, plat.shell_reveal_count == 1 && a.settings.trusted_servers == "evil.invalid" && settings_load().trusted_servers == "evil.invalid", fmt.tprintf("Always: revealed, and the server is on the list and in settings.txt (%q)", a.settings.trusted_servers))
				plat.shell_reveal_count = 0
				link_follow(&a, nil, nil, d, ev, le)
				tt_chk(&bad, plat.shell_reveal_count == 1 && len(a.question.queue) == 0, "the next click opens with no question")
			} else {
				tt_chk(&bad, false, "the question was asked a second time")
			}
			// §6ey review, attack 1, through the click: an allowed server's path that
			// `..`-walks to another server reveals nothing and asks nothing.
			for walk in ([]string{`\\files.intranet.test\share\..\..\attacker.example\s\x.txt`, `\\evil.invalid\share\..\..\attacker.example\s\x.txt`, "smb://files.intranet.test/share/../../attacker.example/s/x.txt"}) {
				plat.shell_reveal_count = 0
				link_follow(&a, nil, nil, d, walk, Link{len = len(walk), kind = .Path, target_len = len(walk)})
				tt_chk(&bad, plat.shell_reveal_count == 0 && len(a.question.queue) == 0, fmt.tprintf("%q: no reveal, no question (reveals %d, asked %d)", walk, plat.shell_reveal_count, len(a.question.queue)))
				question_drop_all(&a)
			}
			trusted_remove(&a, 0)
			trust_frame(&a, nil)
			dl := `\\.\pipe\x`
			plat.shell_reveal_count = 0
			link_follow(&a, nil, nil, d, dl, Link{len = len(dl), kind = .Path, target_len = len(dl)})
			tt_chk(&bad, plat.shell_reveal_count == 0 && len(a.question.queue) == 0, "a device path is never handed to the shell, and asks nothing")
			question_drop_all(&a)
		}

		fmt.println("-- a slow share never delays a local picture; the watchdog marks it down --")
		{
			trusted_add(&a, "slow.intranet.test")
			trust_frame(&a, nil)
			saved := g_md_net_job_timeout
			g_md_net_job_timeout = 300 * time.Millisecond
			defer g_md_net_job_timeout = saved
			reads0 := sync.atomic_load(&md_img_test_net_reads)
			slow1 := md_img_request(note, `\\slow.intranet.test\share\one.png`)
			slow2 := md_img_request(note, `\\slow.intranet.test\share\two.png`)
			t0 := time.tick_now()
			loc := md_img_request(note, local_png)
			for {
				md_images_merge(&h.gfx)
				if e := md_img_peek(local_png); e != nil && e.state != .Pending {break}
				if time.tick_since(t0) > 3 * time.Second {break}
				time.sleep(1 * time.Millisecond)
			}
			took := time.tick_since(t0)
			loc = md_img_peek(local_png)
			tt_chk(&bad, loc != nil && loc.state == .Ready && took < 500 * time.Millisecond, fmt.tprintf("the local picture loads while the share sleeps (%v in %v; the share takes %v)", loc.state if loc != nil else Md_Img_State.Missing, took, TT_SLOW))
			_ = slow1
			_ = slow2
			// The watchdog, once per frame (trust_frame), sees the job past its limit.
			for time.tick_since(t0) < 600 * time.Millisecond {
				trust_frame(&a, nil)
				time.sleep(5 * time.Millisecond)
			}
			tt_chk(&bad, md_net_is_down("slow.intranet.test"), "past the limit, the server is marked down")
			three := md_img_request(note, `\\slow.intranet.test\share\three.png`)
			tt_chk(&bad, three.state == .Missing, fmt.tprintf("a new picture on it is Missing at once (%v)", three.state))
			tt_settle(&h.gfx)
			r := sync.atomic_load(&md_img_test_net_reads) - reads0
			tt_chk(&bad, r == 1, fmt.tprintf("the queued second picture ended with no read (%d network reads, want 1)", r))
		}

		// §6ey review, attack 3: a typo is a missing FILE, not a missing server. Only a
		// network error marks the server down.
		fmt.println("-- a missing file keeps its server; a server that is not there goes down --")
		{
			md_net_down_reset()
			trusted_add(&a, "files.intranet.test")
			trusted_add(&a, "dead.intranet.test")
			trust_frame(&a, nil)
			typo := md_img_request(note, `\\files.intranet.test\share\absent-typo.png`)
			real := md_img_request(note, `\\files.intranet.test\share\real.png`)
			_, _ = typo, real
			tt_settle(&h.gfx)
			t := md_img_peek(`\\files.intranet.test\share\absent-typo.png`)
			r := md_img_peek(`\\files.intranet.test\share\real.png`)
			tt_chk(&bad, t != nil && t.state == .Missing, fmt.tprintf("the typo is Missing (%v)", t.state if t != nil else Md_Img_State.Pending))
			tt_chk(&bad, r != nil && r.state == .Ready, fmt.tprintf("the real picture beside it, queued after it, loads (%v)", r.state if r != nil else Md_Img_State.Missing))
			tt_chk(&bad, !md_net_is_down("files.intranet.test"), "a missing file does not mark the server down")

			reads0 := sync.atomic_load(&md_img_test_net_reads)
			_ = md_img_request(note, `\\dead.intranet.test\share\one.png`)
			tt_settle(&h.gfx)
			tt_chk(&bad, md_net_is_down("dead.intranet.test"), "ERROR_BAD_NETPATH: the server is down")
			e := md_img_request(note, `\\dead.intranet.test\share\two.png`)
			tt_chk(&bad, e.state == .Missing && sync.atomic_load(&md_img_test_net_reads) - reads0 == 1, "the next picture on it is Missing with no read")
			tt_chk(&bad, plat.file_error_is_network(53) && plat.file_error_is_network(121) && plat.file_error_is_network(64) && !plat.file_error_is_network(2) && !plat.file_error_is_network(3) && !plat.file_error_is_network(5), "the error classes: BAD_NETPATH, SEM_TIMEOUT, NETNAME_DELETED are network; FILE_NOT_FOUND, PATH_NOT_FOUND, ACCESS_DENIED are not")
			md_net_down_reset()
		}
		md_images_forget(note)
		return bad
	}
}
