// Local images in the markdown preview: the cache,
// the decode worker, and the once-per-frame merge.
//
// THE DESIGN, in the order a frame meets it:
//
//   1. md_layout_build finds a standalone `![alt](path)` / `![[x.png]]` line
//      (md_embed_of), resolves the path beside the document, and asks
//      md_img_request for it. A hit that is Ready gives the natural size the block
//      is laid out at; anything else lays out as a placeholder, and the block is
//      keyed on g_md_img_gen so it relayouts when the decode lands.
//   2. A miss queues a JOB and returns Pending. Nothing is read or decoded here:
//      the main thread never touches the file or WIC (viewport-first; a frame
//      never waits). plat.image_decode refuses to run on the main thread at all.
//   3. A worker thread reads the file (share-everything, through
//      plat.file_read_range -- never a held handle), decodes it with a decoded-size
//      cap (MD_IMG_DECODE_CAP, checked from the header before any pixels), and
//      posts the pixels. Only the formats of plat.IMAGE_FORMATS_MARKDOWN are
//      decoded, whatever the file is named. A LARGE PICTURE IS DECODED AT THE SIZE
//      IT IS DRAWN AT, in half steps (md_img_level): a phone photo in a 700 px
//      column takes 6 MB and not 48. Drawn larger later, it is decoded once more
//      and keeps its old texture until that lands.
//   4. md_images_merge, called once per frame by main before the draw, takes the
//      posted results, creates one immutable texture each, frees the pixels, bumps
//      g_md_img_gen, and evicts textures while the cache is over MD_IMG_CACHE_CAP,
//      the least recently drawn first and NEVER ONE THAT IS IN VIEW (md_img_in_view):
//      it would be asked for again in the same frame, and so for ever. One in view
//      that holds more detail than is drawn is decoded smaller instead. A closed
//      document's images go with it (md_images_forget, from md_layout_reset).
//
// Remote images (`http(s)://`) are never fetched: a placeholder says so.
//
// TWO WORKERS. A local file is read on the local worker. A path on
// an ALLOWED server (plat.path_auto_read == .Network: a UNC path or a mapped
// network drive whose server is in Local intranet / Trusted sites or on the safe
// list) is read only on the NETWORK worker, so a dropped share -- which holds the
// thread that asks for the redirector timeout, over 100 s per stat -- can never
// hold a local picture. A server whose read failed, or whose job ran past
// MD_NET_JOB_TIMEOUT, is down for MD_NET_DOWN: its requests are Missing at once
// and its queued jobs end with no I/O.
package main

import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import base "src:base"
import plat "src:platform"

MD_IMG_DECODE_CAP :: 64 * 1024 * 1024 // one image, as decoded: 4096 x 4096 RGBA
MD_IMG_FULL_MAX :: 4 * 1024 * 1024 // an image of a megapixel or less is never decoded smaller
MD_IMG_FILE_CAP :: 64 * 1024 * 1024 // one image file, read
MD_IMG_CACHE_CAP_DEFAULT :: 256 * 1024 * 1024 // all textures together
// ...and the total that is never passed, whatever is in view. A picture that would
// pass it is Too_Large until there is room (Md_Img.full).
MD_IMG_TOTAL_CAP_DEFAULT :: 2 * 1024 * 1024 * 1024
MD_IMG_MAX_ENTRIES :: 128
MD_NET_DOWN :: 60 * time.Second // a server whose read failed is not asked again for this long
MD_NET_JOB_TIMEOUT :: 10 * time.Second // a network job running longer marks its server down
MD_NET_DOWN_MAX :: 32 // servers the down cache holds; the one that ends first is evicted

// Said after "could not be loaded." when the format is the reason
// (plat.IMAGE_FORMATS_MARKDOWN).
MD_IMG_FORMATS_NOTE :: " Newtpad shows PNG, JPEG, GIF, WebP and BMP pictures."

// The cache's byte budget. A variable so mdimagetest can drive eviction with two
// small images instead of hundreds of megabytes.
g_md_img_cache_cap := MD_IMG_CACHE_CAP_DEFAULT
g_md_img_total_cap := MD_IMG_TOTAL_CAP_DEFAULT // the same, for imagelimittest

Md_Img_State :: enum u8 {
	Pending,
	Ready,
	Missing, // no such file (or it vanished before the worker read it)
	Failed, // not a picture that is decoded here; Md_Img.format says when it is the format
	Too_Large, // refused by plat.image_decode, MD_IMG_FILE_CAP or the total cap
}

// How large a picture is drawn, as md_image_size takes it: a `|300` or `|300x200`
// size, and the column. The zero value is full size.
Md_Img_Fit :: struct {
	sw, sh: int,
	col:    f32,
}

Md_Img :: struct {
	key:   string, // OWNED: the absolute path
	owner: rawptr, // the document that asked first (identity only): md_images_forget
	state: Md_Img_State,
	w, h:  int, // its own size, whatever it was decoded at
	tex:   plat.Image_Tex,
	bytes: int, // texture bytes, for the cap
	used:  u64, // g_md_img_tick when last drawn or laid out
	level: int, // how often the texture's sides were halved
	asked: int, // the level of the last decode asked for
	dw, dh: f32, // the largest it was drawn at tick `dtick`
	dtick: u64,
	shrink: bool, // over the cap with more detail than is drawn: its blocks ask again
	tried: bool, // ...once for each texture
	full:  bool, // Too_Large only because the total was reached
	need:  int, // ...and the bytes it needs
	net:   bool, // the key names a network path (allowed or not): md_images_trust_changed
	format: bool, // Failed, and the reason is the file's format
}

