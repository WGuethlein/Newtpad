// Layer: platform -- one bounded, blocking HTTPS GET, hand-declared over WinHTTP
// the way dwrite.odin hand-declares DirectWrite (Odin ships no WinHTTP bindings,
// and the dependency bar says hand-roll before adding a library).
//
// This is the first and only network surface in the product. It exists for the
// update check (program/update.odin) and is deliberately the smallest thing that
// works: HTTPS only, GET only, no cookies, no auth, no redirects, no request body,
// no caller-supplied headers. Anything a caller might want to add here is a new
// way for an untrusted server to steer us.
//
// **NEVER call this from the UI thread.** Every WinHTTP call below is synchronous.
// On a captive portal or a dead DNS the connect blocks for the full resolve +
// connect timeout, and on the UI thread that is a frozen window. the project rules's rule
// -- the main thread builds UI and handles input and nothing else -- is the whole
// reason update.odin runs this on a worker.
//
// Three properties are load-bearing and each has a failure mode behind it:
//
//   1. Every handle is closed on every path, errors included. A leaked session
//      handle leaks WinHTTP's per-session thread pool, and the process never gets
//      it back.
//   2. All four timeouts are set. WinHTTP's defaults are 60 s resolve / 60 s
//      connect / 30 s send / 30 s receive; a caller that joins this thread on
//      teardown would wait minutes for a portal that will never answer.
//   3. `max_bytes` is enforced *inside* the read loop, not checked after it. The
//      server decides how many bytes it sends; we decide how many we allocate.
package platform

import "base:intrinsics"
import "base:runtime"
import base "src:base"
import "core:strings"
import win "core:sys/windows"
import "core:time"

foreign import winhttp_lib "system:winhttp.lib"

HINTERNET :: rawptr

@(default_calling_convention = "system")
foreign winhttp_lib {
	WinHttpOpen :: proc(pszAgentW: win.wstring, dwAccessType: u32, pszProxyW: win.wstring, pszProxyBypassW: win.wstring, dwFlags: u32) -> HINTERNET ---
	WinHttpSetTimeouts :: proc(hInternet: HINTERNET, nResolveTimeout, nConnectTimeout, nSendTimeout, nReceiveTimeout: i32) -> win.BOOL ---
	WinHttpSetOption :: proc(hInternet: HINTERNET, dwOption: u32, lpBuffer: rawptr, dwBufferLength: u32) -> win.BOOL ---
	WinHttpConnect :: proc(hSession: HINTERNET, pswzServerName: win.wstring, nServerPort: u16, dwReserved: u32) -> HINTERNET ---
	WinHttpOpenRequest :: proc(hConnect: HINTERNET, pwszVerb, pwszObjectName, pwszVersion, pwszReferrer: win.wstring, ppwszAcceptTypes: [^]win.wstring, dwFlags: u32) -> HINTERNET ---
	WinHttpSendRequest :: proc(hRequest: HINTERNET, lpszHeaders: win.wstring, dwHeadersLength: u32, lpOptional: rawptr, dwOptionalLength, dwTotalLength: u32, dwContext: uintptr) -> win.BOOL ---
	WinHttpReceiveResponse :: proc(hRequest: HINTERNET, lpReserved: rawptr) -> win.BOOL ---
	WinHttpQueryHeaders :: proc(hRequest: HINTERNET, dwInfoLevel: u32, pwszName: win.wstring, lpBuffer: rawptr, lpdwBufferLength: ^u32, lpdwIndex: ^u32) -> win.BOOL ---
	WinHttpReadData :: proc(hRequest: HINTERNET, lpBuffer: rawptr, dwNumberOfBytesToRead: u32, lpdwNumberOfBytesRead: ^u32) -> win.BOOL ---
	WinHttpCloseHandle :: proc(hInternet: HINTERNET) -> win.BOOL ---
	WinHttpQueryDataAvailable :: proc(hRequest: HINTERNET, lpdwNumberOfBytesAvailable: ^u32) -> win.BOOL ---
	WinHttpSetStatusCallback :: proc(hInternet: HINTERNET, lpfnInternetCallback: Winhttp_Status_Callback, dwNotificationFlags: u32, dwReserved: uintptr) -> Winhttp_Status_Callback ---
}

// IdnToAscii (winnls.h). The SDK's import library for it is normaliz.lib --
// kernel32.lib does not list it (dumpbin /exports, SDK 10.0.28000, checked at T7).
// At run time normaliz.dll and kernel32.dll both resolve it to kernelbase.dll's
// export (GetProcAddress on this machine, Windows 11 26300), so the import costs
// one small DLL that forwards, not a second implementation.
foreign import normaliz_lib "system:normaliz.lib"

@(default_calling_convention = "system")
foreign normaliz_lib {
	IdnToAscii :: proc(dwFlags: u32, lpUnicodeCharStr: [^]u16, cchUnicodeChar: i32, lpASCIICharStr: [^]u16, cchASCIIChar: i32) -> i32 ---
}

Winhttp_Status_Callback :: #type proc "system" (hInternet: HINTERNET, dwContext: uintptr, dwInternetStatus: u32, lpvStatusInformation: rawptr, dwStatusInformationLength: u32)

