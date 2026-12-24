// Layer: platform -- trusted servers.
//
// Which server would a path from a document reach, and may it be reached without
// a user action? Three parts:
//
//   1. path_classify / path_net_server: the server a path names, in one normal
//      form (lower-case ASCII, punycode, canonical IPv4, no WebDAV suffix). Pure
//      apart from the per-letter drive cache (GetDriveTypeW and QueryDosDeviceW,
//      both answered by this machine's kernel; never I/O to the share).
//   2. The zone cache: Windows' security zone for a server, asked on ONE worker
//      thread (MapUrlToZone can reach the network for some URL shapes: the design
//      measured 18 s for `file://host/x`), never on the UI thread. Until the answer
//      lands a server is not allowed.
//   3. The safe list: the servers the user chose "Always open" for. Set from the
//      settings (program), read here.
//
// path_auto_read (file.odin's neighbor below) is the ONE producer of "may this
// path from the text be read without a user action", and it reads all three.
// Everything here except the zone worker runs on the main thread.
package platform

import "base:runtime"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import win "core:sys/windows"
import base "src:base"

foreign import urlmon_trust "system:urlmon.lib"
foreign import kernel32_trust "system:Kernel32.lib"

@(default_calling_convention = "system")
foreign kernel32_trust {
	QueryDosDeviceW :: proc(lpDeviceName: win.wstring, lpTargetPath: [^]u16, ucchMax: u32) -> u32 ---
}

@(private = "file")
Ism_Vt :: struct {
	QueryInterface:  rawptr,
	AddRef:          rawptr,
	Release:         proc "system" (this: rawptr) -> u32,
	SetSecuritySite: rawptr,
	GetSecuritySite: rawptr,
	MapUrlToZone:    proc "system" (this: rawptr, url: win.wstring, zone: ^u32, flags: u32) -> win.HRESULT,
}

@(private = "file")
Ism :: struct {
	vt: ^Ism_Vt,
}

@(default_calling_convention = "system")
foreign urlmon_trust {
	CoInternetCreateSecurityManager :: proc(pSP: rawptr, ppSM: ^^Ism, dwReserved: u32) -> win.HRESULT ---
}

@(private = "file")
MUTZ_NOSAVEDFILECHECK :: 0x1

// A server name's longest normal form (a DNS name), plus room to work.
SERVER_NAME_MAX :: 253
SERVER_BUF :: 256

// The zones Windows has. Local intranet and Trusted sites are allowed.
ZONE_LOCAL_MACHINE :: 0
ZONE_INTRANET :: 1
ZONE_TRUSTED :: 2
ZONE_INTERNET :: 3
ZONE_RESTRICTED :: 4

zone_allows :: proc(z: int) -> bool {return z == ZONE_INTRANET || z == ZONE_TRUSTED}

// --- 1. the server a path names ------------------------------------------------

Path_Class :: enum u8 {
	Refused, // device namespace, relative, a shape we cannot judge, a refused drive
	Local, // a lettered volume path_is_local accepts (fixed, removable, RAM disk)
	Net, // UNC or a mapped network drive, whose server is named
}

@(private = "file")
is_sep :: proc(b: u8) -> bool {return b == '\\' || b == '/'}

