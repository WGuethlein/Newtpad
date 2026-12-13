// Layer: program -- htmlremotetest, the HTML reader's fetch layer (spec §6.2,
// §6.3, §6.6, §8.2; T7).
//
// THE RULE: no traffic leaves this machine. Almost every case replaces ONE HOP
// (plat.g_http_hop) with a fake that answers from a table and records what it was
// asked, so plat.http_fetch's own policy -- the scheme, the port, the host rules
// before any DNS, the redirect loop with its re-checks, the size and the deadline --
// is the production code under test. The few cases that need a real socket (the
// peer check's timing, what one request puts on the wire, the read loop's cap and
// deadline) bind a listener on 127.0.0.1 inside the mode and point a test-only hop
// at it. No name is resolved, no public host is contacted.
package main

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:sync"
import "core:time"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	hr_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	// --- the real socket: the peer check's timing, the wire, the read loop --------

	@(private = "file")
	hr_listener_cases :: proc(bad: ^int) {
		fmt.println("-- the peer check against a real listener on 127.0.0.1 --")
		req :: proc(path: string, max_bytes := 1 << 20, deadline: time.Tick = {}) -> plat.Http_Request {
			return {host = "127.0.0.1", path = path, max_bytes = max_bytes, phase_ms = 3000, deadline = deadline}
		}
		// 1. Plain HTTP with the peer check ON: the request line would follow the
		// connect at once, so a listener that receives nothing proves the refusal
		// came between the connect and the first byte.
		{
			s: plat.Http_Test_Server
			if !plat.http_test_server_start(&s) {hr_chk(bad, false, "a listener on 127.0.0.1");return}
			h := plat.http_hop_test(req("/peer-check-plain.png"), s.port, secure = false, check = true)
			plat.http_test_server_stop(&s)
			defer delete(s.got)
			defer plat.http_hop_free(&h)
			hr_chk(bad, s.accepted == 1, fmt.tprintf("plain http, check on: the hop connected (accepted %d)", s.accepted))
			hr_chk(bad, !h.peer_ok && h.res != .Ok, fmt.tprintf("plain http, check on: refused (peer_ok %v, res %v)", h.peer_ok, h.res))
			hr_chk(bad, len(s.got) == 0, fmt.tprintf("plain http, check on: the listener received %d bytes before the refusal (want 0)", len(s.got)))
		}
		// 2. The same over TLS: not even a ClientHello.
		{
			s: plat.Http_Test_Server
			if !plat.http_test_server_start(&s) {hr_chk(bad, false, "a listener on 127.0.0.1");return}
			h := plat.http_hop_test(req("/peer-check-tls.png"), s.port, secure = true, check = true)
			plat.http_test_server_stop(&s)
			defer delete(s.got)
			defer plat.http_hop_free(&h)
			hr_chk(bad, s.accepted == 1, fmt.tprintf("https, check on: the hop connected (accepted %d)", s.accepted))
			hr_chk(bad, !h.peer_ok && h.res != .Ok, fmt.tprintf("https, check on: refused (peer_ok %v, res %v)", h.peer_ok, h.res))
			hr_chk(bad, len(s.got) == 0, fmt.tprintf("https, check on: the listener received %d bytes (want 0: no ClientHello)", len(s.got)))
		}
		// 3. The control: the check OFF (test-only), a canned 200. The listener's
		// bytes are exactly what one request sends.
		{
			s := plat.Http_Test_Server {
				reply = transmute([]u8)string("HTTP/1.1 200 OK\r\nContent-Length: 4\r\nCache-Control: max-age=86400\r\nSet-Cookie: probe=1\r\n\r\nPNG!"),
			}
			if !plat.http_test_server_start(&s) {hr_chk(bad, false, "a listener on 127.0.0.1");return}
			h := plat.http_hop_test(req("/newtpad-cache-probe-7f3a.png?q=1"), s.port, secure = false, check = false)
			plat.http_test_server_stop(&s)
			defer delete(s.got)
			defer plat.http_hop_free(&h)
			wire := string(s.got[:])
			fmt.printfln("  note what one request sent (%d bytes):", len(wire))
			for line in strings.split_lines_iterator(&wire) {if line != "" {fmt.printfln("    | %s", line)}}
			wire = string(s.got[:])
			hr_chk(bad, h.res == .Ok && string(h.body) == "PNG!", fmt.tprintf("control: the check off, the hop read the body (res %v, %d bytes)", h.res, len(h.body)))
			hr_chk(bad, strings.has_prefix(wire, "GET /newtpad-cache-probe-7f3a.png?q=1 HTTP/1.1\r\n"), "control: the request line")
			lower := strings.to_lower(wire, context.temp_allocator)
			hr_chk(bad, strings.contains(wire, "\r\nUser-Agent: Newtpad\r\n"), "control: User-Agent is exactly `Newtpad`")
			hr_chk(bad, strings.contains(wire, "\r\n" + plat.HTTP_IMG_ACCEPT + "\r\n"), "control: the fixed Accept")
			hr_chk(bad, !strings.contains(lower, "\r\ncookie") && !strings.contains(lower, "\r\nreferer") && !strings.contains(lower, "\r\nauthorization"), "control: no Cookie, Referer or Authorization")
			hr_chk(bad, !strings.contains(lower, "keep-alive"), "control: keep-alive is off")
			n := strings.count(wire, "\r\n")
			hr_chk(bad, n == 6, fmt.tprintf("control: request line + 4 headers + the blank line (%d CRLFs, want 6)", n))
		}
		// 4. The size cap in the REAL read loop: a 9 MB body against the 8 MB cap.
		{
			MB :: 1 << 20
			body := make([]u8, 9 * MB + 64)
			defer delete(body)
			head := "HTTP/1.1 200 OK\r\nContent-Length: 9437184\r\n\r\n"
			copy(body, head)
			s := plat.Http_Test_Server {
				reply = body[:len(head) + 9 * MB],
			}
			if !plat.http_test_server_start(&s) {hr_chk(bad, false, "a listener on 127.0.0.1");return}
			h := plat.http_hop_test(req("/nine.png", 8 * MB), s.port, secure = false, check = false)
			plat.http_test_server_stop(&s)
			defer delete(s.got)
			defer plat.http_hop_free(&h)
			hr_chk(bad, h.res == .Too_Large && h.body == nil, fmt.tprintf("9 MB against the 8 MB cap: Too_Large and no body (res %v, %d bytes)", h.res, len(h.body)))
		}
		// 5. The wall deadline, checked between reads: a server that trickles a byte
		// every 100 ms is cut off at the 1 s deadline, not at the end of its body
		// (3.9 s). One that stalls is held to the deadline plus at most one receive
		// phase (here 3 s): the next byte, at 2.5 s, ends the wait and the check.
		for every in ([2]int{100, 2500}) {
			s := plat.Http_Test_Server {
				reply   = transmute([]u8)string("HTTP/1.1 200 OK\r\nContent-Length: 40\r\n\r\n0123456789012345678901234567890123456789"),
				fast    = 40,
				trickle = every,
			}
			if !plat.http_test_server_start(&s) {hr_chk(bad, false, "a listener on 127.0.0.1");return}
			t0 := time.tick_now()
			h := plat.http_hop_test(req("/slow.png", 1 << 20, time.tick_add(t0, 1000 * time.Millisecond)), s.port, secure = false, check = false)
			ms := time.duration_milliseconds(time.tick_since(t0))
			plat.http_test_server_stop(&s)
			delete(s.got)
			limit := 1600.0 if every < 1000 else 1000 + 3000 + 300
			hr_chk(bad, h.res == .Timeout && ms < limit, fmt.tprintf("a server sending a byte per %d ms: Timeout (res %v after %.0f ms, limit %.0f)", every, h.res, ms, limit))
			plat.http_hop_free(&h)
		}
	}

	// --- the fake hop: a table, and a record of every hop asked for --------------

	@(private = "file")
	Hr_Route :: struct {
		host, path: string,
		status:     int, // 200: a body of `body_len` bytes (img-small.png when 0)
		location:   string, // a redirect
		body_len:   int,
		peer_bad:   bool, // the hop's peer check found an inward address
		no_cap:     bool, // a broken hop that ignores max_bytes
		sleep_ms:   int,
	}

	@(private = "file")
	g_hr: struct {
		mu:     sync.Mutex,
		routes: []Hr_Route,
		asked:  [dynamic]string, // "host path", heap
	}

	@(private = "file")
	HR_PNG := #load("../../tools/obsidian-ref/fixtures/img-small.png", []u8)

	@(private = "file")
	hr_fake_hop :: proc(r: plat.Http_Request, allocator: runtime.Allocator) -> plat.Http_Hop {
		sync.mutex_lock(&g_hr.mu)
		append(&g_hr.asked, strings.concatenate({r.host, " ", r.path}, runtime.heap_allocator()))
		routes := g_hr.routes
		sync.mutex_unlock(&g_hr.mu)
		h := plat.Http_Hop {
			res     = .Network,
			peer_ok = true,
		}
		for rt in routes {
			if rt.host != r.host || rt.path != r.path {continue}
			if rt.sleep_ms > 0 {time.sleep(time.Duration(rt.sleep_ms) * time.Millisecond)}
			h.status = rt.status
			switch {
			case rt.peer_bad:
				h.peer_ok = false
			case rt.location != "":
				h.res, h.location = .Bad_Status, strings.clone(rt.location, allocator)
			case rt.status == 200:
				n := rt.body_len if rt.body_len > 0 else len(HR_PNG)
				if n > r.max_bytes && !rt.no_cap {
					h.res = .Too_Large
				} else {
					h.res, h.body = .Ok, make([]u8, n, allocator)
					if rt.body_len == 0 {copy(h.body, HR_PNG)}
				}
			case:
				h.res = .Bad_Status
			}
			return h
		}
		return h // no route: as a failed connect
	}

	@(private = "file")
	hr_hops :: proc() -> int {
		sync.mutex_lock(&g_hr.mu)
		defer sync.mutex_unlock(&g_hr.mu)
		return len(g_hr.asked)
	}

	@(private = "file")
	hr_reset :: proc(routes: []Hr_Route) {
		sync.mutex_lock(&g_hr.mu)
		for s in g_hr.asked {delete(s, runtime.heap_allocator())}
		clear(&g_hr.asked)
		g_hr.routes = routes
		sync.mutex_unlock(&g_hr.mu)
	}

	@(private = "file")
	hr_asked :: proc(k: int) -> string {
		sync.mutex_lock(&g_hr.mu)
		defer sync.mutex_unlock(&g_hr.mu)
		return g_hr.asked[k] if k < len(g_hr.asked) else ""
	}

	// --- the policy: plat.http_fetch over the fake hop ---------------------------

	@(private = "file")
	hr_fetch_cases :: proc(bad: ^int) {
		fmt.println("-- refused before any hop: scheme, port, host rules (after IDN) --")
		hr_reset(nil)
		Refuse :: struct {
			url: string,
			why: plat.Http_Refusal,
		}
		for c in ([]Refuse {
				{"http://img.example.com/a.png", .Not_Https},
				{"HTTP://img.example.com/a.png", .Not_Https},
				{"ftp://img.example.com/a.png", .Bad_Url},
				{"https://localhost/a.png", .Local},
				{"https://localhost./a.png", .Local},
				{"https://LOCALHOST./a.png", .Local},
				{"https://a.localhost/a.png", .Local},
				{"https://localhost.:5001/a.png", .Local},
				{"https://img.example.com:5001/a.png", .Local},
				{"https://img.example.com:8443/a.png", .Local},
				{"https://intranet/a.png", .Local},
				{"https://127.0.0.1/a.png", .Local},
				{"https://127.1/a.png", .Local},
				{"https://0x7f.1/a.png", .Local},
				{"https://0177.0.0.1/a.png", .Local},
				{"https://2130706433/a.png", .Local},
				{"https://10.0.0.1/a.png", .Local},
				{"https://[::1]/a.png", .Local},
				{"https://[::ffff:127.0.0.1]:443/a.png", .Local},
				{"https://img.example.com@127.0.0.1/a.png", .Local},
				{"https://ｌｏｃａｌｈｏｓｔ/a.png", .Local}, // fullwidth: IDN maps it to localhost
				{"https://１２７。０。０。１/a.png", .Local}, // fullwidth digits, ideographic dots
				// These two pass the rules as written and are refused only as what IDN
				// makes of them: the rules must run on the punycode result.
				{"https://１２７.０.０.１/a.png", .Local}, // -> 127.0.0.1
				{"https://a.ｌｏｃａｌｈｏｓｔ/a.png", .Local}, // -> a.localhost
				{"https:///a.png", .Bad_Url},
				{"https://img%2Eexample.com/a.png", .Bad_Url},
			}) {
			h := plat.http_fetch(c.url, HTML_IMG_NET_CAP, 1000, nil)
			hr_chk(bad, h.refused == c.why && h.res != .Ok && h.hops == 0 && hr_hops() == 0, fmt.tprintf("%s -> %v, no hop (got %v, %d hops)", c.url, c.why, h.refused, hr_hops()))
			plat.http_hop_free(&h)
		}

		fmt.println("-- one hop per allowed URL, and what it asks for --")
		{
			routes := []Hr_Route {
				{host = "img.example.com", path = "/a.png", status = 200},
				{host = "xn--bcher-kva.example", path = "/b.png", status = 200},
				{host = "img.example.com", path = "/a%20b/%C3%BC.png?x=1", status = 200},
			}
			for c, k in ([][2]string {
					{"https://img.example.com/a.png", "img.example.com /a.png"},
					{"https://IMG.Example.COM:443/a.png#frag", "img.example.com /a.png"},
					{"https://bücher.example/b.png", "xn--bcher-kva.example /b.png"},
					{"https://img.example.com/a b/ü.png?x=1", "img.example.com /a%20b/%C3%BC.png?x=1"},
				}) {
				hr_reset(routes)
				h := plat.http_fetch(c[0], HTML_IMG_NET_CAP, 1000, nil)
				hr_chk(bad, h.res == .Ok && len(h.body) == len(HR_PNG) && hr_hops() == 1 && hr_asked(0) == c[1], fmt.tprintf("%s: one hop, asked %q (want %q), %v", c[0], hr_asked(0), c[1], h.res))
				plat.http_hop_free(&h)
				_ = k
			}
		}

		fmt.println("-- redirects: at most 3, each target re-checked from the start --")
		{
			chain := []Hr_Route {
				{host = "a.example", path = "/0", status = 302, location = "https://b.example/1"},
				{host = "b.example", path = "/1", status = 301, location = "/2"},
				{host = "b.example", path = "/2", status = 307, location = "//c.example/3"},
				{host = "c.example", path = "/3", status = 308, location = "4"},
				{host = "c.example", path = "/4", status = 200},
			}
			hr_reset(chain)
			h := plat.http_fetch("https://b.example/1", HTML_IMG_NET_CAP, 1000, nil)
			hr_chk(bad, h.res == .Ok && hr_hops() == 4 && hr_asked(3) == "c.example /4", fmt.tprintf("3 redirects (absolute path, //host, relative) are followed: %v after %d hops, last %q", h.res, hr_hops(), hr_asked(3)))
			plat.http_hop_free(&h)
			hr_reset(chain)
			h = plat.http_fetch("https://a.example/0", HTML_IMG_NET_CAP, 1000, nil)
			hr_chk(bad, h.res != .Ok && h.refused == .Redirects && hr_hops() == 4 && h.body == nil, fmt.tprintf("a 4th redirect is refused, not followed: %v %v after %d hops", h.res, h.refused, hr_hops()))
			plat.http_hop_free(&h)
		}
		for c in ([]struct {
				loc:  string,
				why:  plat.Http_Refusal,
				what: string,
			} {
				{"http://img.example.com/a.png", .Not_Https, "https -> http"},
				{"https://127.1/a.png", .Local, "a redirect to 127.1"},
				{"https://localhost.:443/a.png", .Local, "a redirect to localhost."},
				{"https://img.example.com:5001/a.png", .Local, "a redirect to port 5001"},
				{"//10.0.0.1/a.png", .Local, "a scheme-relative redirect to 10.0.0.1"},
				{"file:///C:/x.png", .Bad_Url, "a redirect to file:"},
			}) {
			hr_reset([]Hr_Route{{host = "img.example.com", path = "/r", status = 302, location = c.loc}, {host = "img.example.com", path = "/a.png", status = 200}})
			h := plat.http_fetch("https://img.example.com/r", HTML_IMG_NET_CAP, 1000, nil)
			hr_chk(bad, h.res != .Ok && h.refused == c.why && hr_hops() == 1, fmt.tprintf("%s: refused (%v), no second hop (%d hops)", c.what, h.refused, hr_hops()))
			plat.http_hop_free(&h)
		}

		fmt.println("-- the peer check, on every hop --")
		{
			hr_reset([]Hr_Route{{host = "rebind.example", path = "/a.png", status = 200, peer_bad = true}})
			h := plat.http_fetch("https://rebind.example/a.png", HTML_IMG_NET_CAP, 1000, nil)
			hr_chk(bad, h.res != .Ok && h.refused == .Local && h.body == nil && html_net_state_of(h) == .Local, fmt.tprintf("a hop with peer_ok = false -> Local, no body (%v %v)", h.res, h.refused))
			plat.http_hop_free(&h)
			hr_reset([]Hr_Route{{host = "img.example.com", path = "/r", status = 302, location = "https://rebind.example/a.png"}, {host = "rebind.example", path = "/a.png", status = 200, peer_bad = true}})
			h = plat.http_fetch("https://img.example.com/r", HTML_IMG_NET_CAP, 1000, nil)
			hr_chk(bad, h.refused == .Local && hr_hops() == 2, fmt.tprintf("...on the hop after a redirect too (%v, %d hops)", h.refused, hr_hops()))
			plat.http_hop_free(&h)
		}

		fmt.println("-- size and the wall deadline --")
		{
			hr_reset([]Hr_Route{{host = "img.example.com", path = "/nine.png", status = 200, body_len = 9 << 20}})
			h := plat.http_fetch("https://img.example.com/nine.png", HTML_IMG_NET_CAP, 1000, nil)
			hr_chk(bad, h.res == .Too_Large && h.body == nil && html_net_state_of(h) == .Too_Large, fmt.tprintf("9 MB -> Too_Large (%v)", h.res))
			plat.http_hop_free(&h)
			hr_reset([]Hr_Route{{host = "img.example.com", path = "/nine.png", status = 200, body_len = 9 << 20, no_cap = true}})
			h = plat.http_fetch("https://img.example.com/nine.png", HTML_IMG_NET_CAP, 1000, nil)
			hr_chk(bad, h.res == .Too_Large && h.body == nil, fmt.tprintf("...and a hop that ignores the cap is refused by the policy too (%v)", h.res))
			plat.http_hop_free(&h)
			hr_reset([]Hr_Route{{host = "img.example.com", path = "/r", status = 302, location = "/r2", sleep_ms = 400}, {host = "img.example.com", path = "/r2", status = 302, location = "/a.png", sleep_ms = 400}, {host = "img.example.com", path = "/a.png", status = 200}})
			h = plat.http_fetch("https://img.example.com/r", HTML_IMG_NET_CAP, 600, nil)
			hr_chk(bad, h.res == .Timeout && hr_hops() == 2, fmt.tprintf("the wall deadline stops the redirect chain: %v after %d hops (want Timeout, 2)", h.res, hr_hops()))
			plat.http_hop_free(&h)
			hr_reset([]Hr_Route{{host = "img.example.com", path = "/404.png", status = 404}})
			h = plat.http_fetch("https://img.example.com/404.png", HTML_IMG_NET_CAP, 1000, nil)
			hr_chk(bad, h.res == .Bad_Status && html_net_state_of(h) == .Failed, fmt.tprintf("a 404 is a failure (%v)", h.res))
			plat.http_hop_free(&h)
		}
	}

	// --- the net workers and the caches -------------------------------------------

	@(private = "file")
	hr_net_cases :: proc(bad: ^int, gfx: ^plat.Gfx) {
		fmt.println("-- the workers, the bytes cache, the failure cache --")
		hr_reset([]Hr_Route {
			{host = "img.example.com", path = "/a.png", status = 200},
			{host = "img.example.com", path = "/b.png", status = 200},
			{host = "img.example.com", path = "/gone.png", status = 404},
			{host = "img.example.com", path = "/tiff.png", status = 200},
		})
		A :: "https://img.example.com/a.png"
		{
			st := html_net_want(A)
			st2 := html_net_want(A)
			settled := html_net_settle(5000)
			hr_chk(bad, st == .Pending && st2 == .Pending && settled && hr_hops() == 1, fmt.tprintf("two asks while pending: one hop (joined by hash) (%v %v, %d hops)", st, st2, hr_hops()))
			hr_chk(bad, html_net_want(A) == .Ready && hr_hops() == 1, fmt.tprintf("asked again (a second tab, a rebuild): the bytes cache, no hop (%d hops)", hr_hops()))
			hr_chk(bad, html_net_state("https://img.example.com/b.png") == .Unknown && hr_hops() == 1, "html_net_state never starts a fetch")
		}
		{
			doc := new(Document)
			defer free(doc)
			defer md_images_forget(doc)
			img, st := html_net_image(doc, A)
			hr_chk(bad, st == .Ready && img != nil && strings.has_prefix(img.key, "net|"), fmt.tprintf("Ready bytes go to the image worker as a bytes job (%v)", st))
			r0 := sync.atomic_load(&md_img_test_reads)
			ht_settle(gfx)
			img = md_img_peek(fmt.tprintf("net|%x|%d", html_net_hash(A), len(A)))
			hr_chk(bad, img != nil && img.state == .Ready && img.w == 120 && img.h == 80 && img.owner == rawptr(doc) && sync.atomic_load(&md_img_test_reads) == r0, fmt.tprintf("...decoded with no file read: %v %d x %d", img.state if img != nil else Md_Img_State.Missing, img.w if img != nil else 0, img.h if img != nil else 0))
			// Downloaded bytes of a real image in a container the reader does not
			// allow (htmlimagetest shows WIC decodes this TIFF with any codec).
			k := "net|tiff-probe"
			md_img_request_bytes(doc, k, ht_tiff())
			ht_settle(gfx)
			e := md_img_peek(k)
			hr_chk(bad, e != nil && e.state == .Failed, fmt.tprintf("downloaded TIFF bytes are refused by the reader's formats (%v)", e.state if e != nil else Md_Img_State.Missing))
		}
		{
			G :: "https://img.example.com/gone.png"
			h0 := hr_hops()
			html_net_want(G)
			html_net_settle(5000)
			hr_chk(bad, html_net_want(G) == .Failed && html_net_want(G) == .Failed && hr_hops() == h0 + 1, fmt.tprintf("a failure is cached: asked again, no hop (%d hops)", hr_hops() - h0))
			html_net_retry(G)
			st := html_net_want(G)
			html_net_settle(5000)
			hr_chk(bad, st == .Pending && hr_hops() == h0 + 2 && html_net_want(G) == .Failed && hr_hops() == h0 + 2, fmt.tprintf("Try again: exactly one more hop (%d)", hr_hops() - h0))
		}
		{
			// The failure cache holds HTML_NET_FAIL_MAX and evicts the least recently used.
			html_net_settle(5000)
			html_net_clear()
			hr_reset(nil) // every URL fails (no route)
			urls := make([dynamic]string, context.temp_allocator)
			for k in 0 ..< HTML_NET_FAIL_MAX + 1 {append(&urls, fmt.tprintf("https://f%d.example/x.png", k))}
			// One at a time, so the order they land in is the order asked.
			for k in 0 ..< HTML_NET_FAIL_MAX {
				html_net_want(urls[k])
				html_net_settle(5000)
			}
			_, _, fails, _ := html_net_counts()
			hr_chk(bad, fails == HTML_NET_FAIL_MAX && hr_hops() == HTML_NET_FAIL_MAX, fmt.tprintf("%d failures are held (%d, %d hops)", HTML_NET_FAIL_MAX, fails, hr_hops()))
			html_net_state(urls[0]) // used: now the newest
			html_net_want(urls[HTML_NET_FAIL_MAX])
			html_net_settle(5000)
			_, _, fails, _ = html_net_counts()
			hr_chk(bad, fails == HTML_NET_FAIL_MAX, fmt.tprintf("one more: still %d (got %d)", HTML_NET_FAIL_MAX, fails))
			hr_chk(bad, html_net_state(urls[0]) == .Failed && html_net_state(urls[1]) == .Unknown, "the least recently used went (the second), the one asked again stayed (the first)")
		}
		{
			// The bytes cache: 32 MB / 256 entries, LRU.
			html_net_clear()
			BIG :: 3 << 20
			routes := make([dynamic]Hr_Route, context.temp_allocator)
			for k in 0 ..< 12 {append(&routes, Hr_Route{host = fmt.tprintf("b%d.example", k), path = "/x.png", status = 200, body_len = BIG})}
			hr_reset(routes[:])
			for k in 0 ..< 12 {
				html_net_want(fmt.tprintf("https://b%d.example/x.png", k))
				html_net_settle(5000)
			}
			nb, total, _, _ := html_net_counts()
			hr_chk(bad, total <= HTML_NET_BYTES_CAP && nb == HTML_NET_BYTES_CAP / BIG, fmt.tprintf("12 x 3 MB: the cache holds %d MB in %d entries (cap 32 MB)", total >> 20, nb))
			hr_chk(bad, html_net_state("https://b0.example/x.png") == .Unknown && html_net_state("https://b11.example/x.png") == .Ready, "the oldest went, the newest stayed")
			html_net_clear()
			small := make([dynamic]Hr_Route, context.temp_allocator)
			for k in 0 ..< HTML_NET_BYTES_MAX + 4 {append(&small, Hr_Route{host = fmt.tprintf("s%d.example", k), path = "/x.png", status = 200, body_len = 16})}
			hr_reset(small[:])
			for k in 0 ..< HTML_NET_BYTES_MAX + 4 {html_net_want(fmt.tprintf("https://s%d.example/x.png", k))}
			html_net_settle(20000)
			nb, _, _, _ = html_net_counts()
			hr_chk(bad, nb == HTML_NET_BYTES_MAX, fmt.tprintf("%d small images: %d entries held (cap %d)", HTML_NET_BYTES_MAX + 4, nb, HTML_NET_BYTES_MAX))
			html_net_clear()
		}
	}

	// --- the typing throttle over real converter output --------------------------

	// Typing `<img src="https://img.example.com/photo.png">` a character at a time,
	// 120 ms apart: each keystroke's page is converted (base.html_to_md, as the
	// worker does), its remote images go through the throttle (base.html_seen), and
	// whatever the throttle allows is asked of html_net. Zero hops while typing; one
	// hop for the finished URL, once it has stood for 1 s.
	@(private = "file")
	hr_throttle_cases :: proc(bad: ^int) {
		fmt.println("-- typing a URL in Split: no fetch per keystroke --")
		hr_reset([]Hr_Route{{host = "img.example.com", path = "/photo.png", status = 200}})
		full := `<p>x</p><img src="https://img.example.com/photo.png" alt="p">`
		start := strings.index(full, "https://") + len("https://i")
		seen: base.Html_Seen
		defer base.html_seen_destroy(&seen)
		step :: proc(seen: ^base.Html_Seen, page: string, now: i64, unedited: bool) -> (asked: int) {
			o: base.Html_Out
			defer base.html_out_destroy(&o)
			src := transmute([]u8)page
			base.html_to_md(base.html_source_bytes(&src), {}, nil, &o)
			hashes := make([dynamic]u64, context.temp_allocator)
			for r in o.res {if r.kind == .Image_Remote {append(&hashes, html_net_hash(r.url))}}
			base.html_seen_note(seen, hashes[:], now, unedited)
			for r in o.res {
				if r.kind == .Image_Remote && base.html_seen_ok(seen, html_net_hash(r.url), now) {
					html_net_want(r.url)
					asked += 1
				}
			}
			return
		}
		now := i64(0)
		asked := 0
		url_end := strings.index(full, ".png") + len(".png")
		for k := start; k <= url_end; k += 1 {
			// Each prefix closes its own tag, as the converter would see it mid-edit.
			page := strings.concatenate({full[:k], `">`}, context.temp_allocator)
			asked += step(&seen, page, now, false)
			now += 120
		}
		html_net_settle(5000)
		hr_chk(bad, asked == 0 && hr_hops() == 0, fmt.tprintf("%d keystrokes, 120 ms apart: 0 hops (asked %d, hops %d)", url_end - start + 1, asked, hr_hops()))
		last := now - 120
		hr_chk(bad, step(&seen, full, last + 999, false) == 0 && hr_hops() == 0, "the finished URL at 999 ms: still 0 hops")
		a := step(&seen, full, last + 1000, false)
		html_net_settle(5000)
		hr_chk(bad, a == 1 && hr_hops() == 1, fmt.tprintf("...at 1 s: one hop (%d)", hr_hops()))
		// A page as it is on disk: its images may load at once.
		base.html_seen_destroy(&seen)
		html_net_clear()
		hr_reset([]Hr_Route{{host = "img.example.com", path = "/photo.png", status = 200}})
		a = step(&seen, full, 50_000, true)
		html_net_settle(5000)
		hr_chk(bad, a == 1 && hr_hops() == 1, fmt.tprintf("the unedited page: fetched at once (%d hop)", hr_hops()))
		html_net_clear()
	}

	// --- dark: the product path today starts no fetch ------------------------------

	@(private = "file")
	hr_dark_cases :: proc(bad: ^int, h: ^Headless_Gpu) {
		fmt.println("-- the product path (T7 ships dark): a page of remote images, built and laid out --")
		hr_reset([]Hr_Route{{host = "img.example.com", path = "/a.png", status = 200}})
		was := ht_reader_on(bad)
		defer FILE_TYPES[.Html].reader = was
		tab := ht_tab(`<p>t</p><img src="https://img.example.com/a.png" alt="a"><img src="//img.example.com/b.png" alt="b"><p><img src="https://cdn.example.org/c.png" alt="c"></p>`, "C:\\nowhere\\remote.html")
		defer ht_tab_close(tab)
		tab.md_mode = .Preview
		html_view_build_sync(tab)
		m := md_metrics(&h.text, 16)
		s := tab.html.shadow
		msgs := 0
		for p := 0; p < len(s.html_out.md); {
			l := md_layout_ensure_for_test(&h.gfx, &h.text, s, &m, p, 700)
			if l == nil || l.next <= p {break}
			if l.embed_msg {msgs += 1}
			p = l.next
		}
		_, _, _, pending := html_net_counts()
		hr_chk(bad, msgs == 3 && hr_hops() == 0 && pending == 0, fmt.tprintf("3 remote images laid out as placeholders: 0 hops, 0 queued (%d notices, %d hops, %d pending)", msgs, hr_hops(), pending))
	}

	html_remote_test_run :: proc() -> int {
		bad := 0
		base.log_init(.Error)
		gh: Headless_Gpu
		if !headless_gpu_init(&gh, 1000, 700, "htmlremotetest") {
			hr_chk(&bad, false, "an offscreen device came up")
			return bad
		}
		defer headless_gpu_destroy(&gh)
		saved := plat.g_http_hop
		plat.g_http_hop = hr_fake_hop
		defer plat.g_http_hop = saved
		hr_dark_cases(&bad, &gh)
		hr_fetch_cases(&bad)
		hr_net_cases(&bad, &gh.gfx)
		hr_throttle_cases(&bad)
		plat.g_http_hop = saved
		hr_listener_cases(&bad)
		hr_reset(nil)
		delete(g_hr.asked)
		return bad
	}
}