// A job reads a FILE (path, as the Markdown preview always has) or decodes BYTES
// it carries (the HTML reader's `data:` payload, still encoded: the worker decodes
// it). `formats` is the decode's container allowlist.
@(private = "file")
Md_Img_Job :: struct {
	key:     string, // OWNED by the job until posted back
	path:    string, // OWNED: the file to read; "" for a bytes job
	data:    string, // OWNED: a `data:` url; "" for a file job
	raw:     []u8, // OWNED: downloaded bytes (the HTML reader's remote image), still encoded
	formats: plat.Image_Formats,
	fit:     Md_Img_Fit,
	host:    [plat.SERVER_BUF]u8, // a network job: its server (the down cache's key)
	hlen:    int,
}

@(private = "file")
Md_Img_Result :: struct {
	key:   string, // OWNED; handed back to the main thread
	img:   plat.Image,
	state: Md_Img_State,
	format: bool, // Md_Img.format
}

g_md_imgs: [dynamic]Md_Img
g_md_img_gen: u64 // bumped whenever an entry's state changes: the layout key for image blocks
g_md_img_tick: u64
g_md_img_pipe: plat.Image_Pipeline
@(private = "file")
g_md_img_pipe_tried: bool

@(private = "file")
Md_Img_Queue :: struct {
	mu:          sync.Mutex,
	sema:        sync.Sema,
	jobs:        [dynamic]Md_Img_Job,
	results:     [dynamic]Md_Img_Result,
	th:          ^thread.Thread,
	inflight:    int,
	posted:      int, // the bytes of the decoded pictures in `results`
	net:         bool, // the network worker
	// The job running now (network worker): its server and when it started, for
	// the watchdog (md_img_net_watch). Under mu.
	busy:        bool,
	busy_at:     time.Tick,
	busy_host:   [plat.SERVER_BUF]u8,
	busy_hlen:   int,
	busy_marked: bool,
}

@(private = "file")
g_md_img_q: Md_Img_Queue
@(private = "file")
g_md_img_netq: Md_Img_Queue = {
	net = true,
}

// The down cache: servers whose read failed, until when. Both the main thread
// (a request) and the network worker (a queued job) read it.
@(private = "file")
Md_Net_Down :: struct {
	host:  [plat.SERVER_BUF]u8,
	hlen:  int,
	until: time.Tick,
}

@(private = "file")
g_md_net_down: struct {
	mu: sync.Mutex,
	e:  [MD_NET_DOWN_MAX]Md_Net_Down,
	n:  int,
}

md_net_is_down :: proc(host: string) -> bool {
	sync.mutex_lock(&g_md_net_down.mu)
	defer sync.mutex_unlock(&g_md_net_down.mu)
	now := base.tick()
	for i in 0 ..< g_md_net_down.n {
		e := &g_md_net_down.e[i]
		if string(e.host[:e.hlen]) == host {return time.tick_diff(now, e.until) > 0}
	}
	return false
}

@(optimization_mode = "favor_size")
md_net_mark_down :: proc(host: string) {
	if host == "" || len(host) > plat.SERVER_BUF {return}
	sync.mutex_lock(&g_md_net_down.mu)
	defer sync.mutex_unlock(&g_md_net_down.mu)
	until := time.tick_add(base.tick(), MD_NET_DOWN)
	slot := -1
	for i in 0 ..< g_md_net_down.n {
		if string(g_md_net_down.e[i].host[:g_md_net_down.e[i].hlen]) == host {slot = i}
	}
	if slot < 0 {
		if g_md_net_down.n < MD_NET_DOWN_MAX {
			slot = g_md_net_down.n
			g_md_net_down.n += 1
		} else {
			slot = 0 // the one that ends first goes
			for i in 1 ..< g_md_net_down.n {
				if time.tick_diff(g_md_net_down.e[i].until, g_md_net_down.e[slot].until) > 0 {slot = i}
			}
		}
	}
	e := &g_md_net_down.e[slot]
	e.hlen = copy(e.host[:], host)
	e.until = until
}

when NEWTPAD_TESTS {
	md_net_down_reset :: proc() {
		sync.mutex_lock(&g_md_net_down.mu)
		g_md_net_down.n = 0
		sync.mutex_unlock(&g_md_net_down.mu)
	}
	md_net_down_count :: proc() -> int {
		sync.mutex_lock(&g_md_net_down.mu)
		defer sync.mutex_unlock(&g_md_net_down.mu)
		return g_md_net_down.n
	}
}

// THE WATCHDOG, once per frame (trust_frame): a network job running past
// MD_NET_JOB_TIMEOUT marks its server down, so the jobs queued behind it for that
// server end with no I/O and new requests are Missing at once. The blocked read
// itself returns when Windows gives up (it is not canceled: CancelSynchronousIo
// could cancel the NEXT job's read by race).
// MD_NET_JOB_TIMEOUT; trusttest shortens it.
g_md_net_job_timeout := MD_NET_JOB_TIMEOUT

