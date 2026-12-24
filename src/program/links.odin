// Layer: program — clickable links and file paths.
//
// The files Newtpad exists for are full of paths: build logs, stack traces,
// linter output, config files. Following one meant selecting, copying and
// opening it by hand. Ctrl+click now does it. See the project notes for the decisions
// this was built to.
//
// Two rules shape everything here:
//
//  1. **Detection is viewport-scoped.** Only visible lines are scanned, per
//     frame, bounded by the visible cell range — never the whole document, and
//     never a whole line, because one "line" can be 100 MB.
//  2. **Never hand an arbitrary path to the shell.** Text the user is reading
//     may have been written by anyone. A text-ish file opens in a tab, anything
//     else is revealed in Explorer, and only whitelisted URL schemes reach the
//     browser.
//  3. **Never stat a network target.** Same threat model as (2), different
//     weapon: `GetFileAttributesW` on an unreachable UNC host blocks the caller
//     for the redirector timeout (>100 s measured), and the caller here is the
//     UI thread. link_resolve refuses UNC paths and DRIVE_REMOTE letters
//     outright, so `\\deadhost\share\out.log` in a build log costs nothing. A
//     USB stick, a RAM disk and an ordinary fixed drive are all still resolved —
//     see plat.path_is_local and OWED below.
//
// NETWORK LINKS. A UNC or mapped-network-drive target -- written as
// such, or a relative link anchored under a document on a share -- is decorated
// by its SHAPE (plat.path_net_server names its server) and never stat'd here: so
// "underlined" means "Ctrl+click will open it or ask", not "it exists". The click
// goes through link_net_route: an allowed server's target is revealed in
// Explorer, any other asks first (trust.odin). OWED: an async stat for network
// targets (a worker feeding link_cache) would make "it exists" true again.
package main

import fmt "src:say"
import "core:strings"
import base "src:base"
import plat "src:platform"

Link_Kind :: enum u8 {
	URL, // http://, https://, mailto:
	Path, // absolute (C:\...), UNC (\\server\...), or relative to the document
	Line_Ref, // any of the above with a :123 or :123:45 suffix
}

// How links are shown. Activation is always Ctrl+click (a plain click still
// edits), so this only governs the visual affordance, which VS Code-style
// Ctrl-only hiding makes undiscoverable until you know to hold Ctrl.
Link_Style :: enum u8 {
	Hover, // decorate only while Ctrl is held (default)
	Underline, // always underline + tint
	Tint, // always tint, no underline (underline still appears on Ctrl)
}

// A link found inside one line of text. Offsets are bytes within that line, not
// the document — the caller knows which line it scanned.
Link :: struct {
	start: int,
	len:   int,
	kind:  Link_Kind,
	line:  int, // 1-based target line for Line_Ref, else 0
	col:   int, // 1-based target column for Line_Ref, else 0
	// Byte length of just the path/URL portion, excluding any :line:col suffix.
	// The whole thing underlines, but only this part resolves.
	target_len: int,
}

// Longest line we will scan for links. A minified JSON or an unrotated log can
// be one line of hundreds of megabytes; the viewport shows a few hundred cells
// of it. Scanning the whole logical line to decorate a fraction of it would be
// the same uncapped-scan bug the status bar had.
LINK_SCAN_CAP :: 4096

// Characters that end a bare path or URL. Space is deliberately absent for
// paths — see path_end below, where it is handled as a special case.
//
// This is about finding a token's end in running text and nothing else. It is
// NOT what keeps a `"` away from Explorer's command line: a Markdown or HTML
// link brings its target whole (link_whole), past this list. That rule is
// base.link_path_ok in link_target_path, and base.shell_path_ok at the call.
@(private = "file")
is_delim :: proc(b: u8) -> bool {
	switch b {
	case ' ', '"', '\'', '<', '>', '|', '*', '?':
		return true
	}
	// Tabs and line ends, and the ESC that starts a color code in a log.
	return b < 0x20 || b == 0x7F
}

// Test-only mirror of is_delim, so linktest can check that a `"` ends a token
// directly instead of relying on it as a side effect of an unrelated
// path-detection case. Not gated behind NEWTPAD_TESTS: it is one trivial
// forwarding call, and link_bare_reveal_target is kept ungated for the
// identical reason ("so the DECISION is testable").
link_is_delim_for_test :: proc(b: u8) -> bool {return is_delim(b)}

// Trailing bytes that are almost always sentence punctuation rather than part
// of the target. `see http://example.com/x.` must not include the period.
@(private = "file")
@(optimization_mode = "favor_size")
trim_trailing :: proc(s: string) -> string {
	out := s
	for len(out) > 0 {
		switch out[len(out) - 1] {
		case '.', ',', ';', ':', '!', '?':
			out = out[:len(out) - 1]
			continue
		case ')', ']', '}':
			// Keep a closer that is balanced within the run — wiki URLs like
			// /a_(b) are common — and drop one that is not, which is the far more
			// common "(see http://x)" case.
			open: u8 = '(' if out[len(out) - 1] == ')' else ('[' if out[len(out) - 1] == ']' else '{')
			depth := 0
			for i in 0 ..< len(out) {
				if out[i] == open {depth += 1}
				if out[i] == out[len(out) - 1] {depth -= 1}
			}
			if depth < 0 {
				out = out[:len(out) - 1]
				continue
			}
		}
		break
	}
	return out
}

@(private = "file")
is_alpha :: proc(b: u8) -> bool {return (b >= 'a' && b <= 'z') || (b >= 'A' && b <= 'Z')}

@(private = "file")
is_digit :: proc(b: u8) -> bool {return b >= '0' && b <= '9'}

// smb://host/share/path is how a Unix/macOS tool or a chat client writes a
// Windows network share. Windows has no smb: protocol handler, so we detect it
// here and link_resolve rewrites it to the UNC form \\host\share\path, which
// then flows through the same path-safety checks as any other path.
@(private = "file")
is_smb_url :: proc(s: string) -> bool {
	return len(s) > 6 && strings.equal_fold(s[:6], "smb://")
}

// Known text-ish extensions. A path ending in one of these opens in a tab;
// everything else is revealed in Explorer instead.
//
// The list lives in ONE place — text_exts.txt at the repo root — embedded here at
// compile time and read by install.ps1 for the Explorer registration. Two hand-
// maintained copies used to drift (this list had .cpp/.cs/.go/…; the installer
// had .markdown); a single source is the only thing that keeps them in step.
@(private = "file")
TEXT_EXTS_RAW :: #load("../../text_exts.txt", string)