// --- constants (winhttp.h; not in core:sys/windows) -------------------------

@(private = "file")
WINHTTP_ACCESS_TYPE_DEFAULT_PROXY :: 0
@(private = "file")
WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY :: 4 // Win 8.1+; honors WPAD/system proxy
@(private = "file")
WINHTTP_FLAG_SECURE :: 0x0080_0000
@(private = "file")
WINHTTP_DEFAULT_HTTPS_PORT :: u16(443)
@(private = "file")
WINHTTP_OPTION_DISABLE_FEATURE :: 63
@(private = "file")
WINHTTP_DISABLE_COOKIES :: 0x0000_0001
@(private = "file")
WINHTTP_DISABLE_REDIRECTS :: 0x0000_0002
@(private = "file")
WINHTTP_DISABLE_AUTHENTICATION :: 0x0000_0004
@(private = "file")
WINHTTP_QUERY_STATUS_CODE :: 19
@(private = "file")
WINHTTP_QUERY_FLAG_NUMBER :: 0x2000_0000
@(private = "file")
ERROR_WINHTTP_TIMEOUT :: 12002
@(private = "file")
WINHTTP_DISABLE_KEEP_ALIVE :: 0x0000_0008
@(private = "file")
WINHTTP_CALLBACK_STATUS_CONNECTED_TO_SERVER :: 0x0000_0008
@(private = "file")
WINHTTP_CALLBACK_FLAG_CONNECTED_TO_SERVER :: 0x0000_0008
@(private = "file")
WINHTTP_QUERY_LOCATION :: 33
@(private = "file")
IDN_USE_STD3_ASCII_RULES :: 0x02

// The User-Agent. GitHub's API rejects a request without one outright (403), so
// this is not decoration. It names the product and nothing else -- no machine id,
// no user, no OS build. The privacy rule for the update check is that a plain GET
// carries no identifying information, and the User-Agent is the one header we
// choose, so it is the one that has to be checked.
HTTP_USER_AGENT :: "Newtpad"

Http_Result :: enum u8 {
	Ok, // 2xx and the whole body fit in max_bytes
	Network, // could not resolve/connect/send/read, or a bad argument
	Timeout, // one of the four WinHTTP timeouts elapsed
	Too_Large, // the response exceeded max_bytes; nothing is returned
	Bad_Status, // the request completed but the status was not 2xx
}

// The read-loop accumulator, split out so the size cap can be tested without a
// socket. `http_get`'s loop does nothing to the body except call push() on each
// chunk WinHttpReadData hands back, so exercising push() directly exercises the
// real cap -- see `httptest`.
Http_Sink :: struct {
	buf:  [dynamic]u8,
	max:  int,
	over: bool, // the cap was exceeded; buf is abandoned
}

// Append `chunk`, refusing to grow past `max`. Returns false once the cap would
// be exceeded, and does NOT append the chunk that would have broken it -- the
// point of the cap is that the process never allocates more than the caller
// allowed, whatever the server claims its Content-Length is. Once `over` is set
// it stays set: a later, smaller chunk must not be able to un-refuse the response.
http_sink_push :: proc(s: ^Http_Sink, chunk: []u8) -> bool {
	if s.over {return false}
	if len(s.buf) + len(chunk) > s.max {
		s.over = true
		return false
	}
	append(&s.buf, ..chunk)
	return true
}

// A host we are willing to hand to WinHttpConnect. Printable ASCII only, and
// none of the characters that would let a caller smuggle a port, a path, a
// userinfo section or a second host into what is supposed to be a bare hostname.
// `http_get` is not given a URL to parse, so this is the whole of the input
// validation -- and it is what stops a hostname assembled from a response
// somewhere upstream from redirecting the request.
http_host_ok :: proc(host: string) -> bool {
	if len(host) == 0 || len(host) > 253 {return false}
	for i in 0 ..< len(host) {
		c := host[i]
		if c <= 0x20 || c >= 0x7F {return false}
		switch c {
		case '/', '\\', ':', '?', '#', '@', '[', ']', '%', '"', '\'':
			return false
		}
	}
	return true
}

// A path we are willing to put on the request line. Printable ASCII, must start
// with '/', and no space/CR/LF -- a newline here is request splitting.
http_path_ok :: proc(path: string) -> bool {
	if len(path) == 0 || path[0] != '/' || len(path) > 2048 {return false}
	for i in 0 ..< len(path) {
		c := path[i]
		if c <= 0x20 || c >= 0x7F {return false}
	}
	return true
}

// Classify a WinHTTP GetLastError. Pure, so the mapping is testable without
// provoking a real network failure.
http_result_for_error :: proc(err: u32) -> Http_Result {
	return .Timeout if err == ERROR_WINHTTP_TIMEOUT else .Network
}

// 2xx is the only success. Everything else -- a 301 we refused to follow, a 403
// for a missing User-Agent, a 404, a 500 -- is Bad_Status, and the caller's job
// is to treat that as "could not check" rather than as an answer.
http_result_for_status :: proc(status: int) -> Http_Result {
	return .Ok if status >= 200 && status < 300 else .Bad_Status
}

