// Layer: program -- the HTML reader's remote images: the net workers and their
// two caches.
//
// THE ONE CALLER is html_remote_embed (html_view.odin, T8), and only for a tab
// whose remote images are allowed (the Setting is Load, or the tab's placeholder
// was clicked). The HTML reader is dark until T9, so the product reaches none of
// this yet.
//
// STOPPING. When the last reader tab closes, html_net_drop_all drops every queued
// fetch and stops the running ones at their next check (the epoch and the
// per-worker cancel flag). At exit html_net_stop tells the workers to return,
// cancels what they run, and joins them for at most HTML_NET_STOP_MS; each closes
// its WinHTTP session on the way out. A worker still inside one blocking WinHTTP
// phase then is left to the process's hard exit, well inside the
// 10 s teardown watchdog.
//
// THE SHAPE, in the order a request meets it:
//
//   1. html_net_want(url), main thread: a bytes-cache hit is Ready; a failure-cache
//      hit is that failure; a URL already queued is Pending (duplicates are joined
//      by hash, spec item 4); anything else is queued, Pending.
//   2. HTML_NET_WORKERS threads, created on the first request, FIFO. Each holds one
//      WinHTTP session for all its fetches and calls plat.http_fetch: https on 443
//      to a public name, redirects re-checked, the peer check, the 8 MB cap, the
//      15 s wall cap. Nothing is written to disk.
//   3. html_net_merge, main thread, once per frame: results go to the bytes cache
//      (LRU, 32 MB / 256 entries) or the failure cache (LRU, 512 entries). Neither
//      grows without bound, and nothing retries by itself: html_net_retry drops a
//      failure ("Try again"), and the next want queues exactly one fetch.
//   4. html_net_image hands Ready bytes to the image worker as a bytes job, held to
//      the reader's formats (md_img_request_bytes): the texture cache (g_md_imgs)
//      evicts on its own, and a texture it dropped decodes again from here.
//
// Every entry is keyed by the URL's hash AND compared on the URL itself: two URLs
// that share a 64-bit hash never share an image.
package main

import "base:intrinsics"
import fmt "src:say"
import "core:sync"
import "core:strings"
import "core:thread"
import "core:time"
import base "src:base"
import plat "src:platform"

