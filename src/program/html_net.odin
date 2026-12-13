// Layer: program -- the HTML reader's remote images: the net workers and their
// two caches (HTML reader spec §6.2, §6.3; T7).
//
// T7 SHIPS DARK. Nothing in the product calls html_net_want or html_net_image:
// T8 adds the consent (the Setting, the per-tab allowance) and the placeholders,
// and is the first caller. Until then only htmlremotetest starts a fetch.
//
// THE SHAPE, in the order a request meets it:
//
//   1. html_net_want(url), main thread: a bytes-cache hit is Ready; a failure-cache
//      hit is that failure; a URL already queued is Pending (duplicates are joined
//      by hash, spec §6.3 item 4); anything else is queued, Pending.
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

import "core:fmt"
import "core:sync"
import "core:strings"
import "core:thread"
import "core:time"
import plat "src:platform"

HTML_NET_WORKERS :: 2
HTML_IMG_NET_CAP :: 8 * 1024 * 1024 // one image, downloaded
HTML_NET_WALL_MS :: 15_000 // one image, all its hops
HTML_NET_BYTES_CAP :: 32 * 1024 * 1024 // all downloaded images together
HTML_NET_BYTES_MAX :: 256
HTML_NET_FAIL_MAX :: 512

Html_Net_State :: enum u8 {
	Unknown, // never asked (html_net_state only)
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
	hash: u64,
	url:  string, // OWNED by the job, then by its result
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
	// The main thread's own.
	bytes:       [dynamic]Html_Net_Entry,
	bytes_total: int,
	fails:       [dynamic]Html_Net_Entry,
	pending:     [dynamic]Html_Net_Entry,
	stamp:       u64, // LRU order: every use and every insert takes the next value
}

g_html_net_gen: u64 // bumped when a result lands: the layout key for remote image blocks

@(optimization_mode = "favor_size")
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
	if n.th[0] == nil {
		for &t in n.th {
			t = thread.create(html_net_worker)
			thread.start(t)
		}
	}
	sync.mutex_lock(&n.mu)
	append(&n.jobs, Html_Net_Job{hash = hash, url = strings.clone(url)})
	sync.mutex_unlock(&n.mu)
	sync.sema_post(&n.sema)
	return .Pending
}

// "Try again" (spec §6.3 item 3): forget the failure. The next html_net_want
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
		g_html_net_gen += 1
	}
	return len(results) > 0
}

// A remote image for the reader: its download state, and once Ready the texture
// entry its bytes decode into (a bytes job with the reader's formats). Starts a
// fetch on a miss -- so its caller is the consent gate (T8).
@(optimization_mode = "favor_size")
html_net_image :: proc(doc: ^Document, url: string) -> (img: ^Md_Img, st: Html_Net_State) {
	st = html_net_want(url)
	if st != .Ready {return}
	key := fmt.tprintf("net|%x|%d", html_net_hash(url), len(url))
	return md_img_request_bytes(doc, key, html_net_bytes(url)), st
}

// What a finished fetch means for the placeholder (spec §6.4).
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
html_net_worker :: proc(_: ^thread.Thread) {
	n := &g_html_net
	// One session per worker, for its life (spec §6.2): the proxy lookup and the
	// handle are made once. A failure leaves it nil and each hop opens its own.
	sess, _ := plat.http_session_open()
	defer plat.http_session_close(&sess)
	for {
		sync.sema_wait(&n.sema)
		sync.mutex_lock(&n.mu)
		if len(n.jobs) == 0 {
			sync.mutex_unlock(&n.mu)
			continue
		}
		job := pop_front(&n.jobs)
		sync.mutex_unlock(&n.mu)
		h := plat.http_fetch(job.url, HTML_IMG_NET_CAP, HTML_NET_WALL_MS, nil, &sess)
		r := Html_Net_Result {
			job   = job,
			state = html_net_state_of(h),
		}
		if r.state == .Ready {r.bytes, h.body = h.body, nil}
		plat.http_hop_free(&h)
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