// UTF-8 -> a NUL-terminated wide string in a caller-supplied stack buffer.
// Deliberately not win.utf8_to_wstring: that allocates, and this runs on a
// worker thread whose temp arena is never reset between calls. ASCII-only is not
// a limitation here -- http_host_ok/http_path_ok already reject everything else,
// and an IDN host would have to arrive punycoded anyway.
@(private = "file")
ascii_wide :: proc(s: string, out: []u16) -> (win.wstring, bool) {
	if len(s) + 1 > len(out) {return nil, false}
	for i in 0 ..< len(s) {
		c := s[i]
		if c < 0x20 || c > 0x7E {return nil, false}
		out[i] = u16(c)
	}
	out[len(s)] = 0
	return cast(win.wstring)raw_data(out), true
}

// Blocking HTTPS GET of `https://<host><path>`. Caller owns `body` and frees it
// with `delete(body, allocator)`; it is nil on every non-.Ok result.
//
// `timeout_ms` is applied to each of WinHTTP's four phases separately (resolve,
// connect, send, receive), so it bounds each stage rather than the whole call.
// A caller that joins this thread should size it accordingly.
//
// NEVER call from the UI thread. See the file header.
http_get :: proc(
	host, path: string,
	max_bytes: int,
	timeout_ms: int,
	allocator := context.allocator,
) -> (
	body: []u8,
	status: int,
	res: Http_Result,
) {
	// Bad arguments are .Network rather than a distinct result: every caller's
	// only sensible response to any non-.Ok is "could not check", and adding a
	// fifth enumerator would invite someone to treat one of them as recoverable.
	if !http_host_ok(host) || !http_path_ok(path) || max_bytes <= 0 || timeout_ms <= 0 {
		base.log_warn("http: refusing malformed request host=%q path_len=%d", host, len(path))
		return nil, 0, .Network
	}
	// Driven (drive.odin): no network. Recorded in events.network, and answered
	// with a canned release whose tag (v0.0.0) is never newer than this build, so
	// the one caller -- the update check -- reports "up to date" and never goes
	// on to offer the releases page.
	when NEWTPAD_TESTS {
		if g_drive.on {
			drive_event(.Network, "http_get", strings.concatenate({host, path}, context.temp_allocator), "canned-no-update")
			canned := `{"tag_name":"v0.0.0"}`
			body = make([]u8, len(canned), allocator)
			copy(body, canned)
			return body, 200, .Ok
		}
		if drive_trip("http_get") {return nil, 0, .Network}
	}

	whost: [256]u16
	wpath: [2049]u16
	wagent: [64]u16
	hw, hok := ascii_wide(host, whost[:])
	pw, pok := ascii_wide(path, wpath[:])
	aw, aok := ascii_wide(HTTP_USER_AGENT, wagent[:])
	if !hok || !pok || !aok {return nil, 0, .Network}

	// Handles are closed in reverse order of acquisition on EVERY exit below,
	// including the error returns -- `defer` is what makes that true without a
	// goto ladder, and a missed close here leaks WinHTTP's thread pool for the
	// life of the process.
	session := WinHttpOpen(aw, WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, nil, nil, 0)
	if session == nil {
		// AUTOMATIC_PROXY needs Win 8.1. Fall back rather than tell the user their
		// network is broken when it is only an old OS.
		session = WinHttpOpen(aw, WINHTTP_ACCESS_TYPE_DEFAULT_PROXY, nil, nil, 0)
	}
	if session == nil {
		return nil, 0, http_result_for_error(u32(win.GetLastError()))
	}
	defer WinHttpCloseHandle(session)

	// Both timeouts, and the other two. Set on the session so every handle
	// derived from it inherits them; this is the single call that stops a dead
	// DNS from parking the worker for a minute per phase.
	t := i32(timeout_ms)
	WinHttpSetTimeouts(session, t, t, t, t)

	// No cookies, no credentials, no redirects. Refusing redirects outright is
	// stricter than "no cross-host redirects" and fails closed: a redirect
	// surfaces as a 3xx -> .Bad_Status -> "could not check", which is the right
	// answer when the endpoint has moved somewhere we did not agree to go.
	feat := u32(WINHTTP_DISABLE_COOKIES | WINHTTP_DISABLE_REDIRECTS | WINHTTP_DISABLE_AUTHENTICATION)
	WinHttpSetOption(session, WINHTTP_OPTION_DISABLE_FEATURE, &feat, size_of(feat))

	conn := WinHttpConnect(session, hw, WINHTTP_DEFAULT_HTTPS_PORT, 0)
	if conn == nil {
		return nil, 0, http_result_for_error(u32(win.GetLastError()))
	}
	defer WinHttpCloseHandle(conn)

	// WINHTTP_FLAG_SECURE is what makes this HTTPS; without it the same port
	// would be spoken to in plaintext. There is no code path here that omits it.
	req := WinHttpOpenRequest(conn, win.L("GET"), pw, nil, nil, nil, WINHTTP_FLAG_SECURE)
	if req == nil {
		return nil, 0, http_result_for_error(u32(win.GetLastError()))
	}
	defer WinHttpCloseHandle(req)

	// THIS is the call that does the work, and the earlier session-level one does
	// not: WINHTTP_OPTION_DISABLE_FEATURE is documented request-level only, so
	// setting it on the session handle silently fails. The pair used to be
	// commented the other way round — as if the session set it and this merely
	// restated it locally — which would have invited someone to delete the one
	// that works and keep the one that does nothing. Behavior was always right;
	// the comment was backwards. (Batch 11 whole-branch review.)
	WinHttpSetOption(req, WINHTTP_OPTION_DISABLE_FEATURE, &feat, size_of(feat))

	// No additional headers, no body. The User-Agent rides on the session agent
	// string, which is where WinHTTP puts it.
	if WinHttpSendRequest(req, nil, 0, nil, 0, 0, 0) == win.FALSE {
		return nil, 0, http_result_for_error(u32(win.GetLastError()))
	}
	if WinHttpReceiveResponse(req, nil) == win.FALSE {
		return nil, 0, http_result_for_error(u32(win.GetLastError()))
	}

	code: u32
	code_len := u32(size_of(code))
	if WinHttpQueryHeaders(req, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER, nil, &code, &code_len, nil) == win.FALSE {
		return nil, 0, http_result_for_error(u32(win.GetLastError()))
	}
	status = int(code)
	if r := http_result_for_status(status); r != .Ok {
		base.log_warn("http: %s%s -> HTTP %d", host, path, status)
		return nil, status, r
	}

	sink := Http_Sink {
		buf = make([dynamic]u8, 0, min(max_bytes, 16 * 1024), allocator),
		max = max_bytes,
	}
	chunk: [8 * 1024]u8
	for {
		n: u32
		if WinHttpReadData(req, raw_data(chunk[:]), u32(len(chunk)), &n) == win.FALSE {
			delete(sink.buf)
			return nil, status, http_result_for_error(u32(win.GetLastError()))
		}
		if n == 0 {break} // end of response
		// The cap is applied HERE, before the bytes are kept -- not to the
		// finished buffer. A server that streams gigabytes gets refused after one
		// chunk past the limit instead of after we have allocated all of it.
		if !http_sink_push(&sink, chunk[:n]) {
			delete(sink.buf)
			base.log_warn("http: %s%s exceeded %d bytes; refused", host, path, max_bytes)
			return nil, status, .Too_Large
		}
	}

	base.log_info("http: %s%s -> HTTP %d, %d bytes", host, path, status, len(sink.buf))
	return sink.buf[:], status, .Ok
}