// One server name, as written in a path, to its normal form in `out`. ok=false
// for anything that is not plainly a name (fail closed): see the design the design.
@(optimization_mode = "favor_size")
server_normalize :: proc(raw: string, out: []u8) -> (host: string, ok: bool) {
	h := raw
	if at := base.find_byte(h, '@'); at >= 0 {
		suf := h[at + 1:]
		h = h[:at]
		// `@SSL`, `@8080`, `@SSL@8443`: WebDAV's transport, the same machine.
		if len(suf) >= 3 && strings.equal_fold(suf[:3], "SSL") {
			suf = suf[3:]
			if len(suf) > 0 {
				if suf[0] != '@' {return}
				suf = suf[1:]
				if len(suf) == 0 {return}
			}
		}
		if len(suf) > 5 {return}
		for i in 0 ..< len(suf) {if suf[i] < '0' || suf[i] > '9' {return}}
	}
	if len(h) == 0 || len(h) > SERVER_NAME_MAX || len(out) < SERVER_BUF {return}
	ascii := true
	for i in 0 ..< len(h) {if h[i] >= 0x80 {ascii = false}}
	if ascii {
		for i in 0 ..< len(h) {
			c := h[i]
			out[i] = c + 32 if c >= 'A' && c <= 'Z' else c
		}
		host = string(out[:len(h)])
	} else {
		host = idn_to_ascii(h, out)
		if host == "" {return}
	}
	for i in 0 ..< len(host) {
		c := host[i]
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '.' || c == '-' || c == '_') {
			return "", false // `?`, `*`, `%`, spaces, a second `@`
		}
	}
	if host[0] == '.' || host[len(host) - 1] == '.' || strings.contains(host, "..") {return "", false}
	// A name the resolver would read as an address IS that address: one identity.
	if a, aok := base.ip4_parse(host); aok {
		buf: [16]u8
		n := 0
		for k := 3; k >= 0; k -= 1 {
			v := (a >> u32(8 * k)) & 0xFF
			if v >= 100 {buf[n] = u8('0' + v / 100);n += 1}
			if v >= 10 {buf[n] = u8('0' + (v / 10) % 10);n += 1}
			buf[n] = u8('0' + v % 10)
			n += 1
			if k > 0 {buf[n] = '.';n += 1}
		}
		copy(out, buf[:n])
		return string(out[:n]), true
	}
	// Digits and dots that are not an address (`1.2.3.4.5`, `256.1.1.1`): refused.
	all_num := true
	for i in 0 ..< len(host) {if !(host[i] >= '0' && host[i] <= '9' || host[i] == '.') {all_num = false}}
	if all_num {return "", false}
	return host, true
}

// Has the path a component that Windows folds away -- `.`, `..`, or any run of
// dots and spaces (`...`, `. .`, Win32 strips trailing dots and spaces)? On a
// network path such a component can walk out of the share and onto ANOTHER
// server after the check: `\\intranet\s\..\..\attacker\s\x` canonicalizes to
// `\\attacker\s\x` (PathCchCanonicalizeEx, explorer.exe). Refused whole.
@(optimization_mode = "favor_size")
has_fold_component :: proc(s: string) -> bool {
	i := 0
	for i <= len(s) {
		j := i
		for j < len(s) && !is_sep(s[j]) {j += 1}
		c := s[i:j]
		if len(c) > 0 {
			only := true
			for k in 0 ..< len(c) {if c[k] != '.' && c[k] != ' ' {only = false}}
			if only && base.find_byte(c, '.') >= 0 {return true}
		}
		i = j + 1
	}
	return false
}

// The UNC tail after `\\` (or `\\?\UNC\`): host, then a share, then anything.
@(private = "file")
@(optimization_mode = "favor_size")
unc_server :: proc(rest: string, out: []u8) -> (host: string, ok: bool) {
	i := 0
	for i < len(rest) && !is_sep(rest[i]) {i += 1}
	raw := rest[:i]
	if i >= len(rest) {return} // no share
	tail := rest[i + 1:]
	if has_fold_component(tail) {return} // `..` could reach another server
	j := 0
	for j < len(tail) && !is_sep(tail[j]) {j += 1}
	share := tail[:j]
	if len(share) == 0 {return}
	if strings.equal_fold(share, "pipe") || strings.equal_fold(share, "mailslot") || strings.equal_fold(share, "IPC$") {return}
	if base.find_byte(tail, ':') >= 0 {return} // a stream, or a drive-looking share
	if path_has_dos_device(tail) {return}
	return server_normalize(raw, out)
}

