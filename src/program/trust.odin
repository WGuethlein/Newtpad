// Layer: program -- trusted servers: the safe list in the settings, the frame's
// trust step, and the question a Ctrl+click on a network link asks.
//
// The platform (trust.odin there) answers "which server would this path reach"
// and "is that server allowed" (Local intranet / Trusted sites, or the safe list).
// This file owns the list's storage and its two writers -- the question's "Always
// open" and Settings ▸ Advanced's Remove -- and routes every click that would hand
// a network path from document text to the shell (link_follow's network branch).
package main

import fmt "src:say"
import "core:strings"
import "core:time"
import base "src:base"
import plat "src:platform"

// The safe list's size. Settings ▸ Advanced shows one row per server, and the
// sheet's rows are bounded (ui.SHEET_ROWS_MAX).
TRUSTED_SERVERS_MAX :: 16

// How long a Ctrl+click waits for a server's first zone answer before it asks.
// The lookup takes tens of microseconds; this is for the frame it lands.
TRUST_CLICK_WAIT :: 250 * time.Millisecond

// The settings' `trusted_servers`, each entry through plat.server_normalize:
// case folded, punycode, canonical IPv4, duplicates and non-names dropped, at most
// TRUSTED_SERVERS_MAX. Heap-allocated (it lives in Settings).
@(optimization_mode = "favor_size")
trusted_normalize :: proc(s: string) -> string {
	out := make([dynamic]string, 0, TRUSTED_SERVERS_MAX, context.temp_allocator)
	rest := s
	for part in strings.split_iterator(&rest, ",") {
		buf := make([]u8, plat.SERVER_BUF, context.temp_allocator)
		h, ok := plat.server_normalize(strings.trim_space(part), buf)
		if !ok {continue}
		dup := false
		for o in out {if o == h {dup = true}}
		if dup || len(out) >= TRUSTED_SERVERS_MAX {continue}
		append(&out, h)
	}
	return strings.join(out[:], ",")
}

// The list, split. Temp-allocated.
@(optimization_mode = "favor_size")
trusted_list :: proc(s: string) -> []string {
	if s == "" {return nil}
	return strings.split(s, ",", context.temp_allocator)
}

// Push the settings' list to the platform. Every frame (trust_frame), so every
// writer -- the question, Settings, settings.txt edited by hand and reloaded --
// is seen without a call at each site; a no-op when nothing changed.
@(optimization_mode = "favor_size")
trusted_sync :: proc(app: ^App) {
	plat.trust_safe_set(trusted_list(app.settings.trusted_servers))
}

// Add a server (normal form) to the list and save. full: the list is at its size.
@(optimization_mode = "favor_size")
trusted_add :: proc(app: ^App, host: string) -> (added, full: bool) {
	l := trusted_list(app.settings.trusted_servers)
	for h in l {if h == host {return false, false}}
	if len(l) >= TRUSTED_SERVERS_MAX {return false, true}
	joined := host if len(l) == 0 else strings.concatenate({app.settings.trusted_servers, ",", host}, context.temp_allocator)
	app.settings.trusted_servers = trusted_normalize(joined)
	settings_save(app.settings)
	trusted_sync(app)
	return true, false
}

// Remove the i-th server (Settings ▸ Advanced) and save.
trusted_remove :: proc(app: ^App, i: int) {
	l := trusted_list(app.settings.trusted_servers)
	if i < 0 || i >= len(l) {return}
	keep := make([dynamic]string, 0, len(l), context.temp_allocator)
	for h, k in l {if k != i {append(&keep, h)}}
	app.settings.trusted_servers = strings.clone(strings.join(keep[:], ",", context.temp_allocator))
	settings_save(app.settings)
	trusted_sync(app)
}

@(private = "file")
g_trust_seen: u64

// THE FRAME'S TRUST STEP, once per frame before any layout (main.odin): the list,
// the zone answers the worker posted, a settings broadcast (any WM_SETTINGCHANGE
// sets contrast_changed; theme_contrast_sync clears it later in the frame), the
// network image watchdog; then, when some server's allowed-ness moved, the
// pictures and the link decorations that depended on it are asked again.
trust_frame :: proc(app: ^App, w: ^plat.Window) {
	trusted_sync(app)
	if w != nil && w.contrast_changed {plat.trust_zone_flush()}
	plat.trust_zone_merge()
	md_img_net_watch()
	if g := plat.trust_gen(); g != g_trust_seen {
		g_trust_seen = g
		md_images_trust_changed()
	}
}