// --- the HTML reader's image fetch (HTML reader spec §6.2, T7) ----------------
//
// Two procedures, split so a test can replace the network and keep the policy:
//
//   http_hop    ONE request: connect, check the peer address, send, read. The only
//               procedure here that touches WinHTTP for an image.
//   http_fetch  THE POLICY: the URL's scheme, port and host (before any DNS), the
//               redirects (each one re-checked from the start), the wall deadline.
//               It calls the hop through g_http_hop in a test build, so a test mode
//               replaces one hop and runs the real policy (review #15).
//
// What one request sends, and nothing else: `GET <path> HTTP/1.1`, `Host`, the
// session's `User-Agent: Newtpad`, the fixed HTTP_IMG_ACCEPT, and WinHTTP's own
// `Connection: Close` (keep-alive is off, see THE PEER CHECK). No cookies, no
// credentials, no Referer, no Accept-Encoding; the request handle disables
// cookies, authentication, redirects and keep-alive, and a failure to set that
// refuses the hop. WinHTTP has no response cache (WinINet's INetCache is not
// used): nothing is written to disk. htmlremotetest records the bytes a local
// listener receives, which is how this list was checked.
//
// THE PEER CHECK (review #11). WinHTTP calls the status callback with
// CONNECTED_TO_SERVER and the peer's address once the TCP connection is up. If
// that address is inward (base.peer_is_inward) the callback closes the request
// handle, and the send fails. htmlremotetest shows, against a listener on
// 127.0.0.1, that the listener then receives NO byte -- no request line, and over
// TLS no ClientHello either: the callback runs before WinHTTP writes anything to
// the socket. Keep-alive is off so every hop makes its own connection, and the
// callback fires on every hop; a hop whose request went out with no callback is
// refused anyway (fail closed). Behind a proxy the connected address is the
// proxy's, so a proxy on a private address refuses every image (fail closed).

HTTP_IMG_ACCEPT :: "Accept: image/png,image/jpeg,image/gif,image/webp;q=0.9,*/*;q=0.1"
HTTP_PHASE_MS :: 5000 // each WinHTTP phase: resolve, connect, send, receive
HTTP_MAX_REDIRECTS :: 3
HTTP_URL_MAX :: 4096

Http_Refusal :: enum u8 {
	None,
	Bad_Url, // not a URL this fetch sends: another scheme, a bad host or path
	Not_Https, // http://, first or after a redirect
	Local, // a port other than 443, a local or dotless name, an IP literal, an inward peer
	Redirects, // more than HTTP_MAX_REDIRECTS
}

// One WinHTTP session (its proxy settings and connection pool), reused by a
// worker for all its hops. Opaque above this layer.
Http_Session :: struct {
	h: HINTERNET,
}