@(private = "file")
text_exts_cache: []string

// Also the built-in installer's "Open with" list (install.odin), as it is
// install.ps1's: one list, three readers.
@(optimization_mode = "favor_size")
text_exts_list :: proc() -> []string {
	if text_exts_cache == nil {
		out := make([dynamic]string, 0, 40) // process-lifetime; slices into static data
		raw := TEXT_EXTS_RAW // a ^string for the iterator; the bytes are static
		for ln in strings.split_lines_iterator(&raw) {
			s := strings.trim_space(ln)
			if len(s) > 0 {append(&out, s)}
		}
		text_exts_cache = out[:]
	}
	return text_exts_cache
}

@(optimization_mode = "favor_size")
link_is_text_ext :: proc(path: string) -> bool {
	for ext in text_exts_list() {
		if len(path) >= len(ext) && strings.equal_fold(path[len(path) - len(ext):], ext) {
			return true
		}
	}
	return false
}

// Is this token a URI with a scheme, rather than a path? A one-character scheme
// is a drive letter and is handled by the absolute branch; anything longer is a
// URI, and if it were openable the URL branch would already have taken it.
//
// This guard is why `ms-msdt:/id` does not become a link. It contains a slash,
// so the path heuristic below happily accepted it, and although link_resolve
// would refuse to open it (no such file), it still rendered underlined —
// advertising a target we would decline. The handler schemes that matter here
// (ms-msdt:, search-ms:, ms-officecmd:) all arrive in exactly this shape.
@(private = "file")
has_uri_scheme :: proc(s: string) -> bool {
	for i in 0 ..< len(s) {
		c := s[i]
		if c == ':' {return i > 1}
		if !(is_alpha(c) || is_digit(c) || c == '+' || c == '.' || c == '-') {return false}
	}
	return false
}

// Does this look like a path worth offering?
//
// A bare separator is NOT evidence. This used to accept any token containing a
// '/' or a '\', which made `hello/world`, `and/or`, `24/7`, `he/she`, `km/h`
// and every date written `07/28/2026` into links -- the owner reported exactly that.
// English writes a slash between two words all day long; a filesystem does not
// care. So require a signal only a path has: a known text extension, or a
// prefix that names a root or an anchor.
//
// Note what the tightening does NOT cost. `src/main.odin`, `build\out.log` and
// every other compiler/linter line still match on their extension, which is the
// case this feature exists for. What it drops is precisely the set that could
// never resolve anyway -- see links_layout, which now refuses to decorate
// anything link_resolve declines, so the two guards agree by construction
// rather than by coincidence.
@(private = "file")
@(optimization_mode = "favor_size")
looks_like_path :: proc(s: string) -> bool {
	if len(s) < 3 {return false}
	if has_uri_scheme(s) {return false} // ms-msdt:/id and friends: never a path
	if link_is_text_ext(s) {return true}
	if strings.has_prefix(s, "./") || strings.has_prefix(s, ".\\") {return true} // explicit "here"
	if strings.has_prefix(s, "../") || strings.has_prefix(s, "..\\") {return true} // (link_resolve still refuses the walk)
	if strings.has_prefix(s, "~/") {return true}
	if strings.has_prefix(s, "\\\\") {return true} // UNC
	if s[0] == '/' || s[0] == '\\' {return true} // rooted
	if is_alpha(s[0]) && s[1] == ':' && (s[2] == '\\' || s[2] == '/') {return true} // drive
	return false
}

// Split a trailing :line or :line:col from a candidate. Returns the target
// length and the parsed numbers.
//
// The trap: "C:\dir\x.txt" must not read as target "C" at line 0. A single
// letter followed by a colon at the very start is a drive, so parsing only ever
// looks at colons after the third byte, and only accepts all-digit runs.
@(private = "file")
@(optimization_mode = "favor_size")
split_line_ref :: proc(s: string) -> (target_len, line, col: int) {
	target_len = len(s)
	// Walk back over :digits groups, at most twice (line then column).
	rest := s
	for _ in 0 ..< 2 {
		ci := base.find_last_byte(rest, ':')
		if ci < 2 {break} // < 2 keeps the drive-letter colon out of reach
		digits := rest[ci + 1:]
		if len(digits) == 0 {break}
		all_digits := true
		for i in 0 ..< len(digits) {
			if !is_digit(digits[i]) {all_digits = false;break}
		}
		if !all_digits {break}
		n := 0
		for i in 0 ..< len(digits) {n = n * 10 + int(digits[i] - '0')}
		// First group found from the right is the column if we find a second.
		col = line
		line = n
		rest = rest[:ci]
		target_len = ci
	}
	return
}

// A Link describing the WHOLE of `target`, as if it had been scanned on a line
// consisting of nothing but that token. `start` comes back 0; a caller with a
// containing line rebases it.
//
// Two callers, from opposite ends. links_scan's `[label](target)` branch has
// found a target and needs it classified. The markdown preview's block layout
// (md_block_links) already KNOWS the target -- md_inline parsed it out of the
// same syntax -- and needs the (text, Link) pair link_resolve and link_follow
// take. Building that pair by hand at either site would put a second copy of
// "what a :line:col suffix means" and "which schemes are openable" in the tree.
@(optimization_mode = "favor_size")
link_whole :: proc(target: string) -> (l: Link, ok: bool) {
	if len(target) == 0 {return {}, false}
	if plat.url_is_openable(target) {
		return Link{start = 0, len = len(target), kind = .URL, target_len = len(target)}, true
	}
	tl, ln, cl := split_line_ref(target)
	if tl <= 0 {return {}, false}
	if !is_smb_url(target[:tl]) && !looks_like_path(target[:tl]) {return {}, false}
	return Link {
			start = 0,
			len = len(target),
			kind = .Line_Ref if ln > 0 else .Path,
			line = ln,
			col = cl,
			target_len = tl,
		},
		true
}

// Stamp the resolution cache's generation for this frame's viewport walk. One
// call per pass, exactly as links_layout makes for the editor pane -- the
// markdown preview is a SECOND viewport walk over the same document and must
// share the cache rather than stat the same targets again. See Link_Cache.
link_cache_begin :: proc(doc: ^Document) {link_cache_sync(doc)}