md_img_net_watch :: proc() {
	q := &g_md_img_netq
	host: [plat.SERVER_BUF]u8
	hl := 0
	sync.mutex_lock(&q.mu)
	if q.busy && !q.busy_marked && time.tick_since(q.busy_at) > g_md_net_job_timeout {
		q.busy_marked = true
		hl = copy(host[:], q.busy_host[:q.busy_hlen])
	}
	sync.mutex_unlock(&q.mu)
	if hl > 0 {
		md_net_mark_down(string(host[:hl]))
		base.log_warn("a picture on %s took over %d ms: the server is skipped for %d s", string(host[:hl]), int(g_md_net_job_timeout / time.Millisecond), int(MD_NET_DOWN / time.Second))
	}
}

when NEWTPAD_TESTS {
	// mdimagetest's view of the read. While md_img_test_root is set, the worker
	// touches only keys under it: any other key that reaches the read is counted
	// in md_img_test_foreign and NOT touched (the job posts Missing). So the test
	// counts what got past the door without a non-local path ever being opened --
	// even with the door in md_img_request sabotaged. Empty outside that test.
	md_img_test_root: string
	md_img_test_foreign: int // atomic: written on the worker thread
	md_img_test_decodes: int // atomic: image_decode calls (htmlshadowtest: a shadow swap decodes nothing)
	md_img_test_reads: int // atomic: files the worker read (htmlimagetest: a data: image reads none)
	// trusttest's network read: while set, a NETWORK job calls this instead of the
	// file system (nothing is opened), and md_img_test_net_reads counts the calls.
	// It may sleep, to stand for a dropped share. `err` is the Win32 error a real
	// stat would give (0 on success): only a network one marks the server down.
	// nil outside the tests and a driven instance (drive.odin's fake share).
	md_img_net_fake: proc(path: string) -> (data: []u8, ok: bool, err: u32)
	md_img_test_net_reads: int // atomic
}

@(private = "file")
@(optimization_mode = "favor_size")
md_img_worker :: proc(t: ^thread.Thread) {
	q := (^Md_Img_Queue)(t.data)
	for {
		sync.sema_wait(&q.sema)
		sync.mutex_lock(&q.mu)
		if len(q.jobs) == 0 {
			sync.mutex_unlock(&q.mu)
			continue
		}
		job := pop_front(&q.jobs)
		host := string(job.host[:job.hlen])
		if q.net {
			q.busy, q.busy_at, q.busy_marked = true, base.tick(), false
			q.busy_hlen = copy(q.busy_host[:], host)
		}
		sync.mutex_unlock(&q.mu)

		res := Md_Img_Result{key = job.key, state = .Failed}
		data: []u8
		got := false
		if job.raw != nil {
			// Downloaded bytes (html_net): decoded as they are, nothing is read.
			data, got = job.raw, true
		} else if job.path == "" {
			// A bytes job: nothing is read, from disk or anywhere else.
			when HTML_VIEW {data, got = base.html_data_url_bytes(job.data)}
			delete(job.data)
			if !got {res.state = .Failed}
		} else if q.net && md_net_is_down(host) {
			// A queued job for a server that went down meanwhile: no I/O.
			res.state = .Missing
			delete(job.path)
		} else {
			read := true
			faked := false
			err: u32 // the stat's Win32 error: a network one marks the server down
			when NEWTPAD_TESTS {
				if q.net && md_img_net_fake != nil {
					faked = true
					read = false
					sync.atomic_add(&md_img_test_net_reads, 1)
					data, got, err = md_img_net_fake(job.path)
					res.state = .Ready if got else .Missing
				}
				// (`file`, not `job.path`, in the has_prefix: filetypeseamtest reads a
				// has_prefix on a "path" as an extension test.)
				file := job.path
				if !faked && md_img_test_root != "" && !strings.has_prefix(file, md_img_test_root) {
					read = false
					sync.atomic_add(&md_img_test_foreign, 1)
				}
			}
			st: plat.File_Stamp
			if read {st, err = plat.file_stamp_err(job.path)}
			switch {
			case faked:
			case !read || !st.ok:
				res.state = .Missing
			case st.size > MD_IMG_FILE_CAP:
				res.state = .Too_Large
			case:
				when NEWTPAD_TESTS {sync.atomic_add(&md_img_test_reads, 1)}
				// The size that was checked, not the file's size now: it can have grown.
				data, got = plat.file_read_range(job.path, 0, int(st.size))
				if !got {
					delete(data)
					res.state = .Missing
				}
			}
			// The SERVER failed (not one file): it is down for MD_NET_DOWN. A missing
			// file on a live server is only that picture's "could not be found"; a
			// typo must not take the server's other pictures with it.
			if q.net && res.state == .Missing && plat.file_error_is_network(err) {md_net_mark_down(host)}
			delete(job.path)
		}
		if got {
			// Decoded pictures wait in `results` for the next frame. When no frame
			// comes (a dialog of Windows' own is up), they stop at what the cache may
			// hold: this decode waits until they are taken.
			for {
				sync.mutex_lock(&q.mu)
				full := q.posted > 0 && q.posted >= g_md_img_cache_cap
				// This wait is ours, not the server's: the watchdog starts again.
				if full {q.busy_at = base.tick()}
				sync.mutex_unlock(&q.mu)
				if !full {break}
				time.sleep(5 * time.Millisecond)
			}
			when NEWTPAD_TESTS {sync.atomic_add(&md_img_test_decodes, 1)}
			img, err := plat.image_decode(data, MD_IMG_DECODE_CAP, job.formats, {md_img_pick, &job.fit})
			delete(data)
			#partial switch err {
			case .None:
				res.img, res.state = img, .Ready
			case .Too_Large:
				res.state = .Too_Large
			case:
				res.state = .Failed
				res.format = err == .Format
			}
		}
		sync.mutex_lock(&q.mu)
		append(&q.results, res)
		q.posted += len(res.img.pixels)
		q.busy = false
		sync.mutex_unlock(&q.mu)
		free_all(context.temp_allocator) // wide paths from the stat and the read
	}
}