Http_Request :: struct {
	host, path: string,
	max_bytes:  int,
	phase_ms:   int, // each WinHTTP phase
	deadline:   time.Tick, // the wall cap, checked between reads; zero: none
	cancel:     ^bool, // atomic; checked between reads
	session:    ^Http_Session, // nil: the hop opens and closes its own
	accept:     string, // the one Accept header; "" = HTTP_IMG_ACCEPT (the updater's downloads set their own)
}

Http_Hop :: struct {
	status:   int,
	res:      Http_Result,
	location: string, // OWNED: a redirect's Location, else ""
	body:     []u8, // OWNED: nil unless res == .Ok
	peer_ok:  bool, // false: the connected peer was inward (or unchecked), and nothing was used
	refused:  Http_Refusal, // http_fetch's policy said no; res is .Network then
	hops:     int, // http_fetch: the hops it made
}

Http_Hop_Proc :: #type proc(r: Http_Request, allocator: runtime.Allocator) -> Http_Hop

when NEWTPAD_TESTS {
	// A test mode may replace ONE HOP, never http_fetch (spec §6.2, review #15).
	g_http_hop: Http_Hop_Proc = http_hop
}

@(optimization_mode = "favor_size")
http_hop_free :: proc(h: ^Http_Hop, allocator := context.allocator) {
	delete(h.body, allocator)
	delete(h.location, allocator)
	h.body, h.location = nil, ""
}

@(optimization_mode = "favor_size")
http_session_open :: proc() -> (s: Http_Session, ok: bool) {
	wagent: [64]u16
	aw, _ := ascii_wide(HTTP_USER_AGENT, wagent[:])
	s.h = WinHttpOpen(aw, WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, nil, nil, 0)
	if s.h == nil {s.h = WinHttpOpen(aw, WINHTTP_ACCESS_TYPE_DEFAULT_PROXY, nil, nil, 0)}
	return s, s.h != nil
}

@(optimization_mode = "favor_size")
http_session_close :: proc(s: ^Http_Session) {
	if s.h != nil {WinHttpCloseHandle(s.h)}
	s.h = nil
}

@(private = "file")
Hop_Peer :: struct {
	req:    HINTERNET,
	check:  bool,
	seen:   bool, // the callback ran
	inward: bool,
	closed: bool, // the callback closed `req`
	addr:   [64]u8,
	n:      int,
}

// WinHTTP calls this on the hop's own thread, inside WinHttpSendRequest.
@(private = "file")
hop_peer_callback :: proc "system" (h: HINTERNET, ctx: uintptr, status: u32, info: rawptr, info_len: u32) {
	if status != WINHTTP_CALLBACK_STATUS_CONNECTED_TO_SERVER || ctx == 0 {return}
	context = runtime.default_context()
	p := (^Hop_Peer)(ctx)
	// The peer as a NUL-terminated wide string ("93.184.215.14", "2606:2800::1").
	w := ([^]u16)(info)
	p.n = 0
	for w != nil && p.n < len(p.addr) && u32(p.n) < info_len && w[p.n] != 0 {
		c := w[p.n]
		p.addr[p.n] = u8(c) if c < 0x80 else '?'
		p.n += 1
	}
	p.seen = true
	p.inward = base.peer_is_inward(string(p.addr[:p.n]))
	if p.check && p.inward {
		p.closed = true
		WinHttpCloseHandle(p.req)
	}
}

// ONE network hop to https://<host>:443<path>. Never from the UI thread.
http_hop :: proc(r: Http_Request, allocator: runtime.Allocator) -> Http_Hop {
	return hop_at(r, WINHTTP_DEFAULT_HTTPS_PORT, true, true, allocator)
}