// What a path names: a refused shape, a local volume, or a server (in `out`).
// Never touches the path.
@(optimization_mode = "favor_size")
path_classify :: proc(path: string, out: []u8) -> (cls: Path_Class, host: string) {
	p := path
	if len(p) >= 4 && is_sep(p[0]) && is_sep(p[1]) && (p[2] == '?' || p[2] == '.') && is_sep(p[3]) {
		if p[2] == '.' {return .Refused, ""} // the device namespace
		p = p[4:]
		if len(p) >= 4 && strings.equal_fold(p[:3], "UNC") && is_sep(p[3]) {
			h, ok := unc_server(p[4:], out)
			return (.Net if ok else .Refused), h
		}
		// `\\?\X:\` falls through to the drive rule; anything else (GLOBALROOT,
		// Volume{...}) is refused there.
	} else if len(p) >= 2 && is_sep(p[0]) && is_sep(p[1]) {
		h, ok := unc_server(p[2:], out)
		return (.Net if ok else .Refused), h
	}
	if len(p) < 3 || !(p[0] >= 'a' && p[0] <= 'z' || p[0] >= 'A' && p[0] <= 'Z') || p[1] != ':' || !is_sep(p[2]) {
		return .Refused, "" // relative, drive-relative, GLOBALROOT, Volume{...}
	}
	if path_has_dos_device(p[3:]) {return .Refused, ""}
	t, srv := drive_cached(p[0], out)
	if drive_type_is_local(t) {return .Local, ""}
	// A network drive's root is a share: `..` past it is the redirector's business,
	// so it is refused as on a UNC path.
	if t == DRIVE_REMOTE && srv != "" && !has_fold_component(p[3:]) {return .Net, srv}
	return .Refused, ""
}

// The server a path would reach, or ok=false (a local path, or a refused shape).
path_net_server :: proc(path: string, out: []u8) -> (host: string, ok: bool) {
	cls, h := path_classify(path, out)
	return h, cls == .Net
}

// The server of a mapped drive, from its device target. The redirectors name it
// after a `;X:<logon id>` component: `\Device\LanmanRedirector\;S:00000000860c54ee\
// storinator\media`, `\Device\Mup\;LanmanRedirector\;S:...\srv\share`,
// `\Device\WebDavRedirector\;Z:...\srv@SSL\DavWWWRoot`. Any other shape: "".
drive_target_server :: proc(target: string, out: []u8) -> string {
	s := target
	for len(s) > 0 {
		i := 0
		for i < len(s) && s[i] != '\\' {i += 1}
		c := s[:i]
		s = s[i + 1:] if i < len(s) else ""
		if len(c) >= 3 && c[0] == ';' && c[2] == ':' && (c[1] | 32 >= 'a' && c[1] | 32 <= 'z') {
			j := 0
			for j < len(s) && s[j] != '\\' {j += 1}
			if j == 0 {return ""}
			h, ok := server_normalize(s[:j], out)
			return h if ok else ""
		}
	}
	return ""
}

// The per-letter cache: drive type and, for a network drive, its server. An
// answer lives DRIVE_CACHE_TTL (it used to live for the process, so a letter
// `net use`d after it was first seen stayed "local" until restart: an earlier change).
DRIVE_CACHE_TTL :: 10 * time.Second

@(private = "file")
Drive_Entry :: struct {
	kind:   u32,
	server: [SERVER_BUF]u8,
	slen:   int,
	at:     time.Tick,
	known:  bool,
}

@(private = "file")
g_drives: struct {
	mu: sync.Mutex,
	e:  [26]Drive_Entry,
}

when NEWTPAD_TESTS {
	// trusttest: a letter's answer, instead of Windows'. nil outside that test.
	g_drive_fake: proc(letter: u8) -> (kind: u32, target: string)
	// Clear the cache (a test that swaps g_drive_fake must not read an old answer).
	drive_cache_reset :: proc() {
		sync.mutex_lock(&g_drives.mu)
		g_drives.e = {}
		sync.mutex_unlock(&g_drives.mu)
	}
}