@(private = "file")
md_img_find :: proc(key: string) -> int {
	for &e, i in g_md_imgs {if e.key == key {return i}}
	return -1
}

// Who owns an image `doc` asks for: the document itself, or for the HTML reader's
// shadow the REAL tab (review #2). A shadow is replaced at every rebuild; its tab
// is not, and the tab's doc_close forgets the images. So a rebuild keeps them Ready.
md_img_owner :: proc(doc: ^Document) -> rawptr {
	if is_shadow(doc) && doc.html_out.owner != nil {return doc.html_out.owner}
	return rawptr(doc)
}

// How often to halve a w x h picture that is drawn as `fit` says: the smallest
// that still has a pixel for each one drawn, and in any case one that is within
// MD_IMG_DECODE_CAP. The one producer: the worker asks it before it decodes, and a
// layout asks it whether what was decoded still does.
md_img_level :: proc(w, h: int, fit: Md_Img_Fit) -> (level: int) {
	if w <= 0 || h <= 0 || w > plat.IMAGE_SIDE_MAX || h > plat.IMAGE_SIDE_MAX {return 0}
	if fit.col > 0 && w * h * 4 > MD_IMG_FULL_MAX {
		dw, dh := md_image_size(w, h, fit.sw, fit.sh, fit.col)
		for level < 14 && f32(plat.image_side(w, level + 1)) >= dw && f32(plat.image_side(h, level + 1)) >= dh {level += 1}
	}
	for level < 14 && plat.image_side(w, level) * plat.image_side(h, level) * 4 > MD_IMG_DECODE_CAP {level += 1}
	return
}

@(private = "file")
md_img_pick :: proc(user: rawptr, w, h: int) -> int {return md_img_level(w, h, (^Md_Img_Fit)(user)^)}

// Must this cached picture be decoded again for a block that draws it as `fit`?
// With more detail, or, over the cap, with less. Notes what is asked for, so the
// next block and the next frame do not ask the same again.
@(private = "file")
md_img_refit :: proc(e: ^Md_Img, fit: Md_Img_Fit) -> bool {
	if e.state != .Ready {return false}
	level := md_img_level(e.w, e.h, fit)
	less := e.shrink && level > e.level
	e.shrink = false
	if level >= e.asked && !less {return false}
	e.asked = level
	return true
}

// Was the entry drawn or laid out in the last frame? md_images_merge runs first in
// a frame and has already counted it, so the last frame's tick is one less.
@(private = "file")
md_img_in_view :: proc(e: ^Md_Img) -> bool {return e.used + 1 >= g_md_img_tick}

// Must a block that shows this key be laid out again? Its texture is gone, or it is
// to be decoded smaller, which only the layout can ask for (it has the source).
md_img_lay_again :: proc(key: string) -> bool {
	e := md_img_peek(key)
	return e == nil || e.shrink
}

// The cache entry for `abs`, queueing a decode on a miss. Never blocks, never
// reads the file.
//
// The decode is held to `formats`. The HTML reader's request names its
// own, shorter list, and its entry is keyed apart from the Markdown preview's
// entry for the same file (md_img_reader_key), so an image decoded for a note is
// never shown to the reader, nor the reverse.
@(optimization_mode = "favor_size")
md_img_request :: proc(doc: ^Document, abs: string, formats := plat.IMAGE_FORMATS_MARKDOWN, fit := Md_Img_Fit{}) -> ^Md_Img {
	key := abs if formats == plat.IMAGE_FORMATS_MARKDOWN else md_img_reader_key(abs)
	have := md_img_hit(key)
	if have != nil && !md_img_refit(have, fit) {return have}
	// THE DOOR: a path from the document's text that may not
	// be read without a user action -- device, a UNC path or a mapped network drive
	// whose server is not allowed -- is never queued. Opening `\\host\share\x.png`
	// starts an SMB session that sends the user's NTLM credentials to `host`, on a
	// file that was only previewed. It is an entry in the Missing state at once, so
	// the block shows the same "could not be found" notice as an absent file. An
	// ALLOWED server's path goes to the network worker, never the local one.
	hb: [plat.SERVER_BUF]u8
	host, is_net := plat.path_net_server(abs, hb[:])
	switch plat.path_auto_read(abs) {
	case .Local:
		return md_img_queue(doc, key, Md_Img_Job{path = strings.clone(abs), formats = formats, fit = fit}, have)
	case .Network:
		if !md_net_is_down(host) {
			job := Md_Img_Job{path = strings.clone(abs), formats = formats, fit = fit}
			job.hlen = copy(job.host[:], host)
			e := md_img_queue(doc, key, job, have, &g_md_img_netq)
			e.net = true
			return e
		}
	case .Refused:
	}
	if have != nil {return have} // it cannot be read again now: what is shown stays
	append(&g_md_imgs, Md_Img{key = strings.clone(key), owner = md_img_owner(doc), state = .Missing, used = g_md_img_tick, net = is_net})
	return &g_md_imgs[len(g_md_imgs) - 1]
}