@(private = "file")
@(optimization_mode = "favor_size")
hop_at :: proc(r: Http_Request, port: u16, secure, check: bool, allocator: runtime.Allocator) -> (h: Http_Hop) {
	h.res, h.peer_ok = .Network, true // nothing connected yet: nothing inward
	if !http_host_ok(r.host) || !http_path_ok(r.path) || r.max_bytes <= 0 || r.phase_ms <= 0 {return}
	when NEWTPAD_TESTS {
		// Driven (drive.odin): no network at all, recorded.
		if g_drive.on {
			drive_event(.Network, "http_fetch", strings.concatenate({r.host, r.path}, context.temp_allocator), "refused")
			return
		}
	}
	whost: [256]u16
	wpath: [2049]u16
	whead: [96]u16
	hw, hok := ascii_wide(r.host, whost[:])
	pw, pok := ascii_wide(r.path, wpath[:])
	aw, aok := ascii_wide(r.accept if r.accept != "" else HTTP_IMG_ACCEPT, whead[:])
	if !hok || !pok || !aok {return}

	own: Http_Session
	sess := r.session
	if sess == nil || sess.h == nil {
		ok: bool
		own, ok = http_session_open()
		if !ok {return}
		sess = &own
	}
	defer http_session_close(&own)
	conn := WinHttpConnect(sess.h, hw, port, 0)
	if conn == nil {
		h.res = http_result_for_error(u32(win.GetLastError()))
		return
	}
	defer WinHttpCloseHandle(conn)
	// No Referer (nil), no accept-type list (the header below is the one Accept).
	req := WinHttpOpenRequest(conn, win.L("GET"), pw, nil, nil, nil, WINHTTP_FLAG_SECURE if secure else 0)
	if req == nil {
		h.res = http_result_for_error(u32(win.GetLastError()))
		return
	}
	peer := Hop_Peer {
		req   = req,
		check = check,
	}
	defer if !peer.closed {WinHttpCloseHandle(req)}
	t := i32(r.phase_ms)
	WinHttpSetTimeouts(req, t, t, t, t)
	// On the REQUEST handle (http_get's comment: the session-level call does
	// nothing). Each of these is a promise the file header makes, so a failure to
	// set one refuses the hop rather than sending without it.
	feat := u32(WINHTTP_DISABLE_COOKIES | WINHTTP_DISABLE_REDIRECTS | WINHTTP_DISABLE_AUTHENTICATION | WINHTTP_DISABLE_KEEP_ALIVE)
	if WinHttpSetOption(req, WINHTTP_OPTION_DISABLE_FEATURE, &feat, size_of(feat)) == win.FALSE {return}
	prev := WinHttpSetStatusCallback(req, hop_peer_callback, WINHTTP_CALLBACK_FLAG_CONNECTED_TO_SERVER, 0)
	if transmute(uintptr)prev == ~uintptr(0) {return} // WINHTTP_INVALID_STATUS_CALLBACK
	sent := WinHttpSendRequest(req, aw, ~u32(0), nil, 0, 0, uintptr(&peer))
	err := u32(win.GetLastError())
	if check {
		if peer.inward {
			h.peer_ok = false
			base.log_warn("http: %s resolved to an inward address (%s); refused before the request", r.host, string(peer.addr[:peer.n]))
			return
		}
		if sent != win.FALSE && !peer.seen {
			// The request went out with no peer check: never use what comes back.
			h.peer_ok = false
			base.log_warn("http: %s: no peer address was reported; refused", r.host)
			return
		}
	}
	recv_ok := sent != win.FALSE && WinHttpReceiveResponse(req, nil) != win.FALSE
	if check && peer.inward {
		// A connection WinHTTP made again while receiving (it may retry a
		// dropped one): the callback refused that one too.
		h.peer_ok = false
		return
	}
	if !recv_ok {
		h.res = http_result_for_error(err if sent == win.FALSE else u32(win.GetLastError()))
		return
	}
	code: u32
	code_len := u32(size_of(code))
	if WinHttpQueryHeaders(req, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER, nil, &code, &code_len, nil) == win.FALSE {return}
	h.status = int(code)
	if h.res = http_result_for_status(h.status); h.res != .Ok {
		if http_is_redirect(h.status) {
			wloc: [HTTP_URL_MAX]u16
			ln := u32(size_of(wloc))
			if WinHttpQueryHeaders(req, WINHTTP_QUERY_LOCATION, nil, &wloc, &ln, nil) != win.FALSE {
				h.location, _ = win.utf16_to_utf8(wloc[:ln / 2], allocator)
			}
		}
		return
	}
	sink := Http_Sink {
		buf = make([dynamic]u8, 0, min(r.max_bytes, 16 * 1024), allocator),
		max = r.max_bytes,
	}
	chunk: [8 * 1024]u8
	for {
		// Between reads: the caller's cancel and the wall deadline. A server that
		// trickles a byte per phase would otherwise hold the worker indefinitely.
		if r.cancel != nil && intrinsics.atomic_load(r.cancel) {
			delete(sink.buf)
			h.res = .Network
			return
		}
		// One wait can still run a receive phase past the deadline: setting
		// WINHTTP_OPTION_RECEIVE_TIMEOUT mid-response did not shorten it (measured:
		// a 1 s deadline, 3 s phase, a byte at 2.5 s -> 2.5 s). So the worst case
		// for an image is the wall cap plus one phase, 15 + 5 s.
		if r.deadline != {} && time.tick_diff(r.deadline, time.tick_now()) > 0 {
			delete(sink.buf)
			h.res = .Timeout
			return
		}
		// In synchronous mode WinHttpReadData waits to FILL the buffer (measured: a
		// server sending a byte per 100 ms held one read for the whole body). Ask
		// what has arrived first, and read only that, so the checks above run as
		// often as data comes in.
		avail: u32
		if WinHttpQueryDataAvailable(req, &avail) == win.FALSE {
			delete(sink.buf)
			h.res = http_result_for_error(u32(win.GetLastError()))
			return
		}
		n: u32
		if avail > 0 && WinHttpReadData(req, raw_data(chunk[:]), min(avail, u32(len(chunk))), &n) == win.FALSE {
			delete(sink.buf)
			h.res = http_result_for_error(u32(win.GetLastError()))
			return
		}
		if n == 0 {break}
		if !http_sink_push(&sink, chunk[:n]) {
			delete(sink.buf)
			h.res = .Too_Large
			return
		}
	}
	h.body = sink.buf[:]
	return
}

http_is_redirect :: proc(status: int) -> bool {
	return status == 301 || status == 302 || status == 303 || status == 307 || status == 308
}