// The drive's type and server (a network drive only), cached DRIVE_CACHE_TTL.
@(private)
@(optimization_mode = "favor_size")
drive_cached :: proc(letter: u8, out: []u8) -> (kind: u32, server: string) {
	up := letter
	if up >= 'a' && up <= 'z' {up -= 32}
	if up < 'A' || up > 'Z' {return 0, ""}
	i := int(up - 'A')
	sync.mutex_lock(&g_drives.mu)
	defer sync.mutex_unlock(&g_drives.mu)
	e := &g_drives.e[i]
	if !e.known || time.tick_since(e.at) > DRIVE_CACHE_TTL {
		e^ = {}
		e.at = base.tick()
		target := ""
		faked := false
		when NEWTPAD_TESTS {
			if g_drive_fake != nil {
				e.kind, target = g_drive_fake(up)
				faked = true
			}
		}
		if !faked {
			e.kind = get_drive_type(up)
			if e.kind == DRIVE_REMOTE {
				name := [3]u16{u16(up), u16(':'), 0}
				buf: [512]u16
				n := QueryDosDeviceW(win.wstring(raw_data(name[:])), raw_data(buf[:]), u32(len(buf)))
				if n > 0 {
					m := 0
					for m < int(n) && buf[m] != 0 {m += 1}
					target, _ = win.utf16_to_utf8(buf[:m], context.temp_allocator)
				}
			}
		}
		if e.kind == DRIVE_REMOTE {
			e.slen = len(drive_target_server(target, e.server[:]))
		}
		// 0 is DRIVE_UNKNOWN: not cached, asked again next time (as before).
		e.known = e.kind != 0
	}
	n := copy(out, e.server[:e.slen])
	return e.kind, string(out[:n])
}

// --- 2. the zone cache and its worker -------------------------------------------

ZONE_CACHE_MAX :: 64
ZONE_TTL :: 10 * time.Minute
// A question still unanswered after this is asked again (a worker that died).
ZONE_RETRY :: 30 * time.Second
// A lookup slower than this is logged: it is meant to take microseconds.
ZONE_SLOW :: 1 * time.Second

@(private = "file")
Zone_Entry :: struct {
	host:  string, // owned
	zone:  int, // -1 while the first answer is pending
	at:    time.Tick, // when the answer came (or the entry was made)
	asked: time.Tick, // when it was last queued; zero when nothing is in flight
	stale: bool, // flushed or past ZONE_TTL: still answers, and is being asked again
}

@(private = "file")
Zone_Result :: struct {
	host: string, // owned
	zone: int,
}

@(private = "file")
g_zone: struct {
	entries: [dynamic]Zone_Entry, // main thread only
	gen:     u64, // main thread only: bumped when an allowed answer changes
	mu:      sync.Mutex,
	sema:    sync.Sema,
	jobs:    [dynamic]string, // owned hosts, main -> worker
	results: [dynamic]Zone_Result, // worker -> main
	th:      ^thread.Thread,
	real:    int, // atomic: MapUrlToZone calls made
}

when NEWTPAD_TESTS {
	// The zone of a host, instead of Windows': tests and a driven instance never
	// ask the real security manager about a name. Read by the worker.
	g_zone_fake: proc(host: string) -> int
	// The real lookups made (MapUrlToZone calls), for the tests: 0 with a fake.
	zone_real_lookups :: proc() -> int {return sync.atomic_load(&g_zone.real)}
}