// The safe list changed (trust_frame; a zone answer moves the same gen, but
// pictures never read the zone): a network
// picture whose server's allowed-ness no longer matches what the entry holds is
// dropped, so the next layout asks again -- a removed server's pictures go, a
// newly allowed one's load. A Missing entry for a server that is down comes back
// Missing with no I/O: the down cache answers.
md_images_trust_changed :: proc() {
	dropped := false
	for i := len(g_md_imgs) - 1; i >= 0; i -= 1 {
		e := &g_md_imgs[i]
		if !e.net || e.state == .Pending {continue}
		p := e.key[5:] if strings.has_prefix(e.key, "html|") else e.key
		allowed := plat.path_auto_read(p) == .Network
		if allowed == (e.state == .Missing) {
			md_img_drop(i)
			dropped = true
		}
	}
	if dropped {g_md_img_gen += 1}
}

// The HTML reader's `data:` image: a BYTES job, keyed by the
// converter's hash of the url and its length -- never the payload, so a lookup
// never compares megabytes. `url` is copied into the job: the shadow that holds it
// may be freed before the worker runs. Nothing is read from any file.
@(optimization_mode = "favor_size")
md_img_request_data :: proc(doc: ^Document, key, url: string, fit := Md_Img_Fit{}) -> ^Md_Img {
	have := md_img_hit(key)
	if have != nil && !md_img_refit(have, fit) {return have}
	return md_img_queue(doc, key, Md_Img_Job{data = strings.clone(url), formats = plat.IMAGE_FORMATS_READER, fit = fit}, have)
}

// The HTML reader's remote image, downloaded (html_net.odin): a bytes job over a
// COPY of `bytes` (the download cache may evict its own before the worker runs),
// held to the reader's formats. Nothing is read, nothing is fetched here.
@(optimization_mode = "favor_size")
md_img_request_bytes :: proc(doc: ^Document, key: string, bytes: []u8, fit := Md_Img_Fit{}) -> ^Md_Img {
	have := md_img_hit(key)
	if have != nil && !md_img_refit(have, fit) {return have}
	raw := make([]u8, len(bytes))
	copy(raw, bytes)
	return md_img_queue(doc, key, Md_Img_Job{raw = raw, formats = plat.IMAGE_FORMATS_READER, fit = fit}, have)
}

// The reader's cache key for a local file: `|` is not a path character, so no
// Markdown key can equal it.
@(optimization_mode = "favor_size")
md_img_reader_key :: proc(abs: string) -> string {
	return strings.concatenate({"html|", abs}, context.temp_allocator)
}

// A cache hit, marked used; or nil, with room made for the entry the caller adds.
@(private = "file")
md_img_hit :: proc(key: string) -> ^Md_Img {
	if i := md_img_find(key); i >= 0 {
		g_md_imgs[i].used = g_md_img_tick
		return &g_md_imgs[i]
	}
	// With that many in view, the list grows: see md_img_evict_one.
	if len(g_md_imgs) >= MD_IMG_MAX_ENTRIES {md_img_evict_one()}
	return nil
}

// Hand `job` (its strings owned) to the worker, for a new Pending entry, or for
// `have`: a picture that is shown and is decoded once more at another size.
@(private = "file")
@(optimization_mode = "favor_size")
md_img_queue :: proc(doc: ^Document, key: string, job: Md_Img_Job, have: ^Md_Img = nil, queue: ^Md_Img_Queue = nil) -> ^Md_Img {
	job := job
	q := queue if queue != nil else &g_md_img_q
	if have == nil {append(&g_md_imgs, Md_Img{key = strings.clone(key), owner = md_img_owner(doc), state = .Pending, used = g_md_img_tick})}
	if q.th == nil {
		q.th = thread.create(md_img_worker)
		q.th.data = q
		thread.start(q.th)
	}
	job.key = strings.clone(key)
	sync.mutex_lock(&q.mu)
	append(&q.jobs, job)
	q.inflight += 1
	sync.mutex_unlock(&q.mu)
	sync.sema_post(&q.sema)
	return have if have != nil else &g_md_imgs[len(g_md_imgs) - 1]
}

// Look up without queueing (the draw: a block laid out Ready whose texture was
// since evicted re-requests through md_img_request, from the layout path only).
md_img_peek :: proc(abs: string) -> ^Md_Img {
	if i := md_img_find(abs); i >= 0 {return &g_md_imgs[i]}
	return nil
}

// Decodes queued or posted and not yet merged: main keeps its short poll while
// this holds, so a decode that lands while the user is idle still shows.
md_images_pending :: proc() -> bool {
	for q in ([]^Md_Img_Queue{&g_md_img_q, &g_md_img_netq}) {
		sync.mutex_lock(&q.mu)
		n := q.inflight
		sync.mutex_unlock(&q.mu)
		if n > 0 {return true}
	}
	return false
}