// links_layout's own gate -- "underlined implies openable" -- for the markdown
// preview's block layout, which produces its link rectangles from the shaper
// instead of from the cell grid but must apply the identical admission rule.
// Requires link_cache_begin to have run for this pass.
link_gate_visible :: proc(doc: ^Document, text: string, l: Link) -> bool {return link_gate(doc, text, l)}

// Scan one line of text for links. Results are temp-allocated and point into
// `text` by offset. `text` is expected to be already capped by the caller.
@(optimization_mode = "favor_size")
links_scan :: proc(text: string, allocator := context.temp_allocator) -> []Link {
	out := make([dynamic]Link, 0, 4, allocator)
	i := 0
	for i < len(text) {
		b := text[i]

		// --- URLs -----------------------------------------------------------
		if is_alpha(b) {
			rest := text[i:]
			matched := false
			for scheme in ([]string{"http://", "https://", "mailto:"}) {
				if len(rest) > len(scheme) && strings.equal_fold(rest[:len(scheme)], scheme) {
					j := i + len(scheme)
					for j < len(text) && !is_delim(text[j]) {j += 1}
					run := trim_trailing(text[i:j])
					if len(run) > len(scheme) {
						append(&out, Link{start = i, len = len(run), kind = .URL, target_len = len(run)})
						i += len(run)
						matched = true
					}
					break
				}
			}
			if matched {continue}
		}

		// --- smb:// share URLs (resolved as Windows UNC paths) --------------
		// Rejected by looks_like_path (has_uri_scheme), so caught here first;
		// link_resolve rewrites the token to \\host\share\path.
		if (b == 's' || b == 'S') && is_smb_url(text[i:]) {
			j := i + 6
			for j < len(text) && !is_delim(text[j]) {j += 1}
			run := trim_trailing(text[i:j])
			if len(run) > 6 {
				tl, ln, cl := split_line_ref(run)
				append(
					&out,
					Link {
						start = i,
						len = len(run),
						kind = .Line_Ref if ln > 0 else .Path,
						line = ln,
						col = cl,
						target_len = tl,
					},
				)
				i += len(run)
				continue
			}
		}

		// --- UNC paths ------------------------------------------------------
		if b == '\\' && i + 1 < len(text) && text[i + 1] == '\\' {
			j := i + 2
			for j < len(text) && !is_delim(text[j]) {j += 1}
			run := trim_trailing(text[i:j])
			if len(run) > 4 {
				tl, ln, cl := split_line_ref(run)
				append(
					&out,
					Link {
						start = i,
						len = len(run),
						kind = .Line_Ref if ln > 0 else .Path,
						line = ln,
						col = cl,
						target_len = tl,
					},
				)
				i += len(run)
				continue
			}
		}

		// --- absolute drive paths -------------------------------------------
		if is_alpha(b) && i + 2 < len(text) && text[i + 1] == ':' && (text[i + 2] == '\\' || text[i + 2] == '/') {
			// Only at a token boundary, so "see C:\x" works but "abC:\x" does not.
			if i == 0 || is_delim(text[i - 1]) || text[i - 1] == '(' || text[i - 1] == '[' {
				j := i + 3
				for j < len(text) && !is_delim(text[j]) {j += 1}
				run := trim_trailing(text[i:j])
				tl, ln, cl := split_line_ref(run)
				append(
					&out,
					Link {
						start = i,
						len = len(run),
						kind = .Line_Ref if ln > 0 else .Path,
						line = ln,
						col = cl,
						target_len = tl,
					},
				)
				i += len(run)
				continue
			}
		}

		// --- markdown links: [label](target) -------------------------------
		// The clickable part is the target inside the parens; only it underlines
		// and resolves. Without this the whole "[label](http://x)" run is taken
		// as one path token — parens are not delimiters, so wiki URLs like
		// /a_(b) survive — and the markdown link resolved as a bogus relative
		// path and never opened.
		if b == '[' {
			// The Read view's own reader, for where the address ends: before a title,
			// inside `<...>`, past balanced parentheses. A Link is a span of this text,
			// so an address with escapes in it, which is not one, is left to the rule
			// below, and so is anything that is no address by CommonMark's rules.
			if m, mok := base.md_link_read(text, i); mok && m.strict && !m.escaped {
				if l, lok := link_whole(text[m.addr[0]:m.addr[1]]); lok {
					l.start = m.addr[0]
					append(&out, l)
					i = m.next
					continue
				}
			}
			if rb := base.find_byte(text[i:], ']'); rb > 0 && i + rb + 1 < len(text) && text[i + rb + 1] == '(' {
				us := i + rb + 2 // start of the target, just past "]("
				j := us
				for j < len(text) && text[j] != ')' && !is_delim(text[j]) {j += 1}
				if j < len(text) && text[j] == ')' && j > us {
					// link_whole, not a second copy of the URL/path/:line:col
					// rules: the markdown preview reaches the same decision from
					// the other end (it already knows the target, having parsed
					// `[label](target)` itself) and the two must agree about what
					// counts as a link.
					if l, lok := link_whole(text[us:j]); lok {
						l.start = us
						append(&out, l)
						i = j + 1
						continue
					}
				}
			}
			// Not a markdown link: skip '[' so its inner content is still scanned
			// (e.g. "[C:\x]" continues to find the drive path inside).
			i += 1
			continue
		}

		// --- relative paths and bare file:line refs -------------------------
		// Only at a token boundary, and only when the run looks like a path
		// (contains a separator or ends in a known text extension). Without that
		// guard every word in prose becomes a candidate.
		if !is_delim(b) && (i == 0 || is_delim(text[i - 1]) || text[i - 1] == '(' || text[i - 1] == '[') {
			// `(`, `!`, `**` right before a Markdown link are not the start of a path
			// that would swallow it.
			k := i
			for k < len(text) && base.find_byte("(!*_~", text[k]) >= 0 {k += 1}
			if k > i && k < len(text) && text[k] == '[' {
				if m, mok := base.md_link_read(text, k); mok && m.strict && !m.escaped {
					i = k
					continue
				}
			}
			j := i
			for j < len(text) && !is_delim(text[j]) {j += 1}
			run := trim_trailing(text[i:j])
			tl, ln, cl := split_line_ref(run)
			if tl > 0 && looks_like_path(run[:tl]) {
				append(
					&out,
					Link {
						start = i,
						len = len(run),
						kind = .Line_Ref if ln > 0 else .Path,
						line = ln,
						col = cl,
						target_len = tl,
					},
				)
				i += max(len(run), 1)
				continue
			}
			i = j + 1 if j == i else j
			continue
		}

		i += 1
	}
	return out[:]
}