when NEWTPAD_TESTS {
	// The hop at another port, in plain HTTP, or with the peer check off: ONLY for
	// htmlremotetest's listener on 127.0.0.1. The product's one route is http_hop.
	http_hop_test :: proc(r: Http_Request, port: u16, secure, check: bool, allocator := context.allocator) -> Http_Hop {
		return hop_at(r, port, secure, check, allocator)
	}
}

@(private = "file")
@(optimization_mode = "favor_size")
lower_prefix :: proc(s, p: string) -> bool {
	if len(s) < len(p) {return false}
	for i in 0 ..< len(p) {
		c := s[i]
		if c >= 'A' && c <= 'Z' {c += 32}
		if c != p[i] {return false}
	}
	return true
}

// Split an https URL into the host WinHttpConnect is given and the path the
// request line carries, by the fetch's rules -- all BEFORE any DNS:
//
//   - https only (http:// is Not_Https); port 443 only (an empty port is 443);
//     userinfo dropped; an IPv6 literal is Local.
//   - a host with any non-ASCII byte goes through IdnToAscii, and the rules run on
//     the RESULT: fullwidth `ｌｏｃａｌｈｏｓｔ` or `１２７。０。０。１` is refused as what
//     it becomes. ASCII is lowercased.
//   - base.host_is_literal_or_local: localhost in every spelling, dotless names,
//     IPv4 in every inet_aton form.
//   - the path: the fragment dropped, `\` -> `/`, bytes outside printable ASCII
//     percent-encoded; then http_path_ok.
@(optimization_mode = "favor_size")
http_url_split :: proc(url: string, host_buf, path_buf: []u8) -> (host, path: string, why: Http_Refusal) {
	why = .Bad_Url
	if lower_prefix(url, "http://") {return "", "", .Not_Https}
	if !lower_prefix(url, "https://") {return}
	rest := url[8:]
	end := len(rest)
	for i in 0 ..< len(rest) {
		c := rest[i]
		if c == '/' || c == '?' || c == '#' || c == '\\' {end = i;break}
	}
	auth := rest[:end]
	if at := strings.last_index_byte(auth, '@'); at >= 0 {auth = auth[at + 1:]}
	if len(auth) > 0 && auth[0] == '[' {return "", "", .Local}
	hraw := auth
	if c := strings.last_index_byte(auth, ':'); c >= 0 {
		hraw = auth[:c]
		if port := auth[c + 1:]; port != "" && port != "443" {return "", "", .Local}
	}
	if len(hraw) == 0 || len(hraw) > len(host_buf) {return}
	ascii := true
	for i in 0 ..< len(hraw) {if hraw[i] >= 0x80 {ascii = false}}
	if ascii {
		for i in 0 ..< len(hraw) {
			c := hraw[i]
			host_buf[i] = c + 32 if c >= 'A' && c <= 'Z' else c
		}
		host = string(host_buf[:len(hraw)])
	} else {
		host = idn_to_ascii(hraw, host_buf)
		if host == "" {return}
	}
	if base.host_is_literal_or_local(host) {return "", "", .Local}
	if !http_host_ok(host) {return "", "", .Bad_Url}
	p := rest[end:]
	if k := strings.index_byte(p, '#'); k >= 0 {p = p[:k]}
	n := 0
	if len(p) == 0 || (p[0] != '/' && p[0] != '\\') {
		if len(path_buf) == 0 {return "", "", .Bad_Url}
		path_buf[0] = '/'
		n = 1
	}
	HEX := "0123456789ABCDEF"
	for i in 0 ..< len(p) {
		b := p[i]
		if n + 3 > len(path_buf) {return "", "", .Bad_Url}
		switch {
		case b == '\\':
			path_buf[n] = '/'
			n += 1
		case b <= 0x20 || b >= 0x7F:
			path_buf[n], path_buf[n + 1], path_buf[n + 2] = '%', HEX[b >> 4], HEX[b & 15]
			n += 3
		case:
			path_buf[n] = b
			n += 1
		}
	}
	path = string(path_buf[:n])
	if !http_path_ok(path) {return "", "", .Bad_Url}
	return host, path, .None
}

// A host as the HTML reader's placeholder names it (spec §6.4): the ASCII
// (punycode) form of a Unicode name, so a look-alike cannot pass for another
// site. A name Windows refuses is shown as written: the fetch refuses it too.
@(optimization_mode = "favor_size")
http_host_shown :: proc(h: string, allocator := context.temp_allocator) -> string {
	for i in 0 ..< len(h) {
		if h[i] < 0x80 {continue}
		buf := make([]u8, 256, allocator)
		if a := idn_to_ascii(h, buf); a != "" {return a}
		return h
	}
	return h
}

// UTF-8 host -> its ASCII (punycode) form, lowercased; "" when Windows refuses it.
@(private)
@(optimization_mode = "favor_size")
idn_to_ascii :: proc(h: string, out: []u8) -> string {
	w: [256]u16
	a: [256]u16
	n := win.MultiByteToWideChar(win.CP_UTF8, win.MB_ERR_INVALID_CHARS, raw_data(h), i32(len(h)), raw_data(w[:]), i32(len(w)))
	if n <= 0 {return ""}
	m := IdnToAscii(IDN_USE_STD3_ASCII_RULES, raw_data(w[:]), n, raw_data(a[:]), i32(len(a)))
	if m <= 0 || int(m) > len(out) {return ""}
	for i in 0 ..< int(m) {
		c := a[i]
		if c == 0 || c >= 0x80 {return ""}
		out[i] = u8(c) + 32 if c >= 'A' && c <= 'Z' else u8(c)
	}
	return string(out[:m])
}