when NEWTPAD_TESTS {
	// The zone map of every test mode and driven instance (test_mode_dispatch,
	// drive_begin): `*.intranet.test` is Local intranet, `*.trusted.test` Trusted
	// sites, anything else Internet. Called on the zone worker. With it set, the
	// real security manager is never asked about a name (zone_real_lookups stays 0,
	// and mode_done fails a mode where it moved).
	test_zone_fake :: proc(host: string) -> int {
		if strings.has_suffix(host, ".intranet.test") {return plat.ZONE_INTRANET}
		if strings.has_suffix(host, ".trusted.test") {return plat.ZONE_TRUSTED}
		return plat.ZONE_INTERNET
	}

	// What trust_frame does for the pictures, until every zone question is
	// answered (or 2 s): a test without a frame loop calls it before it settles.
	trust_settle_for_test :: proc() {
		t0 := base.tick()
		for plat.trust_zone_pending() > 0 && time.tick_since(t0) < 2 * time.Second {
			if plat.trust_zone_merge() {md_images_trust_changed()}
			time.sleep(1 * time.Millisecond)
		}
		if plat.trust_zone_merge() {md_images_trust_changed()}
		md_images_trust_changed()
	}
}

// --- the link question ------------------------------------------------------------

// The link a network question is about. ONE slot, App-owned like the context
// menu's link_buf: the question's payload stays POD (the tab by gen, what it
// showed, and `seq`), and the link's text never enters the queue. The answer
// re-derives the path from the tab and checks the server is still this one.
NET_LINK_MAX :: 2048

Net_Link :: struct {
	seq:  u64, // the question's `key`
	raw:  [NET_LINK_MAX]u8, // the link's target text as written (no :line:col)
	rlen: int,
	host: [plat.SERVER_BUF]u8, // the server the question names
	hlen: int,
	line: int,
	col:  int,
}

net_link_host :: proc(app: ^App) -> string {return string(app.net_link.host[:app.net_link.hlen])}

// Reveal a network target in Explorer: what a non-local link has always done
// (link_follow's SECURITY NOTE). Explorer resolves it in its own process, so a
// dead share never blocks this thread. Opening a text file on a share in a tab
// would read it here, on the UI thread: owed.
@(optimization_mode = "favor_size")
link_net_open :: proc(app: ^App, abs: string) {
	if !plat.shell_reveal(abs) {
		notice_error(app, fmt.tprintf("Could not open %s.", abs), .Link_Failed)
	}
}

// A Ctrl+click (any route: link_follow) on a link to `host`, which is not allowed:
// ask. A second network question while one is queued is not asked (the window is
// modal to the first; this only guards a route that is not).
link_net_ask :: proc(app: ^App, doc: ^Document, raw: string, l: Link, host: string) {
	for q in app.question.queue {if q.kind == .Open_Network {return}}
	if len(raw) > NET_LINK_MAX || doc == nil {
		notice_error(app, "Could not open the link: it is too long.", .Link_Failed)
		return
	}
	s := &app.net_link
	s.seq += 1
	s.rlen = copy(s.raw[:], raw)
	s.hlen = copy(s.host[:], host)
	s.line, s.col = l.line, l.col
	question_ask(app, Question{kind = .Open_Network, key = s.seq}, doc)
}

// The continuation (question_run): Open or Always, for the tab the link was in.
link_net_answer :: proc(app: ^App, q: ^Question, d: ^Document, a: Question_Answer) {
	s := &app.net_link
	if d == nil || s.seq != q.key {return}
	if question_target_changed(q, d) {
		app_note(app, "The text changed while the question was open. Click the link again.")
		return
	}
	abs, aok := link_target_path(d, string(s.raw[:s.rlen]))
	hb: [plat.SERVER_BUF]u8
	host, net := "", false
	if aok {host, net = plat.path_net_server(abs, hb[:])}
	if !net || host != net_link_host(app) {
		// A relative link whose tab was saved elsewhere meanwhile: another server.
		app_note(app, "The link changed while the question was open. Click it again.")
		return
	}
	if a == .Other {
		if _, full := trusted_add(app, host); full {
			app_note(app, fmt.tprintf("Newtpad remembers at most %d computers. To add %s, remove one in Settings > Advanced.", TRUSTED_SERVERS_MAX, host))
		}
	}
	link_net_open(app, abs)
}

// The network branch of link_follow, for every route (editor, table, preview,
// HTML Read, Open Link, the context menu). handled=false: not a network path.
link_net_route :: proc(app: ^App, doc: ^Document, text: string, l: Link) -> (handled: bool) {
	if l.kind == .URL {return false}
	raw := text[l.start:l.start + l.target_len]
	abs, aok := link_target_path(doc, raw)
	if !aok {return false}
	hb: [plat.SERVER_BUF]u8
	host, net := plat.path_net_server(abs, hb[:])
	if !net {return false}
	st := plat.trust_server_state(host)
	if st == .Pending {
		if plat.trust_zone_wait(host, TRUST_CLICK_WAIT) {md_images_trust_changed()}
		st = plat.trust_server_state(host)
	}
	if st == .Allowed {
		link_net_open(app, abs)
	} else {
		link_net_ask(app, doc, raw, l, host)
	}
	return true
}