// Most distinct targets one viewport pass will stat. A bound, not a tuning
// knob: it exists so that a pathological screen -- a generated file that is
// nothing but thousands of paths, at a one-cell font -- cannot turn one frame
// into thousands of blocking filesystem calls. A real viewport is a couple of
// hundred rows with at most a link or two each, so this never bites in normal
// use, and a candidate skipped for budget is simply not decorated (the safe
// direction: it under-promises, never over-promises).
LINK_RESOLVE_BUDGET :: 256

// Why links_layout can afford to resolve at all.
//
// link_resolve stats the target (plat.path_exists -> GetFileAttributesW). That
// call has no timeout, and on a UNC or mapped-drive target it can block the
// calling thread for minutes -- which here is the thread that builds the UI.
// links_layout runs up to three times in one frame (the hover cursor, the
// Ctrl+click test, the draw), it runs every frame while Ctrl is merely HELD (so
// Ctrl+S is enough), and with the Show-links setting on "always" it runs every
// frame with no gesture at all. doc.top is part of the generation below, so every
// scroll step is a fresh generation that re-stats the screen.
//
// Two things make that affordable, and they are not interchangeable:
//
//   - link_resolve refuses non-local targets WITHOUT a syscall
//     (plat.path_is_local), which is what bounds the worst case in TIME. The
//     budget below bounds a count; a count is no defense when one call is
//     unbounded.
//   - this cache bounds how often the local ones are paid for.
//
// Four properties of the cache, each load-bearing:
//
//   1. It is filled ONLY from links_layout's own row walk, which is
//      visible_begin/visible_next -- the viewport and nothing else. There is no
//      other writer. An off-screen row therefore cannot cost a stat, because no
//      code path ever offers it one. (The Ctrl+click handler in main.odin calls
//      link_resolve directly, but only for the row the user clicked, which by
//      construction is on screen.)
//   2. Keyed on the raw target token, so the several row-segments of a single
//      force-wrapped link, and the repeated passes within a frame, share one
//      stat rather than one each.
//   3. Dropped whole when anything changes what the viewport is showing: a
//      different document, an edit (doc.revision), a scroll (doc.top), or a
//      re-anchor (doc.path moved, which changes what a relative link means).
//      That keeps answers fresh -- a file created after we looked becomes a link
//      on the next scroll or keystroke -- and bounds the map to one screenful of
//      distinct tokens.
//   4. Bounded per generation by LINK_RESOLVE_BUDGET above.
//
// Keys are cloned into the ordinary allocator and freed on reset: the tokens
// they are cloned from point into frame-arena text that is gone next frame.
//
// The key is the token ALONE, not (token, kind), and that is safe only because
// has_uri_scheme keeps a URL-shaped token off the .Path branch (see its comment).
// So no two Links with the same token text can ever have kinds that link_resolve
// answers differently. Loosen has_uri_scheme and this key becomes wrong: add
// `kind` to it in the same change.
@(private = "file")
Link_Cache :: struct {
	doc:      rawptr, // identity only, never dereferenced
	revision: u64,
	top:      int,
	trust:    u64, // plat.trust_gen: a network target's answer can move with it
	anchor:   string, // OWNED copy of doc.path; see link_cache_sync
	budget:   int,
	entries:  map[string]bool, // owned keys: raw target token -> resolves
}

@(private = "file")
link_cache: Link_Cache

// Drop everything and re-stamp the generation. Called once per links_layout,
// and a no-op on the common case where the viewport has not moved.
//
// The anchor is held as an owned COPY and compared by value, not by pointer,
// and that is the whole reason this is safe against address reuse. Documents are
// heap-boxed and freed on close, so a fresh document can land on a just-closed
// one's address with the same revision (0) and the same top (0) -- every other
// field in the generation matches and the stale entries survive. Comparing the
// anchor by value removes the hazard rather than arguing about it: the only
// document-dependent input to link_resolve is the folder a relative link is
// anchored to, so two documents with the same anchor genuinely have the same
// answers, and two with different anchors reset. A pointer comparison would
// instead be reading a field of a document that no longer exists.
@(private = "file")
@(optimization_mode = "favor_size")
link_cache_sync :: proc(doc: ^Document) {
	if link_cache.doc == rawptr(doc) &&
	   link_cache.revision == doc.revision &&
	   link_cache.top == doc.top &&
	   link_cache.trust == plat.trust_gen() &&
	   link_cache.anchor == doc.path {
		return
	}
	for k in link_cache.entries {delete(k)}
	clear(&link_cache.entries)
	delete(link_cache.anchor)
	link_cache.doc = rawptr(doc)
	link_cache.revision = doc.revision
	link_cache.top = doc.top
	link_cache.trust = plat.trust_gen()
	link_cache.anchor = strings.clone(doc.path)
	link_cache.budget = LINK_RESOLVE_BUDGET
}

// Would this candidate actually open? The gate links_layout gives every hit
// before it is allowed on screen.
//
// There is no `target_len <= 0` guard here: split_line_ref returns len(s) or a
// colon index >= 2 on every path, so every Link links_scan emits has target_len
// >= 2. A check that cannot fire is a check nobody maintains.
@(private = "file")
@(optimization_mode = "favor_size")
link_gate :: proc(doc: ^Document, text: string, l: Link) -> bool {
	raw := text[l.start:l.start + l.target_len]
	if about_tab_target(doc, raw) {return true} // a text of the exe's, not a file to look for
	if v, hit := link_cache.entries[raw]; hit {return v}
	if link_cache.budget <= 0 {return false}
	link_cache.budget -= 1
	_, ok := link_resolve(doc, text, l)
	// A target that link_refusal turns down stays a link: its click says why. A
	// Markdown or HTML link is written as one, so nothing at all on a click would
	// read as a broken program.
	if !ok {ok = link_refusal(doc, text, l) != ""}
	link_cache.entries[strings.clone(raw)] = ok
	return ok
}

