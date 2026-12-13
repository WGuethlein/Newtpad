// Layer: base -- the HTML reader's typing throttle (spec §6.6, review #12). Pure;
// the clock is a parameter.
//
// Typing `<img src="https://example.com/a.png">` in Split makes a new remote URL
// per keystroke (`https://e`, `https://ex`, ...), and fetching each would be a DNS
// lookup per keystroke for a name the user never meant. So a remote URL may be
// fetched only when
//
//   - it was in a shadow built from the tab's UNEDITED bytes (the revision of the
//     last open, reload or save): the page as it is on disk, or
//   - it has been in EVERY shadow since it first appeared, for HTML_SEEN_MS.
//
// A URL missing from a newer shadow is forgotten, so typing past it and back
// starts its second over.
package base

HTML_SEEN_MS :: 1000

Html_Seen :: struct {
	first: map[u64]i64, // url hash -> when it first appeared (ms); min(i64): from unedited bytes
}

// A new shadow's remote URLs (their hashes), at `now_ms`. `unedited`: the shadow
// came from the tab's unedited bytes.
@(optimization_mode = "favor_size")
html_seen_note :: proc(s: ^Html_Seen, hashes: []u64, now_ms: i64, unedited: bool) {
	next := make(map[u64]i64, len(hashes))
	for h in hashes {
		t, found := s.first[h]
		if !found {t = now_ms}
		if unedited {t = min(i64)}
		next[h] = t
	}
	delete(s.first)
	s.first = next
}

// May the URL with this hash be fetched now?
@(optimization_mode = "favor_size")
html_seen_ok :: proc(s: ^Html_Seen, hash: u64, now_ms: i64) -> bool {
	t, found := s.first[hash]
	return found && (t == min(i64) || now_ms - t >= HTML_SEEN_MS)
}

// How long until the next URL that is waiting becomes fetchable; ok false when
// none waits. The frame loop wakes then, so a URL typed and left alone loads.
@(optimization_mode = "favor_size")
html_seen_wait_ms :: proc(s: ^Html_Seen, now_ms: i64) -> (ms: i64, ok: bool) {
	for _, t in s.first {
		if t == min(i64) || now_ms - t >= HTML_SEEN_MS {continue}
		left := HTML_SEEN_MS - (now_ms - t)
		if !ok || left < ms {ms, ok = left, true}
	}
	return
}

html_seen_destroy :: proc(s: ^Html_Seen) {
	delete(s.first)
	s.first = nil
}
