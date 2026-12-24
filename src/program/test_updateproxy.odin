#+build-project-name !product
// Layer: program -- `newtpad updateproxytest`: an update behind a proxy whose own
// address is local or private, and the document route, which must not change.
//
// The proxy is a listener on 127.0.0.1 in THIS process (http_testserver.odin). It
// answers 502 to the CONNECT that WinHTTP sends first, so no request ever leaves
// the PC: what is tested is which route is willing to talk to the proxy at all.
// WinHTTP finds it through plat.g_http_test_proxy; everything after that is the
// product's own path.
package main

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	up_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	// Run `body` with a fresh stand-in proxy; what it received.
	@(private = "file")
	up_with_proxy :: proc(bad: ^int, ctx: rawptr, body: proc(ctx: rawptr)) -> (got: string, accepted: int) {
		s := plat.Http_Test_Server {
			reply = transmute([]u8)string("HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"),
		}
		if !plat.http_test_server_start(&s) {
			up_chk(bad, false, "the stand-in proxy listens on 127.0.0.1")
			return
		}
		plat.g_http_test_proxy = fmt.tprintf("127.0.0.1:%d", s.port)
		body(ctx)
		plat.g_http_test_proxy = ""
		plat.http_test_server_stop(&s)
		defer delete(s.got)
		return strings.clone(string(s.got[:]), context.temp_allocator), s.accepted
	}

	// Nothing for the site went out. The proxy itself, which is the user's own, may at
	// most have been asked to open a tunnel: the refusal is WinHTTP's callback here
	// (nobody can look the proxy up before), and that does not always win the race.
	@(private = "file")
	up_nothing_sent :: proc(got: string) -> bool {
		return got == "" || (strings.has_prefix(got, "CONNECT ") && strings.index(got, "\r\n\r\n") == len(got) - 4)
	}

	// The first line the proxy got ("" when it got nothing).
	@(private = "file")
	up_first :: proc(got: string) -> string {
		i := strings.index(got, "\r\n")
		return got if i < 0 else got[:i]
	}

	// The updater's two routes.
	@(private = "file")
	up_update_cases :: proc(bad: ^int) {
		fmt.println("-- the updater, behind a proxy on 127.0.0.1 --")
		{
			got, _ := up_with_proxy(bad, nil, proc(_: rawptr) {
				body, _, _ := plat.http_get(UPDATE_HOST, UPDATE_PATH, UPDATE_MAX_BYTES, UPDATE_TIMEOUT_MS)
				delete(body)
			})
			up_chk(bad, strings.has_prefix(got, "CONNECT api.github.com:443 "), fmt.tprintf("the check asks the proxy for api.github.com (the proxy got %q)", up_first(got)))
		}
		{
			D :: struct {
				ok:  bool,
				why: string,
			}
			d: D
			got, accepted := up_with_proxy(bad, &d, proc(p: rawptr) {
				d := (^D)(p)
				running, _ := update_running_version()
				next := running
				next[1] += 1
				cancel := false
				// A folder that exists: the download is what is asked about here.
				target := fmt.tprintf("%s\\newtpad.exe", os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator))
				d.ok, d.why, _ = update_apply_run(target, next, &cancel)
			})
			up_chk(bad, strings.has_prefix(got, "CONNECT github.com:443 "), fmt.tprintf("the download asks the proxy for github.com (%d connection(s), the proxy got %q; the answer: %q)", accepted, up_first(got), d.why))
			up_chk(bad, !d.ok, "and the stand-in's 502 is not an update")
		}
	}

	// Every way a document can fetch: the same refusal as before, with nothing
	// sent. The second URL is the updater's own address, written into a document.
	when HTML_VIEW {
		@(private = "file")
		up_document_cases :: proc(bad: ^int) {
			fmt.println("-- a document's picture, behind the same proxy: still refused --")
			urls := []string{"https://example.com/a.png", "https://github.com/WGuethlein/Newtpad/releases/download/v9.9.9/newtpad.exe", "https://objects.githubusercontent.com/x/y.png"}
			for u in urls {
				D :: struct {
					url: string,
					h:   plat.Http_Hop,
				}
				d := D{url = u}
				got, accepted := up_with_proxy(bad, &d, proc(p: rawptr) {
					d := (^D)(p)
					// Exactly html_net_worker's call.
					d.h = plat.http_fetch(d.url, HTML_IMG_NET_CAP, 5000, nil)
				})
				up_chk(bad, d.h.refused == .Local && d.h.res == .Network && up_nothing_sent(got), fmt.tprintf("%s: refused as Local, the proxy got %d bytes (%v, %d connection(s))", u, len(got), d.h.refused, accepted))
				plat.http_hop_free(&d.h)
			}
			// And through the reader's own download worker, from the request to the state.
			// The worker keeps its session, so one proxy serves both pictures' cases: the
			// second is on GitHub's own host, where only the caller's rule can refuse it.
			for u in ([]string{"https://example.com/worker.png", "https://github.com/WGuethlein/worker.png"}) {
				url := u
				got, _ := up_with_proxy(bad, &url, proc(p: rawptr) {
					html_net_want((^string)(p)^)
					html_net_settle(8000)
				})
				up_chk(bad, html_net_state(url) != .Ready && up_nothing_sent(got), fmt.tprintf("the reader's worker, %s: not loaded, the proxy got %d bytes (%v)", url, len(got), html_net_state(url)))
				html_net_stop() // the next case's workers open their session on its own proxy
			}
		}
	}

	// The updater's rule itself: GitHub's hosts only, and nothing that is decided
	// before the connection.
	@(private = "file")
	up_rule_cases :: proc(bad: ^int) {
		fmt.println("-- the updater's rule covers GitHub's hosts and no URL rule --")
		for h in ([]string{"github.com", "objects.githubusercontent.com", "release-assets.githubusercontent.com"}) {
			up_chk(bad, !plat.http_peer_checked(.Release, h), fmt.tprintf("%s: any connected address, for the updater", h))
			up_chk(bad, plat.http_peer_checked(.Public, h), fmt.tprintf("%s: a public address only, for a document", h))
		}
		for h in ([]string{"example.com", "evilgithub.com", "github.com.example.com", "xgithubusercontent.com", "githubusercontent.com", ".githubusercontent.com", "githubusercontent.com.example.com", ""}) {
			up_chk(bad, plat.http_peer_checked(.Release, h), fmt.tprintf("%q: checked, also for the updater (a redirect can name it)", h))
		}
		// A redirect to another host, over the wire: refused with nothing sent.
		D :: struct {
			h: plat.Http_Hop,
		}
		d: D
		got, _ := up_with_proxy(bad, &d, proc(p: rawptr) {
			d := (^D)(p)
			d.h = plat.http_fetch("https://example.com/newtpad.exe", UPDATE_SIG_MAX, 5000, nil, peer = .Release)
		})
		up_chk(bad, d.h.refused == .Local && up_nothing_sent(got), fmt.tprintf("the updater's rule and another host: refused, the proxy got %d bytes", len(got)))
		plat.http_hop_free(&d.h)
		// The same after a redirect from GitHub itself: each hop is judged by its own
		// host. The first hop is answered from memory, the second one is real.
		for r in ([]struct {
				to:       string,
				refused:  bool,
			}{{"https://example.com/newtpad.exe", true}, {"https://github.com.example.com/newtpad.exe", true}, {"https://objects.githubusercontent.com/newtpad.exe", false}}) {
			@(static) to: string
			to = r.to
			keep := plat.g_http_hop
			plat.g_http_hop = proc(q: plat.Http_Request, allocator: runtime.Allocator) -> plat.Http_Hop {
				if q.host == "github.com" {return {status = 302, res = .Bad_Status, peer_ok = true, location = strings.clone(to, allocator)}}
				return plat.http_hop(q, allocator)
			}
			d = {}
			got, _ = up_with_proxy(bad, &d, proc(p: rawptr) {
				d := (^D)(p)
				d.h = plat.http_fetch("https://github.com/newtpad.exe", UPDATE_SIG_MAX, 5000, nil, peer = .Release)
			})
			plat.g_http_hop = keep
			if r.refused {
				up_chk(bad, d.h.refused == .Local && d.h.hops == 2 && up_nothing_sent(got), fmt.tprintf("github.com redirects to %s: that hop is refused (%v)", r.to, d.h.refused))
			} else {
				up_chk(bad, d.h.refused == .None && strings.has_prefix(got, "CONNECT objects.githubusercontent.com:443 "), fmt.tprintf("github.com redirects to %s: that hop goes to the proxy (%q)", r.to, up_first(got)))
			}
			plat.http_hop_free(&d.h)
		}
		// The URL rules, with the updater's rule asked for.
		Case :: struct {
			url:  string,
			want: plat.Http_Refusal,
		}
		for c in ([]Case{{"http://github.com/x", .Not_Https}, {"https://127.0.0.1/x", .Local}, {"https://localhost/x", .Local}, {"https://github.com:8443/x", .Local}, {"https://intranet/x", .Local}, {"file:///C:/x", .Bad_Url}}) {
			h := plat.http_fetch(c.url, UPDATE_SIG_MAX, 1000, nil, peer = .Release)
			up_chk(bad, h.refused == c.want && h.hops == 0, fmt.tprintf("%s: refused before any connection (%v)", c.url, h.refused))
			plat.http_hop_free(&h)
		}
	}

	// No document code asks for the updater's rule: only update_apply.odin names
	// it. The files that fetch for a document, as they are compiled.
	@(private = "file")
	up_source_guard :: proc(bad: ^int) {
		fmt.println("-- the source: who asks for the updater's rule --")
		HTML_NET := #load("html_net.odin", string)
		APPLY := #load("update_apply.odin", string)
		up_chk(bad, !strings.contains(HTML_NET, ".Release") && !strings.contains(HTML_NET, "Http_Peer") && strings.count(HTML_NET, "plat.http_fetch(job.url, HTML_IMG_NET_CAP, HTML_NET_WALL_MS, &n.cancel[k], &sess)") == 1, "html_net.odin: one fetch, with no peer argument (the strict rule)")
		up_chk(bad, strings.count(APPLY, "plat.http_fetch(") == 2 && strings.count(APPLY, ", .Release)") == 2, "update_apply.odin: two fetches, both with .Release")
		// Any other product file that calls the fetch is a new route to look at.
		dir := "src/program"
		names, ok := plat.dir_entries(dir, context.temp_allocator)
		callers := make([dynamic]string, 0, 8, context.temp_allocator)
		for n in names {
			if !strings.has_suffix(n, ".odin") || strings.has_prefix(n, "test_") {continue}
			b, rok := plat.file_read_all(fmt.tprintf("%s/%s", dir, n), context.temp_allocator)
			if rok && strings.contains(string(b), "plat.http_fetch(") {append(&callers, n)}
		}
		up_chk(bad, ok && len(callers) == 2, fmt.tprintf("the product calls http_fetch in html_net.odin and update_apply.odin only (%v)", callers[:]))
	}

	update_proxy_test :: proc() -> int {
		bad := 0
		// Every name has this public address here: no DNS server is asked, and the
		// proxy's own address is what is judged.
		plat.g_http_test_addrs = {"93.184.216.34"}
		defer plat.g_http_test_addrs = nil
		up_update_cases(&bad)
		when HTML_VIEW {up_document_cases(&bad)}
		up_rule_cases(&bad)
		up_source_guard(&bad)
		return bad
	}
}