// One link, placed on screen. This is the single producer of link geometry:
// the draw, the hover and the click all consume it, so the span that underlines
// and the span that is clickable cannot disagree. Producing geometry twice is
// the seam-bug class this codebase keeps generating.
Link_Hit :: struct {
	row:   int, // visual row within the viewport
	col:   int, // starting cell on the row (underline + hit-test)
	cells: int, // cell span on the row
	// The visible portion of the link on THIS row, as a byte span within the row's
	// drawn text — what doc_draw colors. For a link that wraps across rows this is
	// only the segment on this row; the whole link still resolves via text+link.
	span_start: int,
	span_len:   int,
	wrapped:    bool, // on a force-wrapped row, which ignores the horizontal pan
	// The row's hanging indent in CELLS: a continuation row's glyphs start
	// that far right of the margin. Carried on the hit rather than recomputed by
	// the consumers, because links_layout is the only one of them that walks rows
	// and so the only one that knows this row's start -- and because the underline
	// and the Ctrl+click must read the same number or the decoration and the
	// clickable band come apart, which is the seam the one-layout rule is about.
	indent:     int,
	// The line the link was found on and the whole link within it, so a click on
	// any per-row segment resolves the entire target. For a wrapped link this is
	// the logical line (all its rows share it); for an unwrapped row it is the row.
	text: string,
	link: Link,
}

// Links on the visible rows. Temp-allocated, rebuilt per frame.
//
// Only called while Ctrl is held (or when the Show-links setting is on), which is
// the gesture and the reason it costs nothing otherwise. Bounded by VISIBLE_COLS
// and LINK_SCAN_CAP, so a 100 MB single-line file scans a screen's worth.
//
// A force-wrapped line's link must be detected on the whole LOGICAL line (a scan
// per visual row would see a link cut at the wrap point and mis-resolve the
// halves) and then split into per-row segments. Unwrapped rows keep the simple
// per-row scan.
//
// Every hit is gated on link_resolve before it is emitted, so the invariant the
// draw, the hover cursor and the click all rely on is **underlined implies
// openable** -- or, for a target its own text rules out, that the click says why
// (link_refusal). It used to be possible to underline a target detection had
// invented -- `hello/world`, `ms-msdt:/id` -- which the click handler then
// silently declined to open, and that is what "the click doesn't work" was.
// Resolution is a stat, so it goes through link_cache above; read its comment
// before touching this.
links_layout :: proc(doc: ^Document, t: ^plat.Text, rows: int, allocator := context.temp_allocator) -> []Link_Hit {
	out := make([dynamic]Link_Hit, 0, 8, allocator)
	if doc == nil {return out[:]}
	link_cache_sync(doc)
	line_buf: [VISIBLE_COLS]u8
	// Cache of the current wrapped logical line, so its rows don't each rescan it.
	cur_lls := -1
	cur_line: string
	cur_links: []Link
	it := visible_begin(doc, t, rows)
	for {
		row, start, end, vis_end, _, wrapped, ok := visible_next(&it)
		if !ok {break}

		// A wrapped row is normally scanned as part of its whole logical line
		// (below), but only when that line is actually reachable: both scans
		// bounding it are capped, and a capped scan that came up short must not
		// be treated as though it saw the line.
		//
		//   - pt_line_start_cap reports exact=false past WRAP_START_CAP bytes
		//     into a line: what comes back is a scan floor that slides with the
		//     row, not a line start.
		//   - the read below stops at LINK_SCAN_CAP, so on a longer line it
		//     cannot cover a row past that point.
		//
		// Either way the rebase window ([row_off, row_end_off)) comes out empty
		// and the row is skipped — no underline, nothing clickable — on a
		// silently wrong premise, and the sliding floor makes the cache miss
		// once per row on top of it. Reachable only with word wrap ON, since a
		// line whose newline is past WRAP_START_CAP never force-wraps
		// (line_wrap_decision, doc.odin). This is the same bug, and the same
		// treatment, as doc_row_lex_extent's in the syntax highlighter: fall
		// back to scanning the ROW's own bytes. A link straddling the wrap
		// point then resolves to only its part of the row rather than whole,
		// which is a real (documented) loss — but it applies only to rows that
		// currently produce nothing at all. Note what that loss actually is:
		// links_scan runs on a FRAGMENT, so it can emit a hit for text that is
		// not a link in the document (a URL cut across the boundary leaves a
		// tail that scans as a .Path). It cannot become a different SITE — a
		// URL needs a whitelisted scheme (links_scan below) — and a spurious
		// path only resolves if such a file exists beside the document, so the
		// worst case is an underline that does nothing when clicked.
		lls, lend := 0, 0
		row_local := !wrapped
		if wrapped {
			exact: bool
			lls, exact = base.pt_line_start_cap(&doc.pt, start, WRAP_START_CAP)
			if exact {
				lend = base.pt_line_end_cap(&doc.pt, lls, LINK_SCAN_CAP)
				row_local = end > lend
			} else {
				row_local = true
			}
		}

		if row_local {
			// [start, vis_end), not end: a link at EOL must not absorb a CRLF's CR.
			draw_len := min(vis_end - start, len(line_buf), LINK_SCAN_CAP)
			if draw_len <= 0 {continue}
			n := base.pt_read(&doc.pt, start, line_buf[:draw_len])
			if n <= 0 {continue}
			text := strings.clone(string(line_buf[:n]), allocator) // outlive the loop
			for l in links_scan(text, allocator) {
				if !link_gate(doc, text, l) {continue} // underlined implies openable
				// col0 = 0: `text` was read from `start`, the VISUAL ROW's own
				// start, which is the origin doc_draw draws the row from and
				// therefore the origin tab stops are measured from (see
				// wrap_row_end). `col` comes back row-relative, which is what
				// links_hit compares against cell_at_x.
				col, cells := plat.text_span_cells(t, text, l.start, l.len, 0, .Doc)
				// `wrapped` still comes from the iterator, not from which branch
				// took the row: it is what tells links_hit whether the
				// horizontal pan applies (a wrapped row ignores it).
				append(&out, Link_Hit{row = row, col = col, cells = cells, span_start = l.start, span_len = l.len, wrapped = wrapped, indent = row_indent_cells(doc, t, start, doc.view_cols), text = text, link = l})
			}
			continue
		}

		// Wrapped row whose whole logical line IS reachable: scan it once, then
		// emit the portion of each link that lands here.
		if lls != cur_lls {
			cur_lls = lls
			cur_line, cur_links = "", nil
			if lend > lls {
				buf := make([]u8, lend - lls, allocator)
				got := base.pt_read(&doc.pt, lls, buf)
				cur_line = strings.clone(string(buf[:got]), allocator)
				cur_links = links_scan(cur_line, allocator)
			}
		}
		if len(cur_links) == 0 {continue}
		row_off := start - lls
		row_end_off := min(end - lls, len(cur_line))
		if row_off >= row_end_off {continue}
		row_text := cur_line[row_off:row_end_off]
		for l in cur_links {
			lo := max(l.start, row_off)
			hi := min(l.start + l.len, row_end_off)
			if lo >= hi {continue} // link doesn't touch this row
			// Gated AFTER that check, deliberately: cur_links covers the whole
			// (capped) logical line, whose other rows may be off-screen, and the
			// cache must never be asked about a row the viewport is not showing.
			if !link_gate(doc, cur_line, l) {continue} // underlined implies openable
			ss := lo - row_off // row-relative draw span
			// col0 = 0 even though `row_text` is a SLICE of the logical line:
			// it is sliced at row_off, i.e. it starts exactly at this visual
			// row's start, and tab stops are measured from the visual row start
			// (the documented wrap deviation -- doc.odin's wrap_row_end). The
			// logical line's column would be the wrong origin here, not the
			// more precise one.
			col, cells := plat.text_span_cells(t, row_text, ss, hi - lo, 0, .Doc)
			append(&out, Link_Hit{row = row, col = col, cells = cells, span_start = ss, span_len = hi - lo, wrapped = true, indent = row_indent_cells(doc, t, start, doc.view_cols), text = cur_line, link = l})
		}
	}
	return out[:]
}