@(private = "file")
@(optimization_mode = "favor_size")
zone_worker :: proc(_: ^thread.Thread) {
	context.allocator = runtime.heap_allocator()
	sm: ^Ism
	tried := false
	for {
		sync.sema_wait(&g_zone.sema)
		sync.mutex_lock(&g_zone.mu)
		if len(g_zone.jobs) == 0 {
			sync.mutex_unlock(&g_zone.mu)
			continue
		}
		host := pop_front(&g_zone.jobs)
		sync.mutex_unlock(&g_zone.mu)
		zone := ZONE_INTERNET // a failed lookup is not allowed
		real := true
		when NEWTPAD_TESTS {
			if g_zone_fake != nil {
				zone = g_zone_fake(host)
				real = false
			}
		}
		if real {
			if !tried {
				tried = true
				win.CoInitializeEx(nil, .MULTITHREADED)
				if !win.SUCCEEDED(CoInternetCreateSecurityManager(nil, &sm, 0)) {sm = nil}
			}
			when NEWTPAD_TESTS {
				// A driven instance has a fake (drive.odin); this is the fail-safe.
				if drive_trip("MapUrlToZone") {sm = nil}
			}
			// ONLY this shape: `\\host\newtpad\zone`, built and pinned in base
			// (zone_url_test.odin). A host and one component (`file://host/x`) made
			// urlmon reach the network.
			url := base.zone_lookup_url(host)
			if sm != nil && url != "" {
				z: u32 = ZONE_INTERNET
				t0 := base.tick()
				sync.atomic_add(&g_zone.real, 1)
				if win.SUCCEEDED(sm.vt.MapUrlToZone(sm, win.utf8_to_wstring(url, context.temp_allocator), &z, MUTZ_NOSAVEDFILECHECK)) && z <= ZONE_RESTRICTED {
					zone = int(z)
				}
				if d := time.tick_since(t0); d > ZONE_SLOW {
					base.log_warn("zone lookup for %s took %d ms", host, int(d / time.Millisecond))
				}
			}
		}
		sync.mutex_lock(&g_zone.mu)
		append(&g_zone.results, Zone_Result{host = host, zone = zone})
		sync.mutex_unlock(&g_zone.mu)
		free_all(context.temp_allocator)
	}
}

@(private = "file")
@(optimization_mode = "favor_size")
zone_queue :: proc(e: ^Zone_Entry) {
	e.asked = base.tick()
	if e.asked == {} {e.asked._nsec = 1}
	sync.mutex_lock(&g_zone.mu)
	if g_zone.jobs.allocator.procedure == nil {
		g_zone.jobs.allocator = runtime.heap_allocator()
		g_zone.results.allocator = runtime.heap_allocator()
	}
	append(&g_zone.jobs, strings.clone(e.host, runtime.heap_allocator()))
	if g_zone.th == nil {
		g_zone.th = thread.create(zone_worker)
		thread.start(g_zone.th)
	}
	sync.mutex_unlock(&g_zone.mu)
	sync.sema_post(&g_zone.sema)
}

@(private = "file")
@(optimization_mode = "favor_size")
zone_find :: proc(host: string) -> int {
	for &e, i in g_zone.entries {if e.host == host {return i}}
	return -1
}

Trust_State :: enum u8 {
	Refused,
	Allowed,
	Pending, // the zone's first answer is not in: refused until it lands (trust_gen moves then)
}

// Is this server allowed by its zone? Main thread. Never blocks: an unknown host
// is queued and answers Pending until the worker's answer is merged.
@(optimization_mode = "favor_size")
trust_zone_state :: proc(host: string) -> Trust_State {
	if host == "" {return .Refused}
	if i := zone_find(host); i >= 0 {
		e := &g_zone.entries[i]
		if e.zone >= 0 && !e.stale && time.tick_since(e.at) > ZONE_TTL {e.stale = true}
		in_flight := e.asked != {} && time.tick_since(e.asked) < ZONE_RETRY
		if (e.zone < 0 || e.stale) && !in_flight {zone_queue(e)}
		if e.zone < 0 {return .Pending}
		return .Allowed if zone_allows(e.zone) else .Refused
	}
	if len(g_zone.entries) >= ZONE_CACHE_MAX {
		// The oldest entry whose lookup is NOT in flight goes: evicting one in flight
		// would drop its answer, and with more than ZONE_CACHE_MAX servers in view the
		// pictures would never settle. All in flight: this server stays
		// Pending (refused) with no lookup until one lands.
		old := -1
		for e, i in g_zone.entries {
			if e.asked != {} && time.tick_since(e.asked) < ZONE_RETRY {continue}
			if old < 0 || time.tick_diff(e.at, g_zone.entries[old].at) > 0 {old = i}
		}
		if old < 0 {return .Pending}
		delete(g_zone.entries[old].host, runtime.heap_allocator())
		unordered_remove(&g_zone.entries, old)
	}
	if g_zone.entries.allocator.procedure == nil {g_zone.entries.allocator = runtime.heap_allocator()}
	append(&g_zone.entries, Zone_Entry{host = strings.clone(host, runtime.heap_allocator()), zone = -1, at = base.tick()})
	zone_queue(&g_zone.entries[len(g_zone.entries) - 1])
	return .Pending
}

