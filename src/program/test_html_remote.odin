#+build-project-name !product
// Layer: program -- htmlremotetest, the HTML reader's fetch layer.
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

when NEWTPAD_TESTS && HTML_VIEW {

	@(private = "file")
	hr_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	// --- the real socket: the peer check's timing, the wire, the read loop --------

	Hr_Many :: struct {
		refused, leaked, connects: int,
	}

	// `rounds` hops over TLS with the peer check on, each against its own listener.
	@(private = "file")
	hr_refuse_many :: proc(bad: ^int, host: string, rounds: int) -> (r: Hr_Many) {
		for _ in 0 ..< rounds {
			s: plat.Http_Test_Server
			if !plat.http_test_server_start(&s) {hr_chk(bad, false, "a listener on 127.0.0.1");return}
			h := plat.http_hop_test({host = host, path = "/peer-check-race.png", max_bytes = 1 << 20, phase_ms = 3000}, s.port, secure = true, check = true)
			plat.http_test_server_stop(&s)
			if len(s.got) > 0 {r.leaked += 1}
			r.connects += s.accepted
			if !h.peer_ok && h.res != .Ok {r.refused += 1}
			delete(s.got)
			plat.http_hop_free(&h)
		}
		return
	}

	@(private = "file")
	hr_listener_cases :: proc(bad: ^int) {
		fmt.println("-- the peer check against a real listener on 127.0.0.1 --")
		req :: proc(path: string, max_bytes := 1 << 20, deadline: time.Tick = {}) -> plat.Http_Request {
			return {host = "127.0.0.1", path = path, max_bytes = max_bytes, phase_ms = 3000, deadline = deadline}
		}
		// 1. Plain HTTP with the peer check ON: the request line would follow the
		// connect at once. The refusal is decided before the connect, so whether the
		// listener still sees a connection is WinHTTP's affair; it must see no byte.
		{
			s: plat.Http_Test_Server
			if !plat.http_test_server_start(&s) {hr_chk(bad, false, "a listener on 127.0.0.1");return}
			h := plat.http_hop_test(req("/peer-check-plain.png"), s.port, secure = false, check = true)
			plat.http_test_server_stop(&s)
			defer delete(s.got)
			defer plat.http_hop_free(&h)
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
			hr_chk(bad, !h.peer_ok && h.res != .Ok, fmt.tprintf("https, check on: refused (peer_ok %v, res %v)", h.peer_ok, h.res))
			hr_chk(bad, len(s.got) == 0, fmt.tprintf("https, check on: the listener received %d bytes (want 0: no ClientHello)", len(s.got)))
		}
		// 2b. The same, many times: whether a refusal comes before the first byte must
		// not depend on which of WinHTTP's threads is faster. Refused in its callback,
		// 196 of 200 hosts had received a whole ClientHello (156 bytes); with the
		// callback before the connect it was still half of them on a PC under load.
		// So a refused host must not even see a connection. `localhost` is the same
		// question for a name, which Windows answers itself.
		for host in ([]string{"127.0.0.1", "localhost"}) {
			n := 200 if host == "127.0.0.1" else 50
			r := hr_refuse_many(bad, host, n)
			hr_chk(bad, r.leaked == 0 && r.connects == 0, fmt.tprintf("https to %s, check on, %d rounds: the host saw %d connections, %d with bytes (want 0 and 0)", host, n, r.connects, r.leaked))
			hr_chk(bad, r.refused == n, fmt.tprintf("and every round was refused (%d)", r.refused))
		}
		// The lookup itself, with names that need no DNS server: addresses as text,
		// `localhost`, and a label too long to be asked for.
		{
			Look :: struct {
				host: string,
				want: plat.Host_Look,
			}
			long := strings.concatenate({strings.repeat("a", 70, context.temp_allocator), ".example"}, context.temp_allocator)
			for l in ([]Look{{"127.0.0.1", .Inward}, {"localhost", .Inward}, {"10.0.0.7", .Inward}, {"::1", .Inward}, {"fe80::1", .Inward}, {"93.184.216.34", .Public}, {"2606:2800:220:1:248:1893:25c8:1946", .Public}, {long, .Unknown}}) {
				got := plat.http_host_look_for_test(l.host)
				hr_chk(bad, got == l.want, fmt.tprintf("the lookup of %s says %v (want %v)", l.host[:min(len(l.host), 40)], got, l.want))
			}
		}
		// A lookup that fails is no reason to connect; "no such name" goes on, for a
		// proxy that may know it, and then the second line is there.
		for err in ([]i32{10022, 10060, 11002, 11003, 11001, 11004}) {
			goes_on := err == 11001 || err == 11004
			plat.g_http_test_lookup_err = err
			s: plat.Http_Test_Server
			if !plat.http_test_server_start(&s) {hr_chk(bad, false, "a listener on 127.0.0.1");return}
			h := plat.http_hop_test(req("/lookup-error.png"), s.port, secure = false, check = true)
			plat.http_test_server_stop(&s)
			plat.g_http_test_lookup_err = 0
			// peer_ok: "it is on your own network" is said only when that is known.
			hr_chk(bad, h.res == .Network && s.accepted == (1 if goes_on else 0) && h.peer_ok == !goes_on, fmt.tprintf("the lookup fails with %d: %s (%d connections, peer_ok %v, %v)", err, "it goes on, and the callback refuses" if goes_on else "no connection, an ordinary network error", s.accepted, h.peer_ok, h.res))
			delete(s.got)
			plat.http_hop_free(&h)
		}
		// 2c. A name with several addresses: one that points inward is enough.
		{
			plat.g_http_test_addrs = {"93.184.216.34", "2606:2800:220:1:248:1893:25c8:1946", "10.0.0.7"}
			r := hr_refuse_many(bad, "127.0.0.1", 5)
			plat.g_http_test_addrs = nil
			hr_chk(bad, r.refused == 5 && r.connects == 0, fmt.tprintf("three addresses, the last one private: refused with no connection (%d of 5, %d connections)", r.refused, r.connects))
		}
		// 2d. The second line: the lookup said public, and the connection goes inward all
		// the same (the answer changed in between, or a proxy). Refused in the callback.
		// Decided before the connection is up, every time, and nothing of a reply is
		// used. How often the start of a handshake is out before WinHTTP sees that is a
		// matter of threads: the count is shown, not judged.
		{
			plat.g_http_test_addrs = {"93.184.216.34"}
			plat.g_http_test_early = 0
			r := hr_refuse_many(bad, "127.0.0.1", 200)
			plat.g_http_test_addrs = nil
			hr_chk(bad, r.refused == 200 && r.connects > 0, fmt.tprintf("a name whose address changed after the lookup, 200 rounds: every one refused (%d; %d connections)", r.refused, r.connects))
			hr_chk(bad, plat.g_http_test_early == 200, fmt.tprintf("each refused before the connection was up (%d)", plat.g_http_test_early))
			fmt.printfln("  note of those, %d received the start of a TLS handshake", r.leaked)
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
				// Windows would turn these into the name of ANOTHER site (strasse, ...),
				// so they have no address to ask.
				{"https://straße.example/a.png", .Bad_Url},
				{"https://STRAẞE.example/a.png", .Bad_Url},
				{"https://img.straße.example:443/a.png?x=1", .Bad_Url},
				{"https://σίγμας.example/a.png", .Bad_Url},
				{"https://a\u200cb.example/a.png", .Bad_Url},
				{"https://a\u200db.example/a.png", .Bad_Url},
				{"https://user:ß@straße.example/a.png", .Bad_Url},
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
				{host = "xn--e1afmkfd.example", path = "/c.png", status = 200},
				{host = "xn--strae-oqa.example", path = "/d.png", status = 200},
				{host = "img.example.com", path = "/stra%C3%9Fe.png", status = 200},
			}
			for c, k in ([][2]string {
					{"https://img.example.com/a.png", "img.example.com /a.png"},
					{"https://IMG.Example.COM:443/a.png#frag", "img.example.com /a.png"},
					{"https://bücher.example/b.png", "xn--bcher-kva.example /b.png"},
					{"https://img.example.com/a b/ü.png?x=1", "img.example.com /a%20b/%C3%BC.png?x=1"},
					{"https://пример.example/c.png", "xn--e1afmkfd.example /c.png"},
					{"https://xn--strae-oqa.example/d.png", "xn--strae-oqa.example /d.png"}, // written as ASCII, it is exact
					{"https://ß@img.example.com/straße.png", "img.example.com /stra%C3%9Fe.png"}, // not in the host: no matter
				}) {
				hr_reset(routes)
				h := plat.http_fetch(c[0], HTML_IMG_NET_CAP, 1000, nil)
				hr_chk(bad, h.res == .Ok && len(h.body) == len(HR_PNG) && hr_hops() == 1 && hr_asked(0) == c[1], fmt.tprintf("%s: one hop, asked %q (want %q), %v", c[0], hr_asked(0), c[1], h.res))
				plat.http_hop_free(&h)
				_ = k
			}
		}

		// A redirect to such a name stops too, and the placeholder shows the name as it
		// is written, never as the other site's.
		{
			hr_reset([]Hr_Route{{host = "img.example.com", path = "/r", status = 302, location = "https://straße.example/x.png"}, {host = "strasse.example", path = "/x.png", status = 200}})
			h := plat.http_fetch("https://img.example.com/r", HTML_IMG_NET_CAP, 1000, nil)
			hr_chk(bad, h.refused == .Bad_Url && hr_hops() == 1 && !hr_asked_has("strasse.example /x.png"), fmt.tprintf("a redirect to straße.example: refused, strasse.example is never asked (%v, %d hops)", h.refused, hr_hops()))
			plat.http_hop_free(&h)
			for n in ([][2]string{{"straße.example", "straße.example"}, {"σίγμας.example", "σίγμας.example"}, {"bücher.example", "xn--bcher-kva.example"}, {"img.example.com", "img.example.com"}}) {
				got := plat.http_host_shown(n[0])
				hr_chk(bad, got == n[1], fmt.tprintf("the placeholder names %s as %q (want %q)", n[0], got, n[1]))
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

	// --- T8: consent, the placeholders, the fetch wired to the layout -------------
	//
	// Every case here runs the PRODUCT path: the tab's own html_reader_frame (the
	// main loop's call), its own layout (md_pass -> html_embed -> the gate), the
	// palette's command through command_dispatch. Only the one hop is fake.

	// Five remote images: one URL twice, one written `//host/b%2Fc.png` (its raw
	// form is what must reach the wire), one that 404s, one on an IDN host (shown
	// as punycode). Four URLs, three sites.
	@(private = "file")
	HR_PAGE :: `<p>top</p><img src="https://img.example.com/a.png" alt="a"><img src="https://img.example.com/a.png" alt="a again"><img src="//img.example.com/b%2Fc.png" alt="b"><p><img src="https://cdn.example.org/gone.png" alt="c"></p><img src="https://bücher.example/x.png" alt="i">`

	@(private = "file")
	HR_CONSENT_ROUTES := [?]Hr_Route {
		{host = "img.example.com", path = "/a.png", status = 200},
		{host = "img.example.com", path = "/b%2Fc.png", status = 200},
		{host = "cdn.example.org", path = "/gone.png", status = 404},
		{host = "xn--bcher-kva.example", path = "/x.png", status = 200},
		{host = "img.example.com", path = "/photo.png", status = 200},
		{host = "img.example.com", path = "/load.png", status = 200},
		{host = "img.example.com", path = "/flip.png", status = 200},
		{host = "slow.example", path = "/1.png", status = 200, sleep_ms = 600},
		{host = "slow.example", path = "/2.png", status = 200, sleep_ms = 600},
		{host = "slow.example", path = "/3.png", status = 200, sleep_ms = 600},
		{host = "slow.example", path = "/4.png", status = 200, sleep_ms = 600},
		{host = "slow.example", path = "/5.png", status = 200, sleep_ms = 600},
		{host = "slow.example", path = "/6.png", status = 200, sleep_ms = 600},
		{host = "stuck.example", path = "/x.png", status = 200, sleep_ms = 3000},
	}

	// The main loop's call, for one frame.
	@(private = "file")
	hr_frame :: proc(h: ^Headless_Gpu, a: ^App, tab: ^Document) {
		place := Html_Place{&h.gfx, &h.text, 16, 1000, 700, 0.5, false}
		html_reader_frame(a, tab, time.tick_now(), &place)
	}

	// Open `src` as the product opens a file: frames until the whole shadow is in.
	@(private = "file")
	hr_open :: proc(h: ^Headless_Gpu, a: ^App, src, path: string, mode: Md_Mode) -> ^Document {
		tab := ht_tab(src, path)
		// As a file read from disk opens (doc_open): unedited. ht_tab builds the
		// dirty-restore kind of tab, whose images wait for the typing throttle.
		tab.modified = false
		tab.md_mode = mode
		for _ in 0 ..< 400 {
			hr_frame(h, a, tab)
			v := tab.html
			if v != nil && v.shadow != nil && !v.partial && v.job.th == nil && v.built_rev == tab.revision {break}
			time.sleep(2 * time.Millisecond)
		}
		return tab
	}

	// What the tab's pane shows, laid out whole (every block a scroll can bring
	// in): the notices' text, the actions' text, and the images drawn.
	@(private = "file")
	hr_page :: proc(h: ^Headless_Gpu, tab: ^Document) -> (notes: string, acts: []string, images: int) {
		s := md_pdoc(tab)
		if s == tab {return}
		d := md_dump_for_test(&h.gfx, &h.text, s, 16, 40, 960, 40, 100_000)
		sb := strings.builder_make(context.temp_allocator)
		ac := make([dynamic]string, context.temp_allocator)
		for b in d.blocks {
			for r in b.runs {
				if .Allow in r.style {append(&ac, r.text)} else {strings.write_string(&sb, r.text)}
			}
			strings.write_byte(&sb, '\n')
		}
		m := md_metrics(&h.text, 16)
		for p := 0; p < len(s.html_out.md); {
			l := md_layout_ensure_for_test(&h.gfx, &h.text, s, &m, p, 920)
			if l == nil || l.next <= p {break}
			if l.img_key != "" && !l.img_wait {images += 1}
			p = l.next
		}
		return strings.to_string(sb), ac[:], images
	}

	@(private = "file")
	hr_asked_has :: proc(want: string) -> bool {
		sync.mutex_lock(&g_hr.mu)
		defer sync.mutex_unlock(&g_hr.mu)
		for s in g_hr.asked {if s == want {return true}}
		return false
	}

	@(private = "file")
	hr_consent_cases :: proc(bad: ^int, h: ^Headless_Gpu) {
		fmt.println("-- T8: in Ask nothing reaches the network --")
		hr_reset(HR_CONSENT_ROUTES[:])
		was := ht_reader_on(bad)
		defer FILE_TYPES[.Html].reader = was
		a: App
		menu_init(&a.menu)
		a.settings = settings_default()
		defer app_destroy(&a)
		hr_frame(h, &a, nil) // the Setting mirrored (Ask)
		PATH :: "C:\\nowhere\\consent.html"
		q0, t0 := html_net_queued, html_net_threads
		tab := hr_open(h, &a, HR_PAGE, PATH, .Split)
		app_activate(&a, app_add(&a, tab)) // app_destroy closes it
		notes, acts, imgs := "", []string{}, 0
		for mode in ([]Md_Mode{.Split, .Preview, .Split}) {
			tab.md_mode = mode
			for _ in 0 ..< 3 {
				hr_frame(h, &a, tab)
				notes, acts, imgs = hr_page(h, tab)
			}
		}
		// A session restore opens the file again, in its saved view.
		again := hr_open(h, &a, HR_PAGE, PATH, .Preview)
		hr_page(h, again)
		ht_tab_close(again)
		html_net_settle(100)
		hr_chk(bad, html_net_queued == q0 && html_net_threads == 0 && t0 == 0 && hr_hops() == 0, fmt.tprintf("open, Split, Read, a restore, the page laid out whole: 0 fetches queued, 0 worker threads, 0 hops, so no name resolved (%d queued, %d threads, %d hops)", html_net_queued - q0, html_net_threads, hr_hops()))
		WANT_ACT :: "Show all images from the internet in this file (3 sites)"
		all_act := len(acts) == 5
		for x in acts {all_act = all_act && x == WANT_ACT}
		hr_chk(bad, all_act && imgs == 0, fmt.tprintf("each of the 5 images is a placeholder with ONE action, %q (%v, %d images)", WANT_ACT, acts, imgs))
		hr_chk(bad, strings.contains(notes, "Image from img.example.com: a \n") && strings.contains(notes, "Image from cdn.example.org: c \n"), "its text: host and alt, \"Image from img.example.com: a\"")
		hr_chk(bad, strings.contains(notes, "Image from xn--bcher-kva.example: i \n") && !strings.contains(notes, "bücher"), "an IDN host is shown as punycode (xn--bcher-kva.example), never as Unicode")
		hr_chk(bad, html_remote_offer(tab), "the palette offers Show Images from the Internet on this tab")

		fmt.println("-- T8: allowed: one fetch per URL, the raw URL on the wire --")
		t: plat.Text
		command_dispatch(.Html_Show_Remote_Images, {}, &a, nil, &t, 10) // the palette's route
		hr_chk(bad, tab.html.remote_ok && !html_remote_offer(tab), fmt.tprintf("the palette command allows the tab, and is no longer offered (%v)", tab.html.remote_ok))
		hr_frame(h, &a, tab)
		notes, acts, imgs = hr_page(h, tab)
		hr_chk(bad, strings.contains(notes, "Loading image from img.example.com…") && len(acts) == 0, fmt.tprintf("while they download: \"Loading image from img.example.com…\", no action (%v)", acts))
		settled := html_net_settle(5000)
		hr_chk(bad, settled && hr_hops() == 4 && html_net_queued - q0 == 4, fmt.tprintf("5 images, 4 URLs: 4 hops, 4 queued (%d hops, %d queued)", hr_hops(), html_net_queued - q0))
		hr_chk(bad, hr_asked_has("img.example.com /b%2Fc.png") && !hr_asked_has("img.example.com /b/c.png"), "the hop is asked for /b%2Fc.png as written, not the decoded /b/c.png")
		hr_chk(bad, hr_asked_has("xn--bcher-kva.example /x.png"), "the IDN host is asked for by its ASCII name")
		// Three turns are enough on a PC that is not busy; the decoder has threads of its
		// own, and on a busy one it gets up to 10 s.
		t_img := time.tick_now()
		for turn := 0; turn < 3 || (imgs != 4 && time.duration_seconds(time.tick_since(t_img)) < 10); turn += 1 {
			ht_settle(&h.gfx)
			hr_frame(h, &a, tab)
			notes, acts, imgs = hr_page(h, tab)
			if turn >= 3 {time.sleep(20 * time.Millisecond)}
		}
		hr_chk(bad, imgs == 4, fmt.tprintf("the 4 images that downloaded are drawn (%d)", imgs))
		hr_chk(bad, strings.contains(notes, "Could not load the image from cdn.example.org. ") && len(acts) == 1 && acts[0] == "Try again", fmt.tprintf("the failed one: \"Could not load the image from cdn.example.org.\" and \"Try again\" (%v)", acts))

		// Try again: the action's own hit, through html_act_do -- exactly one hop.
		h0 := hr_hops()
		retry: Md_Link_Hit
		for x in md_preview_links(&h.gfx, &h.text, md_pdoc(tab), 16, 1000, 700, 0.5) {if x.action == .Retry {retry = x}}
		html_act_do(tab, retry)
		for _ in 0 ..< 3 {
			hr_frame(h, &a, tab)
			hr_page(h, tab)
			html_net_settle(5000)
		}
		notes, acts, _ = hr_page(h, tab)
		hr_chk(bad, retry.action == .Retry && hr_hops() == h0 + 1 && len(acts) == 1 && acts[0] == "Try again", fmt.tprintf("Try again: exactly one more hop, and it fails again (%d hops)", hr_hops() - h0))

		fmt.println("-- T8: per tab, for the session --")
		{
			h1 := hr_hops()
			two := hr_open(h, &a, HR_PAGE, PATH, .Preview)
			_, acts2, _ := hr_page(h, two)
			hr_chk(bad, len(acts2) == 5 && !two.html.remote_ok, fmt.tprintf("a second tab on the same file asks again (%d actions)", len(acts2)))
			html_allow(two)
			for _ in 0 ..< 3 {
				ht_settle(&h.gfx)
				hr_frame(h, &a, two)
				hr_page(h, two)
			}
			_, _, imgs2 := hr_page(h, two)
			hr_chk(bad, hr_hops() == h1 && imgs2 == 4, fmt.tprintf("allowed, it loads from the cache: 0 hops (%d), %d images", hr_hops() - h1, imgs2))
			ht_tab_close(two)
		}
		{
			// A reload keeps the consent: the carry is the product's.
			c := doc_reload_carry_take(tab)
			re := ht_tab(HR_PAGE, PATH)
			doc_reload_carry_put(re, &c)
			hr_chk(bad, re.html != nil && re.html.remote_ok, "a reload of the file keeps the tab's consent")
			ht_tab_close(re)
			// A change of type drops it: the view goes with the reader.
			doc_type_set(tab, .Plain, .User)
			gone := tab.html == nil
			doc_type_set(tab, .Html, .User)
			tab.md_mode = .Split // the type change may have left the view
			for _ in 0 ..< 200 {
				hr_frame(h, &a, tab)
				if tab.html != nil && tab.html.shadow != nil && tab.html.job.th == nil {break}
				time.sleep(2 * time.Millisecond)
			}
			hr_chk(bad, gone && tab.html != nil && !tab.html.remote_ok && html_remote_offer(tab), fmt.tprintf("a change of file type drops it (view freed %v; back to HTML it asks again: view %v, offered %v)", gone, tab.html != nil, html_remote_offer(tab)))
		}

		fmt.println("-- T8: typing in Split: no fetch per keystroke --")
		{
			hr_reset(HR_CONSENT_ROUTES[:])
			a.settings.html_remote_images = true
			typ := hr_open(h, &a, "<p>x</p>", "C:\\nowhere\\typing.html", .Split)
			full := `<p>x</p><img src="https://img.example.com/photo.png" alt="p">`
			from := strings.index(full, "https://") + len("https://i")
			to := strings.index(full, ".png") + len(".png")
			typ.modified = true // an edited buffer: the throttle applies
			for k := from; k <= to; k += 1 {
				out := html_out_new()
				page := transmute([]u8)strings.concatenate({full[:k], `">`}, context.temp_allocator)
				base.html_to_md(base.html_source_bytes(&page), {}, nil, out)
				html_view_swap(typ, out, {rev = typ.revision, at = time.tick_now()})
				hr_frame(h, &a, typ)
				hr_page(h, typ)
			}
			html_net_settle(200)
			hr_chk(bad, hr_hops() == 0, fmt.tprintf("%d keystrokes of a URL, each converted and laid out with Load on: 0 hops (%d)", to - from + 1, hr_hops()))
			ms, wok := html_view_wait_ms(typ, time.tick_now())
			hr_chk(bad, wok && ms > 0 && ms <= 1000, fmt.tprintf("the frame loop is woken when the last URL has stood 1 s (%d ms, %v)", ms, wok))
			start := time.tick_now()
			for time.duration_milliseconds(time.tick_since(start)) < 1300 {
				hr_frame(h, &a, typ)
				hr_page(h, typ)
				time.sleep(50 * time.Millisecond)
			}
			html_net_settle(5000)
			hr_chk(bad, hr_hops() == 1 && hr_asked_has("img.example.com /photo.png"), fmt.tprintf("...after 1 s unchanged: one hop, for the finished URL (%d)", hr_hops()))
			ht_tab_close(typ)
		}

		fmt.println("-- T8: the Setting --")
		{
			h1 := hr_hops()
			ld := hr_open(h, &a, `<img src="https://img.example.com/load.png" alt="l">`, "C:\\nowhere\\load.html", .Preview)
			for _ in 0 ..< 3 {hr_frame(h, &a, ld);hr_page(h, ld);html_net_settle(5000)}
			hr_chk(bad, hr_hops() == h1 + 1 && !ld.html.remote_ok, fmt.tprintf("Load: a page's images load with no click (%d hop)", hr_hops() - h1))
			ht_tab_close(ld)
			a.settings.html_remote_images = false
			fl := hr_open(h, &a, `<img src="https://img.example.com/flip.png" alt="f">`, "C:\\nowhere\\flip.html", .Preview)
			for _ in 0 ..< 3 {hr_frame(h, &a, fl);hr_page(h, fl)}
			html_net_settle(200)
			h2 := hr_hops()
			a.settings.html_remote_images = true
			hr_frame(h, &a, fl) // ONE frame
			hr_page(h, fl)
			html_net_settle(5000)
			hr_chk(bad, h2 == h1 + 1 && hr_hops() == h2 + 1, fmt.tprintf("Ask -> Load applies at once to an open tab: its placeholder fetches on the next frame (%d, %d)", h2 - h1 - 1, hr_hops() - h2))
			a.settings.html_remote_images = false
			hr_frame(h, &a, fl)
			ht_tab_close(fl)
		}
		html_net_settle(5000)
		html_net_clear() // the cases after this one start from empty caches
	}

	// Every type, every view, and a page of remote images, twice. (1) The table with
	// NO type in the HTML reader (the dark build's; test-only now) and the Setting
	// at Load, the worst case: nothing is queued, no worker starts, no hop. (2) The
	// shipped table (T9) and the default Ask: the Html views exist, and still
	// nothing is queued, no worker starts, no hop.
	@(private = "file")
	hr_dark_product_cases :: proc(bad: ^int, h: ^Headless_Gpu) {
		fmt.println("-- no fetch without consent: a table with no reader at Load, and the shipped table at Ask --")
		hr_chk(bad, FILE_TYPES[.Html].reader == .Html, "FILE_TYPES[.Html].reader is Html (the shipped table)")
		hr_dark_pass(bad, h, .None, true)
		hr_dark_pass(bad, h, .Html, false)
	}

	@(private = "file")
	hr_dark_pass :: proc(bad: ^int, h: ^Headless_Gpu, reader: Reader_Kind, load: bool) {
		FILE_TYPES[.Html].reader = reader
		defer FILE_TYPES[.Html].reader = .Html
		a: App
		a.settings = settings_default()
		a.settings.html_remote_images = load
		q0, t0, h0 := html_net_queued, html_net_threads, hr_hops()
		views := 0
		for ft in File_Type {
			for mode in Md_Mode {
				tab := ht_tab(HR_PAGE, "C:\\nowhere\\dark.html")
				tab.modified = false // as opened from disk: a reader would fetch at once
				doc_type_set(tab, ft, .User)
				tab.md_mode = mode
				for _ in 0 ..< 3 {
					hr_frame(h, &a, tab)
					hr_page(h, tab)
					if md_pdoc(tab) == tab {md_dump_for_test(&h.gfx, &h.text, tab, 16, 40, 960, 40, 100_000)}
				}
				if tab.html != nil {views += 1}
				ht_tab_close(tab)
			}
		}
		html_net_settle(100)
		want_views := 0 if reader == .None else 2 // the Html type in Split and in Read
		hr_chk(bad, views == want_views && html_net_queued == q0 && html_net_threads == t0 && hr_hops() == h0, fmt.tprintf("reader %v, Setting %s: %d types x %d views: %d reader views (want %d), 0 queued, 0 threads started, 0 hops (%d, %d, %d)", reader, "Load" if load else "Ask", len(File_Type), len(Md_Mode), views, want_views, html_net_queued - q0, html_net_threads - t0, hr_hops() - h0))
		a.settings.html_remote_images = false
		hr_frame(h, &a, nil)
	}

	// Stopping: the last reader tab drops what is queued; the exit is bounded.
	@(private = "file")
	hr_stop_cases :: proc(bad: ^int, h: ^Headless_Gpu) {
		fmt.println("-- T8: stopping the workers --")
		hr_reset(HR_CONSENT_ROUTES[:])
		was := ht_reader_on(bad)
		defer FILE_TYPES[.Html].reader = was
		a: App
		a.settings = settings_default()
		a.settings.html_remote_images = true
		defer {a.settings.html_remote_images = false;hr_frame(h, &a, nil)}
		hr_chk(bad, g_html_views == 0, fmt.tprintf("no reader tab is open (%d)", g_html_views))
		sb := strings.builder_make(context.temp_allocator)
		for k in 1 ..= 6 {fmt.sbprintf(&sb, `<img src="https://slow.example/%d.png" alt="s%d">`, k, k)}
		tab := hr_open(h, &a, strings.to_string(sb), "C:\\nowhere\\slow.html", .Preview)
		hr_page(h, tab)
		_, _, _, pend := html_net_counts()
		time.sleep(100 * time.Millisecond) // the two workers are inside a hop
		ht_tab_close(tab)
		_, _, _, after := html_net_counts()
		time.sleep(1500 * time.Millisecond)
		html_net_settle(100)
		hr_chk(bad, pend == 6 && after == 0 && hr_hops() == 2, fmt.tprintf("the last reader tab closes with 6 fetches out: none left pending, only the 2 already in a hop ran (%d pending, %d after, %d hops)", pend, after, hr_hops()))
		// The two times below are of the wall clock, and on a busy PC a thread can stand
		// still for seconds. A slow exit is slow every time, a busy PC is not: so one of
		// a few tries has to be in time.
		TRIES :: 5
		ok, idle, tries, fresh := false, 0.0, 0, true
		for tries < TRIES && !(ok && idle < 200) {
			if tries > 0 { // fresh workers, with nothing left to do
				was_started := html_net_threads
				html_net_clear() // a picture that is known starts none
				html_net_want("https://img.example.com/a.png")
				html_net_settle(5000)
				fresh &&= html_net_threads == was_started + HTML_NET_WORKERS
			}
			tries += 1
			t0 := time.tick_now()
			ok = html_net_stop()
			idle = time.duration_milliseconds(time.tick_since(t0))
		}
		hr_chk(bad, fresh && ok && idle < 200, fmt.tprintf("the exit with nothing running: the workers return and are joined (%.0f ms, try %d)", idle, tries))
		// A fetch that will not end (the fake ignores the cancel; a real WinHTTP
		// phase can block like this): the exit waits HTML_NET_STOP_MS, no longer.
		gave_up, held, started := false, 0.0, true
		in_time :: proc(held: f64) -> bool {return held >= HTML_NET_STOP_MS - 50 && held < HTML_NET_STOP_MS + 400}
		tries = 0
		for tries < TRIES && !(gave_up && in_time(held)) {
			if tries > 0 { // the last one has returned, and its workers are gone
				time.sleep(3200 * time.Millisecond)
				html_net_stop()
				html_net_clear()
			}
			tries += 1
			th0 := html_net_threads
			html_net_want("https://stuck.example/x.png")
			time.sleep(100 * time.Millisecond)
			t1 := time.tick_now()
			gave_up = !html_net_stop()
			held = time.duration_milliseconds(time.tick_since(t1))
			started &&= html_net_threads == th0 + HTML_NET_WORKERS
		}
		hr_chk(bad, started && gave_up && in_time(held), fmt.tprintf("a hop that does not return: the exit gives up after %.0f ms, try %d (bound %d; the hard exit ends the rest)", held, tries, HTML_NET_STOP_MS))
		time.sleep(3200 * time.Millisecond)
		hr_chk(bad, html_net_stop(), "...and once it returns, the worker is joined")
		html_net_settle(100)
		html_net_clear()
	}

	// --- htmlplaceholdertest: the action is clicked where it is drawn -------------
	//
	// THE SEAM: the action's glyphs as the draw
	// placed them (md_dump's copy of shaped_draw's positions) against
	// md_preview_allow_at, the one producer the hand cursor, the click and the
	// release read. Half a pixel inside each end of each line of the action hits it;
	// half a pixel outside does not. Read and Split, wrapped and not, 100% and 150%.
	// Then the gesture: press and release on the same action does it; a release
	// anywhere else does nothing; a Ctrl+click does it at once and takes the press.
	html_placeholder_test_run :: proc() -> int {
		bad := 0
		base.log_init(.Error)
		was := ht_reader_on(&bad)
		defer FILE_TYPES[.Html].reader = was
		saved_hop := plat.g_http_hop
		plat.g_http_hop = hr_fake_hop
		defer plat.g_http_hop = saved_hop
		hr_reset(nil)
		defer {hr_reset(nil);delete(g_hr.asked)}
		W0, H0 :: 1200, 900
		h: Headless_Gpu
		if !headless_gpu_init(&h, W0, H0, "htmlplaceholdertest") {
			hr_chk(&bad, false, "an offscreen device came up")
			return bad
		}
		defer headless_gpu_destroy(&h)
		saved_theme, saved_scale, saved_col := g_theme, UI_SCALE, g_md_column
		g_theme, g_md_column = theme_dark(), .Full
		defer {g_theme, UI_SCALE, g_md_column = saved_theme, saved_scale, saved_col}
		a: App
		a.settings = settings_default()
		hr_frame(&h, &a, nil)
		page := `<p>intro</p><img src="https://img.example.com/one.png" alt="the first picture, whose description is long enough to wrap the line in a narrow pane"><p>between</p><img src="https://img.example.com/two.png" alt="two">`
		tab := hr_open(&h, &a, page, "C:\\nowhere\\placeholder.html", .Preview)
		defer ht_tab_close(tab)

		fmt.println("-- the seam: the action is hit where its glyphs are drawn --")
		cases, ok_cases, wrapped := 0, 0, 0
		first := ""
		for scale in ([]f32{1, 1.5}) {
			UI_SCALE = scale
			px := 16 * scale
			for mode in ([]Md_Mode{.Preview, .Split}) {
				tab.md_mode = mode
				for Wi in ([]int{360, 520, 800, 1200}) {
					W, H := f32(Wi) * scale, f32(700) * scale
					s := md_pdoc(tab)
					x0, x1, ytop, ybot, pok := md_pane_box(s, W, H, 0.5)
					if !pok {continue}
					d := md_dump_for_test(&h.gfx, &h.text, s, px, x0, x1, ytop, ybot, true)
					for b in d.blocks {
						ai := -1
						for r, i in b.runs {if .Allow in r.style {ai = i}}
						if ai < 0 {continue}
						cases += 1
						// The action's glyphs, by line (glyph y is its line's middle).
						// A space that ends a wrapped line is given no advance by the dump (its
						// line box stops before it) but the shaper laid it out at its own width,
						// which is what the box -- and so the hit -- spans. Its drawn extent is
						// the width of the action's other spaces.
						Line :: struct {
							y, l, r: f32,
						}
						lines := make([dynamic]Line, context.temp_allocator)
						space := f32(0)
						for g in b.glyphs {if g.span == ai && g.r == ' ' {space = max(space, g.adv)}}
						for g in b.glyphs {
							if g.span != ai {continue}
							adv := g.adv
							if g.r == ' ' && adv == 0 {adv = space}
							k := -1
							for ln, j in lines {if ln.y == g.y {k = j}}
							if k < 0 {append(&lines, Line{g.y, g.x, g.x + adv})} else {
								lines[k].l = min(lines[k].l, g.x)
								lines[k].r = max(lines[k].r, g.x + adv)
							}
						}
						if len(lines) > 1 {wrapped += 1}
						good := len(lines) > 0
						for ln in lines {
							at :: proc(h: ^Headless_Gpu, s: ^Document, px, W, H, x, y: f32) -> bool {
								hit, ok := md_preview_allow_at(&h.gfx, &h.text, s, px, W, H, 0.5, x, y)
								return ok && hit.action == .Allow
							}
							in_l, in_r := at(&h, s, px, W, H, ln.l + 0.5, ln.y), at(&h, s, px, W, H, ln.r - 0.5, ln.y)
							out_l, out_r := at(&h, s, px, W, H, ln.l - 0.5, ln.y), at(&h, s, px, W, H, ln.r + 0.5, ln.y)
							out_top, out_bot := at(&h, s, px, W, H, (ln.l + ln.r) * 0.5, b.y - 0.5), at(&h, s, px, W, H, (ln.l + ln.r) * 0.5, b.y + b.h + 0.5)
							if !in_l || !in_r || out_l || out_r || out_top || out_bot {
								good = false
								if first == "" {first = fmt.tprintf("%v %.0f%% %dpx: line y %.1f [%.1f, %.1f]: inside %v %v, outside %v %v, above/below %v %v", mode, scale * 100, Wi, ln.y, ln.l, ln.r, in_l, in_r, out_l, out_r, out_top, out_bot)}
							}
						}
						if good {ok_cases += 1}
					}
				}
			}
		}
		UI_SCALE = 1
		tab.md_mode = .Preview
		hr_chk(&bad, cases > 0 && ok_cases == cases && wrapped > 0, fmt.tprintf("%d of %d drawn actions (%d wrapped) are hit exactly where their glyphs are%s%s", ok_cases, cases, wrapped, " -- first: " if first != "" else "", first))
		hr_chk(&bad, hr_hops() == 0 && html_net_queued == 0, "no fetch: the test is about geometry")

		fmt.println("-- the gesture: press and release on the same action --")
		{
			W, H := f32(1000), f32(700)
			s := md_pdoc(tab)
			hits := make([dynamic]Md_Link_Hit, context.temp_allocator)
			for x in md_preview_links(&h.gfx, &h.text, s, 16, W, H, 0.5) {if x.action == .Allow {append(&hits, x)}}
			hr_chk(&bad, len(hits) >= 2 && hits[0].url != hits[len(hits) - 1].url, fmt.tprintf("two placeholders, two actions (%d)", len(hits)))
			if len(hits) >= 2 {
				c0 := hits[0].rect.pos + hits[0].rect.size * 0.5
				c1 := hits[len(hits) - 1].rect.pos + hits[len(hits) - 1].rect.size * 0.5
				win: plat.Window
				win.width, win.height = i32(W), i32(H)
				put :: proc(w: ^plat.Window, p: [2]f32, pressed, down: bool) {
					w.mouse_x, w.mouse_y = i32(p.x), i32(p.y)
					w.mouse_pressed, w.mouse_down = pressed, down
				}
				step :: proc(h: ^Headless_Gpu, w: ^plat.Window, tab: ^Document, ctrl := false) -> bool {return html_action_frame(&h.gfx, &h.text, w, tab, 16, 0.5, ctrl)}
				// Press on it, release somewhere else.
				put(&win, c0, true, true)
				p1 := step(&h, &win, tab)
				took := !win.mouse_pressed && g_html_act.on
				put(&win, {c0.x, c0.y + 200}, false, false)
				r1 := step(&h, &win, tab)
				hr_chk(&bad, took && !p1 && !r1 && !tab.html.remote_ok && !g_html_act.on, fmt.tprintf("a press on the action takes the press and does nothing yet; a release off it does nothing (took %v, acted %v %v)", took, p1, r1))
				// Press on one action, release on the other.
				put(&win, c0, true, true);step(&h, &win, tab)
				put(&win, c1, false, false)
				r2 := step(&h, &win, tab)
				hr_chk(&bad, !r2 && !tab.html.remote_ok, "pressed on one action and released on another: nothing")
				// A held button does nothing until it is let go.
				put(&win, c0, true, true);step(&h, &win, tab)
				put(&win, c0, false, true)
				held := step(&h, &win, tab)
				put(&win, c0, false, false)
				r3 := step(&h, &win, tab)
				hr_chk(&bad, !held && r3 && tab.html.remote_ok, fmt.tprintf("press and release on the same action: it is done on the release (held %v, released %v)", held, r3))
				tab.html.remote_ok = false
				g_md_img_gen += 1
				// Ctrl+click: at once, the press taken (main's Ctrl+click link path
				// never sees it), and no link is followed (the hit has no Link).
				put(&win, c0, true, true)
				cc := step(&h, &win, tab, true)
				hr_chk(&bad, cc && tab.html.remote_ok && !win.mouse_pressed && !win.mouse_down && hits[0].link.len == 0, fmt.tprintf("Ctrl+click on the action: done at once, the press taken, no link to follow (%v, pressed %v)", cc, win.mouse_pressed))
				tab.html.remote_ok = false
				g_md_img_gen += 1
				// A press anywhere else is not the action's.
				put(&win, {c0.x, c0.y + 200}, true, true)
				other := step(&h, &win, tab)
				hr_chk(&bad, !other && win.mouse_pressed && !g_html_act.on, "a press off the action is left for the rest of the frame")
			}
		}
		hr_chk(&bad, hr_hops() == 0, fmt.tprintf("still no fetch (the tab is shut before a frame lays it out again): %d hops", hr_hops()))
		return bad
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
		// First: they count the worker threads the process ever started (0 in Ask).
		hr_consent_cases(&bad, &gh)
		hr_dark_product_cases(&bad, &gh)
		hr_fetch_cases(&bad)
		hr_net_cases(&bad, &gh.gfx)
		hr_throttle_cases(&bad)
		hr_stop_cases(&bad, &gh)
		plat.g_http_hop = saved
		hr_listener_cases(&bad)
		hr_reset(nil)
		delete(g_hr.asked)
		return bad
	}
}