// The link under a client-space point, or nil. Uses the same cell grid the
// underline is drawn on, through the same col_at_x/row_at_y everything else
// hit-tests with.
@(optimization_mode = "favor_size")
links_hit :: proc(hits: []Link_Hit, px, char_w, mx, my: f32) -> (Link_Hit, bool) {
	r := row_at_y(px, my)
	for h in hits {
		if h.row != r {continue}
		// inside-the-cell, not nearest-caret-boundary; a wrapped row ignores the pan.
		// Shift the click LEFT by the row's hanging indent before reading it as a
		// cell, exactly as the underline below is shifted right by it.
		c := cell_at_x(char_w, mx - f32(h.indent) * char_w, 0 if h.wrapped else H_SCROLL)
		if c >= h.col && c < h.col + h.cells {
			return h, true
		}
	}
	return {}, false
}

// The link containing byte offset `off` within the scanned line, or nil.
links_at :: proc(links: []Link, off: int) -> (Link, bool) {
	for l in links {
		if off >= l.start && off < l.start + l.len {
			return l, true
		}
	}
	return {}, false
}

// The link the caret is sitting in, if any, plus the line text it indexes.
// Scans only the caret's line, capped like every other line walk here.
//
// The caret is doc_view_point's: in the filter view that is the FILTER caret, so
// Open Link acts on the line the user is looking at, never on the hidden
// document caret's line (which could launch a link nobody can see).
@(optimization_mode = "favor_size")
link_at_cursor :: proc(doc: ^Document, allocator := context.temp_allocator) -> (line: string, l: Link, ok: bool) {
	if doc == nil {return "", {}, false}
	at, aok := doc_view_point(doc)
	if !aok {return "", {}, false}
	// A refused read (a file source whose file changed on disk) gives no link:
	// a line cut short at the zeros could name a different target.
	start, sk := base.pt_line_start_ex(&doc.pt, at)
	if !sk {return "", {}, false}
	end := base.pt_line_end_cap(&doc.pt, start, LINK_SCAN_CAP)
	n := end - start
	if n <= 0 {return "", {}, false}
	buf := make([]u8, n, allocator)
	got := base.pt_read(&doc.pt, start, buf)
	if base.pt_faulted(&doc.pt) {return "", {}, false}
	text := string(buf[:got])
	if len(text) > 0 && text[len(text) - 1] == '\r' {text = text[:len(text) - 1]}
	hit, found := links_at(links_scan(text, allocator), at - start)
	return text, hit, found
}

// What a link resolves to. `path` is empty for a URL.
Link_Target :: struct {
	url:    string, // temp-allocated
	path:   string, // temp-allocated, absolute
	line:   int,
	col:    int,
	is_url: bool,
	net:    bool, // a network path: decorated by shape, never stat'd
}

when NEWTPAD_TESTS {
	// Every stat link resolution has performed, for the tests. The claim "a
	// non-local target is never stat'd" cannot be checked by looking at the
	// answer -- a dead UNC and a refused UNC both come back `false` -- so the
	// call itself is counted. Incremented immediately before each
	// plat.path_exists below and nowhere else. Test-only scaffolding: gated
	// behind the same NEWTPAD_TESTS the rest of the headless harness uses, so it
	// costs nothing (not even the `int`) in a release build.
	link_stat_count: int
}

// Stat a resolved absolute path, or refuse it because reaching the filesystem
// for it could block this thread for minutes. The single door: every stat on the
// resolution path goes through here, so the guard cannot be forgotten by one
// branch. See plat.path_is_local and rule 3 in this file's header. It asks
// plat.path_auto_readable, the stricter question: a decoration is
// not a user action, so a device path or a DOS device name is refused too.
@(private = "file")
@(optimization_mode = "favor_size")
link_stat :: proc(abs: string) -> (exists, is_dir: bool) {
	if !plat.path_auto_readable(abs) {return false, false}
	when NEWTPAD_TESTS {
		link_stat_count += 1
	}
	return plat.path_exists(abs)
}