// Wait for a pending zone answer, at most `max` (a Ctrl+click only: the user
// asked, and a lookup takes tens of microseconds, design the design). Merges what lands.
// Returns whether trust_gen moved.
trust_zone_wait :: proc(host: string, max: time.Duration) -> (changed: bool) {
	t0 := base.tick()
	for trust_zone_state(host) == .Pending && time.tick_since(t0) < max {
		time.sleep(2 * time.Millisecond)
		if trust_zone_merge() {changed = true}
	}
	return
}

// THE MERGE: once per frame, main thread. Returns true when an answer changed
// whether some server is allowed (the caller refreshes pictures and links).
@(optimization_mode = "favor_size")
trust_zone_merge :: proc() -> (changed: bool) {
	sync.mutex_lock(&g_zone.mu)
	res := g_zone.results
	g_zone.results = {}
	g_zone.results.allocator = runtime.heap_allocator()
	sync.mutex_unlock(&g_zone.mu)
	defer delete(res)
	for r in res {
		defer delete(r.host, runtime.heap_allocator())
		i := zone_find(r.host)
		if i < 0 {continue} // evicted while asked
		e := &g_zone.entries[i]
		was := e.zone >= 0 && zone_allows(e.zone)
		first := e.zone < 0 // Pending until now: whoever waited must look again
		e.zone, e.at, e.asked, e.stale = r.zone, base.tick(), {}, false
		if zone_allows(r.zone) != was || first {changed = true}
	}
	if changed {g_zone.gen += 1}
	return
}

// Questions queued or answered and not yet merged (tests wait on it).
trust_zone_pending :: proc() -> int {
	n := 0
	for e in g_zone.entries {if e.asked != {} {n += 1}}
	return n
}

// The zone settings may have changed (any WM_SETTINGCHANGE): every answer is
// asked again. They keep answering until the new answer lands, so a broadcast
// does not make every network picture blink.
trust_zone_flush :: proc() {
	for &e in g_zone.entries {e.stale = true}
}

when NEWTPAD_TESTS {
	// Forget every answer (a test that swaps g_zone_fake).
	trust_zone_reset :: proc() {
		for e in g_zone.entries {delete(e.host, runtime.heap_allocator())}
		clear(&g_zone.entries)
		g_zone.gen += 1
	}
	// The zone the cache holds for a host: -1 pending, -2 none.
	trust_zone_of :: proc(host: string) -> int {
		if i := zone_find(host); i >= 0 {return g_zone.entries[i].zone}
		return -2
	}
	trust_zone_count :: proc() -> int {return len(g_zone.entries)}
}

// --- 3. the safe list -------------------------------------------------------------

@(private = "file")
g_safe: struct {
	hosts: [dynamic]string, // owned, normal form
	gen:   u64,
}

// Replace the safe list (the settings' `trusted_servers`, already normalized).
trust_safe_set :: proc(hosts: []string) {
	same := len(hosts) == len(g_safe.hosts)
	if same {for h, i in hosts {if h != g_safe.hosts[i] {same = false}}}
	if same {return}
	for h in g_safe.hosts {delete(h, runtime.heap_allocator())}
	clear(&g_safe.hosts)
	if g_safe.hosts.allocator.procedure == nil {g_safe.hosts.allocator = runtime.heap_allocator()}
	for h in hosts {append(&g_safe.hosts, strings.clone(h, runtime.heap_allocator()))}
	g_safe.gen += 1
}

@(optimization_mode = "favor_size")
trust_safe_has :: proc(host: string) -> bool {
	for h in g_safe.hosts {if h == host {return true}}
	return false
}

// Is this server allowed: on the safe list, or in Local intranet / Trusted sites?
@(optimization_mode = "favor_size")
trust_server_state :: proc(host: string) -> Trust_State {
	if host == "" {return .Refused}
	if trust_safe_has(host) {return .Allowed}
	return trust_zone_state(host)
}

trust_server_allowed :: proc(host: string) -> bool {return trust_server_state(host) == .Allowed}