// THE MERGE POINT: once per frame, main thread, before the draw.
md_images_merge :: proc(gfx: ^plat.Gfx) {
	g_md_img_tick += 1
	results := make([dynamic]Md_Img_Result, 0, 0, context.temp_allocator)
	for q in ([]^Md_Img_Queue{&g_md_img_q, &g_md_img_netq}) {
		sync.mutex_lock(&q.mu)
		append(&results, ..q.results[:])
		q.inflight -= len(q.results)
		q.posted = 0
		clear(&q.results)
		sync.mutex_unlock(&q.mu)
	}
	for &r in results {
		defer delete(r.key)
		defer if r.img.pixels != nil {delete(r.img.pixels)}
		i := md_img_find(r.key)
		if i < 0 {continue} // forgotten (its document closed) while decoding
		e := &g_md_imgs[i]
		others := md_images_bytes() - (e.bytes if e.state == .Ready else 0)
		if e.state == .Ready {
			// Decoded again at another size: the new texture takes the old one's place,
			// if it is the one asked for last, or has more detail. (Dropped and asked
			// again while decoding, one entry can also get the same result twice.) A file
			// that was replaced by a picture of another size is another picture: its size
			// goes with its texture, and its block is laid out again.
			other := r.state == .Ready && (r.img.w != e.w || r.img.h != e.h)
			if r.state != .Ready || !other && (r.img.level != e.asked && r.img.level >= e.level || r.img.level == e.level) {continue}
			if others + len(r.img.pixels) > g_md_img_total_cap {continue}
			if tex, ok := plat.image_tex_create(gfx, r.img); ok {
				plat.image_tex_free(&e.tex)
				e.tex, e.bytes, e.level, e.tried = tex, len(r.img.pixels), r.img.level, false
				if other {
					e.w, e.h, e.format, e.asked = r.img.w, r.img.h, r.format, r.img.level
					g_md_img_gen += 1
				}
			}
			continue
		}
		if e.state != .Pending {continue}
		e.state, e.w, e.h, e.format = r.state, r.img.w, r.img.h, r.format
		e.level, e.asked = r.img.level, r.img.level
		e.used = g_md_img_tick // just landed: in view until a frame passes without it
		if r.state == .Ready && others + len(r.img.pixels) > g_md_img_total_cap {
			e.state, e.full, e.need = .Too_Large, true, len(r.img.pixels)
		} else if r.state == .Ready {
			tex, ok := plat.image_tex_create(gfx, r.img)
			if ok {
				e.tex, e.bytes = tex, len(r.img.pixels)
			} else {
				e.state = .Failed
			}
		}
		g_md_img_gen += 1
	}
	total := md_images_bytes()
	for total > g_md_img_cache_cap {
		freed := md_img_evict_one(textures = true)
		if freed <= 0 {break}
		total -= freed
	}
	for i := len(g_md_imgs) - 1; i >= 0; i -= 1 {
		e := &g_md_imgs[i]
		if e.full && total + e.need <= g_md_img_total_cap {
			// There is room for one that was refused: its block asks for it again.
			md_img_drop(i)
			g_md_img_gen += 1
			continue
		}
		// Still over the cap: everything left is in view. One that was drawn smaller
		// than it was decoded for (the window became narrower) is decoded again.
		if total > g_md_img_cache_cap && e.state == .Ready && !e.tried && e.dw > 0 && e.dtick + 1 >= g_md_img_tick {
			if md_img_level(e.w, e.h, {sw = int(e.dw + 0.99), sh = int(e.dh + 0.99), col = e.dw + 1}) > e.level {e.shrink, e.tried = true, true}
		}
	}
}

// Drop the least recently used entry that is not in view; `textures`: one that holds
// a texture. Returns the bytes freed, 0 when there was none to drop.
@(private = "file")
md_img_evict_one :: proc(textures := false) -> int {
	best := -1
	for &e, i in g_md_imgs {
		if e.state == .Pending {continue} // a job holds its key: it must find its entry
		if md_img_in_view(&e) || textures && e.bytes == 0 {continue}
		if best < 0 || e.used < g_md_imgs[best].used {best = i}
	}
	if best < 0 {return 0}
	n := g_md_imgs[best].bytes
	md_img_drop(best)
	g_md_img_gen += 1
	return n
}

@(private = "file")
md_img_drop :: proc(i: int) {
	e := &g_md_imgs[i]
	plat.image_tex_free(&e.tex)
	delete(e.key)
	unordered_remove(&g_md_imgs, i)
}

// A document closed: its images go (they are re-decoded if another tab shows them).
md_images_forget :: proc(doc: ^Document) {
	for i := len(g_md_imgs) - 1; i >= 0; i -= 1 {
		// A pending one too: its job holds its own key, and the merge skips a result
		// whose entry is gone.
		if g_md_imgs[i].owner == rawptr(doc) {md_img_drop(i)}
	}
}

// The device was lost (device_recover): every texture and the pipeline belonged
// to it. The entries go, as eviction drops them, and are decoded again when next
// laid out. A pending one stays: its job finds it and uploads to the new device.
md_images_device_lost :: proc() {
	for i := len(g_md_imgs) - 1; i >= 0; i -= 1 {
		if g_md_imgs[i].state != .Pending {md_img_drop(i)}
	}
	plat.image_pipeline_release(&g_md_img_pipe)
	g_md_img_pipe_tried = false
	g_md_img_gen += 1
}

// The texture bytes the cache holds, for mdimagetest.
md_images_bytes :: proc() -> int {
	n := 0
	for e in g_md_imgs {n += e.bytes}
	return n
}