// Resolve a link against the document that contains it.
//
// Relative paths are anchored to the open document's folder and nothing else:
// never the process CWD (which is wherever Explorer launched us), never PATH,
// never a walk up through parents. An untitled buffer has no anchor, so
// relative links simply do not resolve there.
//
// A UNC target, or one on a mapped network drive (in any spelling, and a
// relative link anchored under a document on a share), resolves BY ITS SHAPE
// with Link_Target.net set and no stat: the click never stats it either,
// it goes to link_net_route (reveal or ask). A removable (USB) or RAM-disk
// target is not penalized: only the network case carries an unbounded wait.
// Until v0.137.0 such a target did not resolve at all and stayed plain text.
// The absolute-path construction shared by link_resolve (which stats the
// result, refusing anything non-local without a syscall) and link_follow's
// Ctrl+click bare-reveal branch (which reveals a non-local result WITHOUT
// stat'ing it -- see that proc's header for the security tradeoff). Never
// touches the filesystem itself: smb://host/share/path is rewritten to
// \\host\share\path (Windows has no smb: handler, so this becomes an
// ordinary UNC path), an already-absolute token is cloned as-is, and a
// relative one is anchored to the document's own folder with a parent walk
// refused outright. Not called for a .URL-kind Link; those go through
// plat.url_for_shell instead.
//
// THE CHARACTER RULE is here, on the finished path, so every kind of link and
// picture passes it (editor, table, Markdown, HTML, wikilink): a path that no
// file can have (base.link_path_ok) is no target. The server question
// (link_net_route) and the shell both get the string this returns, so the one
// is never asked about another text than the other is given.
@(optimization_mode = "favor_size")
link_target_path :: #force_no_inline proc(doc: ^Document, raw: string) -> (abs: string, ok: bool) {
	abs, ok = link_target_join(doc, raw)
	if ok && !base.link_path_ok(abs) {return "", false}
	return
}

// Why this link is never handed to Windows, whatever is on the disk, or "" when
// no rule on its text stops it. The sentence its click shows (link_follow).
@(optimization_mode = "favor_size")
link_refusal :: proc(doc: ^Document, text: string, l: Link) -> string {
	raw := text[l.start:l.start + l.target_len]
	if l.kind == .URL {
		if _, ok := plat.url_for_shell(raw); !ok {return "Could not open the link: its web address has a character that a site name cannot have."}
		return ""
	}
	if abs, ok := link_target_join(doc, raw); ok && !base.link_path_ok(abs) {
		return "Could not open the link: its path has a character that a file name cannot have."
	}
	return ""
}

// link_target_path's construction, before the character rule. For that procedure
// and link_refusal only.
@(private = "file")
@(optimization_mode = "favor_size")
link_target_join :: proc(doc: ^Document, raw: string) -> (abs: string, ok: bool) {
	if is_smb_url(raw) {
		body, _ := strings.replace_all(raw[6:], "/", "\\", context.temp_allocator)
		return strings.concatenate({"\\\\", body}, context.temp_allocator), true
	}
	is_abs :=
		(len(raw) >= 2 && raw[0] == '\\' && raw[1] == '\\') ||
		(len(raw) >= 3 && is_alpha(raw[0]) && raw[1] == ':' && (raw[2] == '\\' || raw[2] == '/'))
	if is_abs {
		return strings.clone(raw, context.temp_allocator), true
	}
	if doc == nil || doc.path == "" {return "", false} // no anchor
	dir := doc.path
	ci := strings.last_index_any(dir, "\\/")
	if ci < 0 {return "", false}
	dir = dir[:ci]
	rel := raw
	// "./x" and ".\x" are the same anchor, just drop the prefix.
	if len(rel) > 2 && rel[0] == '.' && (rel[1] == '\\' || rel[1] == '/') {rel = rel[2:]}
	// A parent walk is refused rather than resolved: the anchor is the
	// document's folder, period.
	if strings.contains(rel, "..") {return "", false}
	return strings.concatenate({dir, "\\", rel}, context.temp_allocator), true
}

@(optimization_mode = "favor_size")
link_resolve :: proc(doc: ^Document, text: string, l: Link) -> (t: Link_Target, ok: bool) {
	raw := text[l.start:l.start + l.target_len]
	if l.kind == .URL {
		if !plat.url_is_openable(raw) {return {}, false}
		return Link_Target{url = strings.clone(raw, context.temp_allocator), is_url = true}, true
	}

	abs, aok := link_target_path(doc, raw)
	if !aok {return {}, false}

	// A network path: resolved by its shape, with no stat -- a stat would
	// block this thread for the redirector timeout. The click asks or reveals
	// (link_net_route); nothing here touches the share.
	hb: [plat.SERVER_BUF]u8
	if _, net := plat.path_net_server(abs, hb[:]); net {
		// No zone lookup here: this also runs for pictures (md_wiki_abs), and no
		// picture host may reach MapUrlToZone. The click asks
		// the zone and waits up to TRUST_CLICK_WAIT for it (link_net_route).
		return Link_Target{path = abs, line = l.line, col = l.col, net = true}, true
	}
	exists, _ := link_stat(abs)
	// A broken link reaches no handler -- and so does a non-local one, which
	// link_stat declined to look at rather than blocking the UI thread on.
	if !exists {return {}, false}
	return Link_Target{path = abs, line = l.line, col = l.col}, true
}

// Should Ctrl+click on this link skip resolution entirely and reveal
// directly, rather than going through link_resolve (which refuses a
// non-local target outright, without a stat -- rule 3 at the top of this
// file)? True whenever plat.path_is_local refuses the resolved absolute path
// for a .Path/.Line_Ref link -- which is not just a UNC share or a mapped
// network drive: path_is_local's own comment lists DRIVE_NO_ROOT_DIR (an
// unmapped letter), DRIVE_UNKNOWN and DRIVE_CDROM as refused too, for their
// own unrelated reasons (no volume to be confident about; possible spin-up
// stall). So e.g. `Q:\anything` on an unmapped letter now routes here and
// launches Explorer, where it used to say "Could not resolve" -- harmless
// (rule 2 above, Explorer only navigates, never executes), but worth naming
// correctly since a future reader may size the exposure from this comment.
//
// Pure: computes the same abs path link_resolve would, via link_target_path,
// then asks plat.path_is_local -- a cached drive-type classification, never
// a stat. Split out from link_follow so the DECISION is testable without
// invoking the real shell.
//
// only a LETTER that is not a network drive gets here now (an unmapped
// letter, optical). A UNC path or a network drive goes through link_net_route
// (allowed: reveal; otherwise the question); a device path (`\\.\pipe\x`,
// `\\?\GLOBALROOT`) is never handed to the shell.
link_bare_reveal_target :: proc(doc: ^Document, text: string, l: Link) -> (abs: string, want: bool) {
	if l.kind == .URL {return "", false}
	raw := text[l.start:l.start + l.target_len]
	a, aok := link_target_path(doc, raw)
	if !aok || plat.path_is_local(a) {return "", false}
	if !(len(a) >= 3 && is_alpha(a[0]) && a[1] == ':' && (a[2] == '\\' || a[2] == '/')) {return "", false}
	if plat.drive_is_remote(a[0]) {return "", false}
	return a, true
}