// Is this letter a network drive (whatever its server)? Cached as path_classify is.
@(optimization_mode = "favor_size")
drive_is_remote :: proc(letter: u8) -> bool {
	buf: [SERVER_BUF]u8
	t, _ := drive_cached(letter, buf[:])
	return t == DRIVE_REMOTE
}

// Moves whenever some server's allowed-ness may have changed.
trust_gen :: proc() -> u64 {return g_zone.gen + g_safe.gen}

// --- network read errors ----------------------------------------------------------

// file_stamp, and the Win32 error when it failed (0 when it did not). For the
// network image worker: a missing FILE is not a missing SERVER.
file_stamp_err :: proc(path: string) -> (st: File_Stamp, err: u32) {
	st = file_stamp(path)
	if !st.ok {err = u32(win.GetLastError())}
	return
}

// Does this error say the SERVER (or the way to it) is not there, rather than one
// file? Only these mark a server down for the picture worker; FILE_NOT_FOUND,
// PATH_NOT_FOUND, ACCESS_DENIED and the like are about one path on a live server.
file_error_is_network :: proc(err: u32) -> bool {
	switch err {
	case 51, // ERROR_REM_NOT_LIST
	     53, // ERROR_BAD_NETPATH
	     54, // ERROR_NETWORK_BUSY
	     55, // ERROR_DEV_NOT_EXIST
	     58, // ERROR_BAD_NET_RESP
	     59, // ERROR_UNEXP_NET_ERR
	     64, // ERROR_NETNAME_DELETED
	     65, // ERROR_NETWORK_ACCESS_DENIED
	     67, // ERROR_BAD_NET_NAME
	     121, // ERROR_SEM_TIMEOUT
	     1203, // ERROR_NO_NET_OR_BAD_PATH
	     1222, // ERROR_NO_NETWORK
	     1225, // ERROR_CONNECTION_REFUSED
	     1231, // ERROR_NETWORK_UNREACHABLE
	     1232, // ERROR_HOST_UNREACHABLE
	     1244, // ERROR_NOT_AUTHENTICATED
	     1326: // ERROR_LOGON_FAILURE
		return true
	}
	return false
}

// --- the producer ---------------------------------------------------------------

Auto_Read :: enum u8 {
	Refused,
	Local, // read on the local image worker, stat'd on the UI thread
	Network, // a safe-list server or a mapped drive: read only on the network worker, never stat'd here
}

// May a path taken from a document's TEXT be touched without the user asking?
// THE ONE PRODUCER. `.Local` is exactly the old
// answer. `.Network` is a picture-safe network path: a mapped network drive (the
// user mapped it, so the session to that server already exists), or a UNC path
// whose server is on the SAFE LIST. The Windows zone is NOT asked here, so no
// picture host ever reaches MapUrlToZone: the owner's decision of 2026-12-13 -- a dotless name is Local intranet on his PC, and a hostile DHCP DNS
// suffix or LLMNR answer would make a previewed note leak his sign-in with no
// click. Zones only skip the QUESTION on a Ctrl+click (link_net_route).
// Device paths and every refused shape stay refused whatever the list says.
// Never touches the path, and never waits: the answer is known at once.
@(optimization_mode = "favor_size")
path_auto_read :: proc(path: string) -> Auto_Read {
	buf: [SERVER_BUF]u8
	cls, host := path_classify(path, buf[:])
	switch cls {
	case .Local:
		return .Local
	case .Net:
		if path_is_drive_letter(path) || trust_safe_has(host) {return .Network}
	case .Refused:
	}
	return .Refused
}

// `X:\...` or `\\?\X:\...`: what path_classify reads as a drive, not a UNC path.
@(private = "file")
path_is_drive_letter :: proc(path: string) -> bool {
	p := path
	if len(p) >= 4 && is_sep(p[0]) && is_sep(p[1]) && p[2] == '?' && is_sep(p[3]) {p = p[4:]}
	return len(p) >= 3 && (p[0] | 32 >= 'a' && p[0] | 32 <= 'z') && p[1] == ':' && is_sep(p[2])
}
