#+build-project-name !product
package base

import "core:testing"

// Spec the design. Sabotage: html_seen_ok returning `found` alone (no throttle) fails
// the "typed now" and "999 ms" cases.
@(test)
html_seen_throttle :: proc(t: ^testing.T) {
	s: Html_Seen
	defer html_seen_destroy(&s)
	// Typing a URL a character at a time: each prefix is a new hash, seen once.
	for k in 0 ..< 20 {
		h := u64(1000 + k)
		html_seen_note(&s, {h}, i64(k * 100), false)
		testing.expectf(t, !html_seen_ok(&s, h, i64(k * 100)), "keystroke %d: a URL typed now is not fetched", k)
		if k > 0 {testing.expectf(t, !html_seen_ok(&s, u64(1000 + k - 1), i64(k * 100)), "keystroke %d: the previous prefix is forgotten", k)}
		testing.expectf(t, len(s.first) == 1, "keystroke %d: only the newest shadow's URLs are kept (%d)", k, len(s.first))
	}
	last := u64(1019)
	testing.expect(t, !html_seen_ok(&s, last, 1900 + 999), "999 ms stable: not yet")
	ms, ok := html_seen_wait_ms(&s, 1900 + 400)
	testing.expectf(t, ok && ms == 600, "the wake-up is 600 ms away (%d, %v)", ms, ok)
	testing.expect(t, html_seen_ok(&s, last, 1900 + 1000), "1 s stable: fetched")
	// Still in later shadows (another edit elsewhere): keeps its first time.
	html_seen_note(&s, {last, 7}, 2500, false)
	testing.expect(t, html_seen_ok(&s, last, 2950), "kept across shadows that still hold it")
	testing.expect(t, !html_seen_ok(&s, 7, 2950), "a newcomer waits its own second")
	// Gone from one shadow: its second starts over.
	html_seen_note(&s, {7}, 3000, false)
	html_seen_note(&s, {last, 7}, 3100, false)
	testing.expect(t, !html_seen_ok(&s, last, 3200), "absent once, then back: waits again")
	// The unedited bytes: everything at once, and it stays so.
	html_seen_note(&s, {42, 43}, 5000, true)
	testing.expect(t, html_seen_ok(&s, 42, 5000) && html_seen_ok(&s, 43, 5000), "unedited: fetched at once")
	html_seen_note(&s, {42, 44}, 5100, false)
	testing.expect(t, html_seen_ok(&s, 42, 5100) && !html_seen_ok(&s, 44, 5100), "after an edit: the unedited URL stays allowed, a new one waits")
	_, waiting := html_seen_wait_ms(&s, 6200)
	testing.expect(t, !waiting, "nothing waits once the newcomer's second is over")
	testing.expect(t, !html_seen_ok(&s, 99, 9999), "a URL never seen is never fetched")
}