// Follow a link the user asked to follow: resolve it, act on it, and SAY SO if
// either step fails. The one procedure behind all three routes -- Ctrl+click in
// the document, Ctrl+click in the table view, and the Open Link command -- which
// each used to carry their own copy and each ended it the same way:
//
//	if t, rok := link_resolve(...); rok { ...open... }
//	                                     <- and nothing at all otherwise
//
// Doing nothing is indistinguishable from a feature that does not work, and that
// is exactly how it was reported ("the click to goto link/explorer doesn't
// work"). links_layout now refuses to decorate anything that does not resolve,
// so the document view reaches the failure branch only when the target went away
// between the frame that drew the underline and the click -- but the table view
// and the keyboard command have no such gate in front of them at all, so for
// them this is the only thing standing between a dead target and silence.
//
// A network target (UNC, mapped network drive) goes to link_net_route first: an allowed server's target is revealed as below; any other server's
// asks first, because opening it sends the user's sign-in to that computer.
// What is left for the bare reveal below is a letter that is not local and not
// a network drive (an unmapped letter, optical media).
//
// But Ctrl+click is a stronger signal than an underline: the user is asking,
// explicitly, right now, and there is a middle ground that costs nothing.
// `explorer.exe /select,"path"` resolves and reveals the path IN ITS OWN
// PROCESS, off this thread (ShellExecuteW just launches it and returns), so
// handing it an unstat'd path here does not cost this thread the redirector
// timeout the way a stat would.
//
// SECURITY NOTE (2026-07-29): this is new ground -- every other path through
// this file is stat'd (link_stat, gated on plat.path_is_local) before
// anything touches it, and this one is not. What keeps it safe:
//   1. `/select` does not execute the target; it opens a folder window with
//      the item selected. The exposure is "Explorer navigates somewhere",
//      never "something runs".
//   2. The existing scheme whitelist (has_uri_scheme, enforced at SCAN time
//      in looks_like_path -- before a token can ever become a .Path-kind
//      Link at all) still refuses a URI-scheme-carrying token before
//      link_follow is ever called on it. Nothing here loosens that guard or
//      routes around it.
//   3. Reveal-not-execute is already the policy for every non-text target
//      (link_activate below); this only removes the STAT that used to sit
//      in front of that same policy for the non-local case.
//   4. `abs` reaches plat.explorer_select_arg, which puts it between quotes
//      with no escaping, so a `"` in it would add arguments of its own. Two
//      checks stop one, and neither counts on the other or on how the link was
//      found: link_target_path gives no path for such a target, and
//      plat.shell_reveal refuses one from any caller.
@(optimization_mode = "favor_size")
link_follow :: proc(app: ^App, t: ^plat.Text, w: ^plat.Window, doc: ^Document, text: string, l: Link) {
	// A target its own text rules out, first: a short notice, never silence.
	if why := link_refusal(doc, text, l); why != "" {
		notice_error(app, why, .Link_Failed)
		return
	}
	// A network target, from any route: an allowed server's is revealed,
	// any other asks first. Before everything else, so no branch below can hand a
	// UNC path to the shell without the question.
	if link_net_route(app, doc, text, l) {return}
	if about_tab_link(app, doc, text[l.start:l.start + l.target_len]) {return}
	if abs, want := link_bare_reveal_target(doc, text, l); want {
		if !plat.shell_reveal(abs) {
			notice_error(app, fmt.tprintf("Could not open %s.", abs), .Link_Failed)
		}
		return
	}

	// Errors, not questions: an Error notice, never a message box.
	if tgt, rok := link_resolve(doc, text, l); rok {
		if !link_activate(app, t, tgt) {
			notice_error(app, fmt.tprintf("Could not open %s.", tgt.url if tgt.is_url else tgt.path), .Link_Failed)
		}
		return
	}
	notice_error(app, fmt.tprintf("Could not find %s.", text[l.start:l.start + l.target_len]), .Link_Failed)
}

// Act on a resolved link. Text-ish files become tabs; a directory (or any other
// non-text target) is revealed in Explorer, so nothing we did executed it.
@(optimization_mode = "favor_size")
link_activate :: proc(app: ^App, txt: ^plat.Text, t: Link_Target) -> bool {
	if t.is_url {
		return plat.shell_open_url(t.url)
	}
	// Routed through link_stat, not plat.path_exists directly, so the single-door
	// invariant (rule 3 above) holds by construction rather than by the comment
	// this replaced: t.path only ever comes from a successful link_resolve, which
	// means it already passed the local-volume guard, so this costs one cached
	// predicate call and never a second stat of the same path.
	_, is_dir := link_stat(t.path)
	if is_dir || !link_is_text_ext(t.path) {
		return plat.shell_reveal(t.path)
	}
	if !app_open_path(app, t.path) {return true} // it says why; link_follow must not say it again
	if t.line > 0 {
		d := app_active(app)
		// A line that cannot be found (a refused read) leaves the caret, and no
		// column is applied from wherever it was.
		if filter_list_owns(d) { // the filter's own caret, or the filter ends when the line is hidden
			doc_view_goto_line(d, t.line)
			return true
		}
		if d != nil && doc_goto_line(d, t.line) {
			// This tab was not in front when the frame began, so its caret has not "moved" in
			// this frame: ask for the view to follow it.
			d.fsel.reveal = true
			if t.col > 1 {
				// The column is 1-based cells (what the status bar reports), not
				// bytes: on a CJK/tab line those differ, so a byte offset landed the
				// caret in the wrong place. Map cells -> byte offset through the
				// line's own glyph widths, capped and clamped to the line end.
				ls := d.cursor // doc_goto_line left us at the line start
				end := base.pt_line_end_cap(&d.pt, ls, RENDER_LINE_CAP)
				buf := make([]u8, end - ls, context.temp_allocator)
				got := base.pt_read(&d.pt, ls, buf)
				// col0 = 0: `buf` was read from `ls`, the line start.
				off := plat.text_bytes_for_cells(txt, buf[:got], t.col - 1, 0, .Doc)
				d.cursor = min(ls + off, end)
				d.anchor = d.cursor
			}
		}
	}
	return true
}