// The switch (html_switch.odin). Around the whole file, and not indented for it.
when HTML_VIEW {

HTML_NET_WORKERS :: 2
HTML_IMG_NET_CAP :: 8 * 1024 * 1024 // one image, downloaded
HTML_NET_WALL_MS :: 15_000 // one image, all its hops
HTML_NET_BYTES_CAP :: 32 * 1024 * 1024 // all downloaded images together
HTML_NET_BYTES_MAX :: 256
HTML_NET_FAIL_MAX :: 512
HTML_NET_POLL_MS :: 100 // the frame loop's wake while a download is in flight
HTML_NET_STOP_MS :: 1500 // how long the exit waits for the workers

Html_Net_State :: enum u8 {
	Unknown, // never asked (html_net_state only); a dropped or canceled fetch's result
	Pending, // queued or fetching
	Ready, // the bytes are in the cache
	Failed, // network, status, timeout, too many redirects: "Could not load" + Try again
	Too_Large, // over HTML_IMG_NET_CAP
	Insecure, // http://, first or after a redirect
	Local, // another port, a local name, an IP literal, an inward peer
}

@(private = "file")
Html_Net_Entry :: struct {
	hash:  u64,
	url:   string, // OWNED
	bytes: []u8, // OWNED; the bytes cache only
	state: Html_Net_State,
	used:  u64,
}

@(private = "file")
Html_Net_Job :: struct {
	hash:  u64,
	url:   string, // OWNED by the job, then by its result
	epoch: u64, // g_html_net.epoch when it was queued; an older one is dropped unfetched
}

@(private = "file")
Html_Net_Result :: struct {
	using job: Html_Net_Job,
	bytes:     []u8, // OWNED
	state:     Html_Net_State,
}

@(private = "file")
g_html_net: struct {
	// Shared with the workers, under mu.
	mu:          sync.Mutex,
	sema:        sync.Sema,
	jobs:        [dynamic]Html_Net_Job,
	results:     [dynamic]Html_Net_Result,
	th:          [HTML_NET_WORKERS]^thread.Thread,
	stop:        bool, // atomic: the exit; every worker returns
	epoch:       u64, // atomic: bumped when the last reader tab closes
	cancel:      [HTML_NET_WORKERS]bool, // atomic: worker k's running fetch stops at its next check
	// The main thread's own.
	bytes:       [dynamic]Html_Net_Entry,
	bytes_total: int,
	fails:       [dynamic]Html_Net_Entry,
	pending:     [dynamic]Html_Net_Entry,
	stamp:       u64, // LRU order: every use and every insert takes the next value
}

when NEWTPAD_TESTS {
	html_net_queued: int // fetches queued (a cache or pending hit is not one)
	html_net_threads: int // worker threads ever started
}

html_net_hash :: proc(url: string) -> u64 {
	h := u64(0xcbf29ce484222325)
	for b in transmute([]u8)url {h = (h ~ u64(b)) * 0x100000001b3}
	return h
}

@(private = "file")
@(optimization_mode = "favor_size")
net_find :: proc(list: ^[dynamic]Html_Net_Entry, hash: u64, url: string) -> int {
	for &e, i in list {if e.hash == hash && e.url == url {return i}}
	return -1
}

@(private = "file")
net_stamp :: proc() -> u64 {
	g_html_net.stamp += 1
	return g_html_net.stamp
}

// The least recently used entry of `list`, or -1.
@(private = "file")
@(optimization_mode = "favor_size")
net_lru :: proc(list: ^[dynamic]Html_Net_Entry) -> int {
	best := -1
	for e, i in list {if best < 0 || e.used < list[best].used {best = i}}
	return best
}

@(private = "file")
@(optimization_mode = "favor_size")
net_drop :: proc(list: ^[dynamic]Html_Net_Entry, i: int) {
	e := list[i]
	if list == &g_html_net.bytes {g_html_net.bytes_total -= len(e.bytes)}
	delete(e.url)
	delete(e.bytes)
	unordered_remove(list, i)
}

// What is known about `url`, with no request: the state for a placeholder.
@(optimization_mode = "favor_size")
html_net_state :: proc(url: string) -> Html_Net_State {
	hash := html_net_hash(url)
	n := &g_html_net
	if i := net_find(&n.bytes, hash, url); i >= 0 {
		n.bytes[i].used = net_stamp()
		return .Ready
	}
	if i := net_find(&n.fails, hash, url); i >= 0 {
		n.fails[i].used = net_stamp()
		return n.fails[i].state
	}
	if net_find(&n.pending, hash, url) >= 0 {return .Pending}
	return .Unknown
}

// The state of `url`, queueing ONE fetch when nothing is known. Main thread.
@(optimization_mode = "favor_size")
html_net_want :: proc(url: string) -> Html_Net_State {
	if st := html_net_state(url); st != .Unknown {return st}
	n := &g_html_net
	hash := html_net_hash(url)
	append(&n.pending, Html_Net_Entry{hash = hash, url = strings.clone(url), state = .Pending})
	if !net_running() {
		for &t, k in n.th {
			t = thread.create(html_net_worker)
			t.user_index = k
			thread.start(t)
		}
		when NEWTPAD_TESTS {html_net_threads += HTML_NET_WORKERS}
	}
	sync.mutex_lock(&n.mu)
	append(&n.jobs, Html_Net_Job{hash = hash, url = strings.clone(url), epoch = intrinsics.atomic_load(&n.epoch)})
	sync.mutex_unlock(&n.mu)
	sync.sema_post(&n.sema)
	when NEWTPAD_TESTS {html_net_queued += 1}
	return .Pending
}

// Any worker thread not yet joined.
@(private = "file")
net_running :: proc() -> bool {
	for t in g_html_net.th {if t != nil {return true}}
	return false
}

// The last reader tab closed: drop every queued fetch, stop the running ones at
// their next check, forget what was pending. The caches stay (process lifetime).
@(optimization_mode = "favor_size")
html_net_drop_all :: proc() {
	n := &g_html_net
	if !net_running() {return}
	// The epoch first, then the flags: a worker clears its flag BEFORE it reads the
	// epoch, so it either sees the new epoch or has its fetch canceled.
	intrinsics.atomic_add(&n.epoch, 1)
	for &c in n.cancel {intrinsics.atomic_store(&c, true)}
	sync.mutex_lock(&n.mu)
	for j in n.jobs {delete(j.url)}
	clear(&n.jobs)
	sync.mutex_unlock(&n.mu)
	for len(n.pending) > 0 {net_drop(&n.pending, 0)}
}

// The exit (main's teardown): every worker returns, its running fetch canceled,
// its session closed; joined for at most HTML_NET_STOP_MS. True when all joined.
@(optimization_mode = "favor_size")
html_net_stop :: proc() -> bool {
	n := &g_html_net
	if !net_running() {return true}
	html_net_drop_all()
	intrinsics.atomic_store(&n.stop, true)
	for &c in n.cancel {intrinsics.atomic_store(&c, true)}
	for _ in n.th {sync.sema_post(&n.sema)}
	start := base.tick()
	all := true
	for &t in n.th {
		if t == nil {continue} // joined by an earlier stop
		for !thread.is_done(t) && time.duration_milliseconds(time.tick_since(start)) < HTML_NET_STOP_MS {time.sleep(time.Millisecond)}
		if !thread.is_done(t) {
			all = false
			continue
		}
		thread.join(t)
		thread.destroy(t)
		t = nil
	}
	// All joined: the next want starts fresh workers (the test modes do).
	if all {intrinsics.atomic_store(&n.stop, false)}
	return all
}

// "Try again": forget the failure. The next html_net_want
// queues exactly one fetch.
@(optimization_mode = "favor_size")
html_net_retry :: proc(url: string) {
	if i := net_find(&g_html_net.fails, html_net_hash(url), url); i >= 0 {net_drop(&g_html_net.fails, i)}
}

// The downloaded bytes of a Ready url, borrowed until the next merge; nil otherwise.
@(optimization_mode = "favor_size")
html_net_bytes :: proc(url: string) -> []u8 {
	if i := net_find(&g_html_net.bytes, html_net_hash(url), url); i >= 0 {return g_html_net.bytes[i].bytes}
	return nil
}

// Fetches queued or running: main keeps its short poll while this holds.
html_net_pending :: proc() -> bool {
	return len(g_html_net.pending) > 0
}

// THE MERGE POINT: once per frame, main thread. True when anything landed.
@(optimization_mode = "favor_size")
html_net_merge :: proc() -> bool {
	n := &g_html_net
	sync.mutex_lock(&n.mu)
	results := n.results
	n.results = {}
	sync.mutex_unlock(&n.mu)
	defer delete(results)
	for r in results {
		if r.state == .Unknown {
			// Dropped or canceled (html_net_drop_all, html_net_stop): not an answer,
			// so it is cached as nothing -- a later want asks again. Its pending
			// entry went with the drop; one of the same URL now is a newer want's.
			delete(r.url)
			delete(r.bytes)
			continue
		}
		if i := net_find(&n.pending, r.hash, r.url); i >= 0 {net_drop(&n.pending, i)}
		e := Html_Net_Entry {
			hash  = r.hash,
			url   = r.url,
			bytes = r.bytes,
			state = r.state,
			used  = net_stamp(),
		}
		if r.state == .Ready {
			for len(n.bytes) > 0 && (len(n.bytes) >= HTML_NET_BYTES_MAX || n.bytes_total + len(r.bytes) > HTML_NET_BYTES_CAP) {
				net_drop(&n.bytes, net_lru(&n.bytes))
			}
			append(&n.bytes, e)
			n.bytes_total += len(r.bytes)
		} else {
			if len(n.fails) >= HTML_NET_FAIL_MAX {net_drop(&n.fails, net_lru(&n.fails))}
			append(&n.fails, e)
		}
		// The layout key of every image block that waits on something: its
		// placeholder becomes the image, or says why not.
		g_md_img_gen += 1
	}
	return len(results) > 0
}

// A remote image for the reader: its download state, and once Ready the texture
// entry its bytes decode into (a bytes job with the reader's formats). Starts a
// fetch on a miss -- so its caller is the consent gate (T8).
@(optimization_mode = "favor_size")
html_net_image :: proc(doc: ^Document, url: string, fit := Md_Img_Fit{}) -> (img: ^Md_Img, st: Html_Net_State) {
	st = html_net_want(url)
	if st != .Ready {return}
	key := fmt.tprintf("net|%x|%d", html_net_hash(url), len(url))
	return md_img_request_bytes(doc, key, html_net_bytes(url), fit), st
}

// What a finished fetch means for the placeholder.
@(optimization_mode = "favor_size")
html_net_state_of :: proc(h: plat.Http_Hop) -> Html_Net_State {
	#partial switch h.refused {
	case .Not_Https:
		return .Insecure
	case .Local:
		return .Local
	}
	#partial switch h.res {
	case .Ok:
		return .Ready
	case .Too_Large:
		return .Too_Large
	}
	return .Failed
}