// Draw a Ready image; lazily builds the pipeline on the first image ever drawn.
md_img_draw :: proc(gfx: ^plat.Gfx, e: ^Md_Img, x, y, w, h: f32, v1: f32 = 1) {
	if e == nil || e.state != .Ready {return}
	if !g_md_img_pipe.ok && !g_md_img_pipe_tried {
		g_md_img_pipe_tried = true
		g_md_img_pipe, _ = plat.image_pipeline_init(gfx)
	}
	e.used = g_md_img_tick
	if e.dtick != g_md_img_tick {e.dtick, e.dw, e.dh = g_md_img_tick, 0, 0}
	e.dw, e.dh = max(e.dw, w), max(e.dh, h)
	when NEWTPAD_TESTS {g_md_img_drawn_test = {x, y, w, h * v1}}
	plat.image_draw(gfx, &g_md_img_pipe, &e.tex, x, y, w, h * v1, 0, v1)
}

// The last picture's rectangle as drawn (mdreadtest).
when NEWTPAD_TESTS {g_md_img_drawn_test: [4]f32}

// --- the embed syntax ------------------------------------------------------------------

Md_Embed_Kind :: enum u8 {
	None,
	Image,
	Note,
}

Md_Embed :: struct {
	kind:   Md_Embed_Kind,
	target: string, // the path / note name as written (slices the block's source)
	wiki:   bool, // ![[...]] rather than ![alt](...)
	remote: bool, // a URL with a scheme: never fetched
	sw, sh: int, // a `|300` / `|300x200` size, 0 when absent
}

MD_IMAGE_EXTS :: [?]string{".png", ".jpg", ".jpeg", ".gif", ".bmp", ".webp", ".svg"}

md_is_image_name :: proc(s: string) -> bool {
	l := strings.to_lower(s, context.temp_allocator)
	for x in MD_IMAGE_EXTS {if strings.has_suffix(l, x) {return true}}
	return false
}

// `|300` or `|300x200`: the size suffix of an embed or an image's alt text.
@(private = "file")
md_embed_size :: proc(s: string) -> (w, h: int, ok: bool) {
	if len(s) == 0 {return}
	x := base.find_byte(s, 'x')
	num :: proc(t: string) -> (int, bool) {
		if len(t) == 0 || len(t) > 6 {return 0, false}
		v := 0
		for c in t {
			if c < '0' || c > '9' {return 0, false}
			v = v * 10 + int(c - '0')
		}
		return v, true
	}
	if x < 0 {
		w, ok = num(s)
		return
	}
	a, aok := num(s[:x])
	b, bok := num(s[x + 1:])
	return a, b, aok && bok
}

// A paragraph that is exactly one embed: `![[x]]`, `![[x|300]]`, `![alt](path)`,
// the last one read as every link is (base.md_link_read): a title, `<a b.png>`.
// Anything else -- text around it, two of them -- is not a block embed.
md_embed_of :: proc(content: string) -> (e: Md_Embed, ok: bool) {
	t := strings.trim_space(content)
	if strings.contains_any(t, "\n") {return}
	if strings.has_prefix(t, "![[") && strings.has_suffix(t, "]]") && len(t) > 5 {
		inner := t[3:len(t) - 2]
		if strings.contains(inner, "]]") {return}
		e.wiki = true
		e.target = inner
		if bar := base.find_byte(inner, '|'); bar >= 0 {
			e.target = inner[:bar]
			e.sw, e.sh, _ = md_embed_size(inner[bar + 1:])
		}
		e.kind = .Image if md_is_image_name(e.target) else .Note
		return e, len(e.target) > 0
	}
	if strings.has_prefix(t, "![") && strings.has_suffix(t, ")") {
		if l, lok := base.md_link_read(t, 1); lok && l.strict && l.next == len(t) && l.addr[1] > l.addr[0] {
			alt := t[l.label[0]:l.label[1]]
			if bar := base.find_last_byte(alt, '|'); bar >= 0 {e.sw, e.sh, _ = md_embed_size(alt[bar + 1:])}
			e.target = base.md_link_address(t, l)
			e.kind = .Image
			e.remote = md_url_external(e.target)
			return e, true
		}
		// An alt text with a loose bracket in it (`![a]b](x.png)`).
		rb := strings.index(t, "](")
		if rb < 0 {return}
		alt := t[2:rb]
		url := t[rb + 2:len(t) - 1]
		if strings.contains_any(url, " ()") || len(url) == 0 {return}
		if bar := base.find_last_byte(alt, '|'); bar >= 0 {e.sw, e.sh, _ = md_embed_size(alt[bar + 1:])}
		e.target = url
		e.kind = .Image
		e.remote = md_url_external(url)
		return e, true
	}
	return
}

// The size an image is shown at (Obsidian): its natural size, a `|w` suffix
// keeping the aspect, a `|wxh` suffix exactly, and never wider than the column
// (scaled, aspect kept).
md_image_size :: proc(nw, nh, sw, sh: int, col: f32) -> (w, h: f32) {
	w, h = f32(nw), f32(nh)
	if sw > 0 && sh > 0 {
		w, h = f32(sw), f32(sh)
	} else if sw > 0 && nw > 0 {
		w, h = f32(sw), f32(sw) * f32(nh) / f32(nw)
	}
	if w > col && w > 0 {
		h = h * col / w
		w = col
	}
	return
}

// --- the embed block's layout -------------------------------------------------------------