// A redirect's Location against the URL it came from, into `out`; "" when it
// cannot be followed. Absolute URLs come back as they are (http_url_split then
// refuses http:// and every other scheme), `//host` is https, `/p` keeps the
// origin, `?q` keeps the path, anything else is relative to the path's folder.
@(optimization_mode = "favor_size")
http_url_join :: proc(cur, loc: string, out: []u8) -> string {
	loc := strings.trim(loc, " \t\r\n")
	if loc == "" {return ""}
	n := 0
	put :: proc(out: []u8, n: ^int, s: string) -> bool {
		if n^ + len(s) > len(out) {return false}
		copy(out[n^:], s)
		n^ += len(s)
		return true
	}
	// A scheme: letters (and + - .) and a `:` before any `/ ? #`.
	colon := strings.index_byte(loc, ':')
	stop := strings.index_any(loc, "/?#")
	if colon > 0 && (stop < 0 || colon < stop) {
		return string(out[:len(loc)]) if put(out, &n, loc) else ""
	}
	// The origin of `cur` (always https://host... here) and its path.
	auth_end := len(cur)
	for i in 8 ..< len(cur) {
		c := cur[i]
		if c == '/' || c == '?' || c == '#' || c == '\\' {auth_end = i;break}
	}
	switch {
	case len(loc) >= 2 && loc[0] == '/' && loc[1] == '/':
		if !put(out, &n, "https:") {return ""}
	case loc[0] == '/':
		if !put(out, &n, cur[:auth_end]) {return ""}
	case loc[0] == '?' || loc[0] == '#':
		q := strings.index_any(cur[auth_end:], "?#" if loc[0] == '?' else "#")
		if !put(out, &n, cur if q < 0 else cur[:auth_end + q]) {return ""}
	case:
		pe := strings.index_any(cur[auth_end:], "?#")
		p := cur[auth_end:] if pe < 0 else cur[auth_end:auth_end + pe]
		slash := strings.last_index_byte(p, '/')
		if !put(out, &n, cur[:auth_end]) || !put(out, &n, p[:slash + 1] if slash >= 0 else "/") {return ""}
	}
	return string(out[:n]) if put(out, &n, loc) else ""
}

// THE POLICY over one image URL: https on 443 to a public name, at most
// HTTP_MAX_REDIRECTS redirects, each target re-checked from the start (scheme,
// port, host rules, and the hop's peer check), the whole within `timeout_ms`.
// The hop's own cap holds the body to `max_bytes` inside its read loop. Caller
// frees with http_hop_free. Never from the UI thread.
@(optimization_mode = "favor_size")
http_fetch :: proc(url: string, max_bytes, timeout_ms: int, cancel: ^bool, session: ^Http_Session = nil, allocator := context.allocator, accept := "") -> (h: Http_Hop) {
	deadline := time.tick_add(time.tick_now(), time.Duration(timeout_ms) * time.Millisecond)
	cur_buf, next_buf: [HTTP_URL_MAX]u8
	hb: [256]u8
	pb: [2049]u8
	if len(url) > len(cur_buf) {return {res = .Network, refused = .Bad_Url}}
	copy(cur_buf[:], url)
	cur := string(cur_buf[:len(url)])
	for redirects := 0;; redirects += 1 {
		host, path, why := http_url_split(cur, hb[:], pb[:])
		if why != .None {return {res = .Network, refused = why, hops = redirects}}
		if cancel != nil && intrinsics.atomic_load(cancel) {return {res = .Network, hops = redirects}}
		left := time.duration_milliseconds(time.tick_diff(time.tick_now(), deadline))
		if left <= 0 {return {res = .Timeout, hops = redirects}}
		req := Http_Request{host, path, max_bytes, clamp(int(left), 1, HTTP_PHASE_MS), deadline, cancel, session, accept}
		when NEWTPAD_TESTS {h = g_http_hop(req, allocator)} else {h = http_hop(req, allocator)}
		h.hops = redirects + 1
		if !h.peer_ok {
			http_hop_free(&h, allocator)
			h.res, h.refused = .Network, .Local
			return
		}
		if len(h.body) > max_bytes {
			// The hop's read loop holds this; a hop that does not is refused here too.
			http_hop_free(&h, allocator)
			h.res = .Too_Large
			return
		}
		if !http_is_redirect(h.status) || h.location == "" {return}
		if redirects == HTTP_MAX_REDIRECTS {
			http_hop_free(&h, allocator)
			h.res, h.refused = .Network, .Redirects
			return
		}
		next := http_url_join(cur, h.location, next_buf[:])
		http_hop_free(&h, allocator)
		if next == "" {return {res = .Network, refused = .Bad_Url, hops = redirects + 1}}
		copy(cur_buf[:], next)
		cur = string(cur_buf[:len(next)])
	}
}