@(private = "file")
html_net_worker :: proc(t: ^thread.Thread) {
	n := &g_html_net
	k := t.user_index
	// One session per worker, for its life: the proxy lookup and the
	// handle are made once. A failure leaves it nil and each hop opens its own.
	sess, _ := plat.http_session_open()
	defer plat.http_session_close(&sess)
	for {
		sync.sema_wait(&n.sema)
		if intrinsics.atomic_load(&n.stop) {break}
		sync.mutex_lock(&n.mu)
		if len(n.jobs) == 0 {
			sync.mutex_unlock(&n.mu)
			continue
		}
		job := pop_front(&n.jobs)
		sync.mutex_unlock(&n.mu)
		// The flag first, then the epoch (html_net_drop_all's order, reversed).
		intrinsics.atomic_store(&n.cancel[k], false)
		r := Html_Net_Result {
			job = job,
		}
		if job.epoch == intrinsics.atomic_load(&n.epoch) {
			h := plat.http_fetch(job.url, HTML_IMG_NET_CAP, HTML_NET_WALL_MS, &n.cancel[k], &sess)
			r.state = html_net_state_of(h)
			if intrinsics.atomic_load(&n.cancel[k]) {r.state = .Unknown}
			if r.state == .Ready {r.bytes, h.body = h.body, nil}
			plat.http_hop_free(&h)
		}
		sync.mutex_lock(&n.mu)
		append(&n.results, r)
		sync.mutex_unlock(&n.mu)
		free_all(context.temp_allocator)
	}
}

when NEWTPAD_TESTS {
	html_net_counts :: proc() -> (bytes, bytes_total, fails, pending: int) {
		n := &g_html_net
		return len(n.bytes), n.bytes_total, len(n.fails), len(n.pending)
	}

	// Wait (merging) until no fetch is pending, at most `ms`. False on a timeout.
	html_net_settle :: proc(ms: int) -> bool {
		for _ in 0 ..< ms {
			html_net_merge()
			if len(g_html_net.pending) == 0 {return true}
			time.sleep(time.Millisecond)
		}
		return false
	}

	// Empty both caches (a test's next case starts clean). Pending fetches must
	// have settled first.
	html_net_clear :: proc() {
		n := &g_html_net
		for len(n.bytes) > 0 {net_drop(&n.bytes, 0)}
		for len(n.fails) > 0 {net_drop(&n.fails, 0)}
		n.bytes_total = 0
	}
}

} // when HTML_VIEW