md_embed_px :: proc(m: ^Md_Metrics) -> f32 {return md_scale(m.s, 0.875)} // the notice's 14 px at 16
md_embed_pad :: proc(m: ^Md_Metrics) -> f32 {return md_scale(m.s, 0.5)} // 8 px at 16
MD_EMBED_BORDER :: 2 // a note embed's accent left border, px at 100%
MD_EMBED_INSET :: 24 // ...and its content's inset past it

// Draft one embed block. Called from md_layout_build's span stage; sets e.embed,
// e.embed_msg, e.indent and the image fields, and appends at most one span.
md_embed_layout :: proc(e: ^Md_Layout, doc: ^Document, m: ^Md_Metrics, emb: Md_Embed, sb: ^strings.Builder, draft: ^[dynamic]Md_Draft_Span, measure: f32) {
	e.embed = emb
	abs, exists, aok := "", false, false
	if !emb.remote {
		if emb.wiki {
			abs, exists, aok = md_wiki_abs(doc, emb.target)
			// `![[x.png]]` in a note on a share: a network sibling is never
			// stat'd, so its existence is unknown here; the image door decides and
			// the worker's read reports a missing file, as for a Markdown image.
			hb: [plat.SERVER_BUF]u8
			if aok && !exists && emb.kind == .Image {
				if _, net := plat.path_net_server(abs, hb[:]); net {exists = true}
			}
		} else if a, ok := link_target_path(doc, emb.target); ok {
			// No stat on this thread: the worker's read reports a missing file.
			abs, aok, exists = a, true, true
		}
	}
	name := emb.target
	if emb.wiki && emb.kind == .Note {if k := strings.index_any(name, "#^"); k > 0 {name = name[:k]}}
	msg, act, act_url := "", "", ""
	switch {
	case is_shadow(doc):
		// H6: the shadow's `nwt:N` image, resolved through the
		// converter's resource table. A shown, waiting or dropped image returns "";
		// a remote one's placeholder may carry an action, its own span below.
		msg, act, act_url = html_embed(e, doc, emb, measure)
		if msg == "" {return}
	case emb.kind == .Note && aok && exists:
		// P2: a box with an accent left border showing the target's name; Ctrl+click
		// opens it (the span is .Wiki, so the link producer gives it md_wiki_hit). No
		// transclusion.
		e.indent += sx(MD_EMBED_BORDER + MD_EMBED_INSET)
		off := strings.builder_len(sb^)
		lbl := md_wiki_label(emb.target)
		strings.write_string(sb, lbl)
		uoff := strings.builder_len(sb^)
		strings.write_string(sb, emb.target)
		append(draft, Md_Draft_Span{off = off, len = len(lbl), style = {.Wiki, .Bold}, color = g_theme[.Md_Text], px = m.body, set = .Body_Bold, url_off = uoff, url_len = len(emb.target)})
		return
	case emb.kind == .Note:
		// Obsidian adds "Click to create"; Newtpad creates nothing (ledgered).
		msg = strings.concatenate({"“", name, "” is not created yet."}, context.temp_allocator)
	case emb.remote:
		msg = strings.concatenate({"Remote image not loaded: ", name}, context.temp_allocator)
	case !aok || !exists:
		msg = strings.concatenate({"“", name, "” could not be found."}, context.temp_allocator)
	case:
		img := md_img_request(doc, abs, fit = {emb.sw, emb.sh, max(1, measure - e.indent)})
		e.img_gen = g_md_img_gen
		switch img.state {
		case .Pending:
			e.img_wait = true
		case .Ready:
			e.img_key = strings.clone(abs)
			e.img_w, e.img_h = md_image_size(img.w, img.h, emb.sw, emb.sh, max(1, measure - e.indent))
		case .Missing:
			msg = strings.concatenate({"“", name, "” could not be found."}, context.temp_allocator)
		case .Failed:
			msg = strings.concatenate({"“", name, "” could not be loaded.", MD_IMG_FORMATS_NOTE if img.format else ""}, context.temp_allocator)
		case .Too_Large:
			e.img_wait = img.full // asked again when there is room
			msg = strings.concatenate({"“", name, "” is too large to show."}, context.temp_allocator)
		}
		if msg == "" {return}
	}
	e.embed_msg = true
	off := strings.builder_len(sb^)
	strings.write_string(sb, msg)
	d := Md_Draft_Span{off = off, len = len(msg), color = g_theme[.Md_Secondary], px = md_embed_px(m), set = .Body}
	if emb.kind == .Note {
		// A missing note is still Ctrl+clickable: it says there is no such note.
		d.style = {.Wiki}
		d.url_off = strings.builder_len(sb^)
		d.url_len = len(emb.target)
		strings.write_string(sb, emb.target)
	}
	append(draft, d)
	if act != "" {
		// The action: one span in the link color, after the message on its line.
		// md_block_links makes its hit from this span's boxes and nothing else, so
		// what is drawn and what a click reaches are one rectangle.
		aoff := strings.builder_len(sb^)
		strings.write_string(sb, act)
		uoff := strings.builder_len(sb^)
		strings.write_string(sb, act_url)
		append(draft, Md_Draft_Span{off = aoff, len = len(act), style = {.Allow}, color = g_theme[.Link], px = md_embed_px(m), set = .Body, url_off = uoff, url_len = len(act_url)})
	}
}
