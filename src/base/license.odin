// Layer: base -- THE LICENSE CHECK (license spec docs/superpowers/specs/
// 2026-12-13-license.md; HANDOFF §6fc). Pure: text in, a verdict out. No disk, no
// clock, no network. Every rule a security review needs is in this file:
//
//   license_parse          the pasted block -> fields (strict, mail-tolerant)
//   license_check          parse -> trusted key -> signature -> revoked -> .Ok
//   license_update_allows  the update window against a release's SIGNED date
//   license_reminder_due   the reminder rule (14 quiet days, once a day)
//
// The block a buyer gets by email:
//
//     ----- BEGIN NEWTPAD LICENSE -----
//     newtpad-license 1
//     key k1
//     name Jane Example
//     order txn_01hv8example
//     issued 2026-12-20
//     updates-until 2029-12-20
//     ed25519
//     <64 lowercase hex>
//     <64 lowercase hex>
//     ----- END NEWTPAD LICENSE -----
//
// No line is longer than 76 columns ("name " + at most 70 bytes is the longest),
// so a mail client that wraps at 76 changes nothing. The parser also takes the
// one-line form "ed25519 <128 hex>", wrapped anywhere.
//
// The SIGNED MESSAGE is the six lines from "newtpad-license 1" to
// "updates-until", each with one LF, REBUILT from the parsed fields
// (license_signed_text). The parser's tolerance (CRLF, indents, reply quotes, a
// wrapped signature, a no-break space in the name) therefore never reaches the
// bytes that are verified. The
// first line is a domain tag: a signature made over anything else (a release
// .sig, "newtpad-release 1") cannot pass as a license, and the license key pair
// is a different pair from the release key pair anyway.
//
// No feature is ever locked (owner decision P01). A refused, revoked or absent
// key is evaluation: Newtpad works the same and shows a reminder.
package base

import "core:crypto/ed25519"
import "core:strings"
import "core:unicode/utf8"

LICENSE_FORMAT_LINE :: "newtpad-license 1"
LICENSE_BEGIN :: "----- BEGIN NEWTPAD LICENSE -----"
LICENSE_END :: "----- END NEWTPAD LICENSE -----"
LICENSE_INPUT_MAX :: 64 * 1024 // a whole email, pasted
LICENSE_KEY_ID_MAX :: 15
LICENSE_NAME_MAX :: 70 // "name " + 70 = 75 columns at most: under a 76-column wrap
LICENSE_SIG_LINE :: 64 // hex characters per signature line in a block
LICENSE_ORDER_MAX :: 64
LICENSE_KEYS_MAX :: 8
LICENSE_QUIET_DAYS :: 14 // owner decision P01
LICENSE_YEARS :: 3 // owner decision D7

License_Verdict :: enum u8 {
	Ok,
	Not_License, // the block does not parse
	Unknown_Key, // no trusted public key has its key ID
	Bad_Signature,
	Revoked, // a refund, a chargeback, a key posted in public: evaluation, no hostile text
}

// The fields, in fixed arrays: no allocation, and nothing aliases the input, so
// a License can be kept on the App and copied to a worker.
License :: struct {
	key_id:    [LICENSE_KEY_ID_MAX]u8,
	key_len:   int,
	name:      [LICENSE_NAME_MAX]u8,
	name_len:  int,
	order:     [LICENSE_ORDER_MAX]u8,
	order_len: int,
	issued:    [3]int, // year, month, day
	until:     [3]int, // "updates-until": the last release date the key covers
	sig:       [64]u8,
}

license_key_id :: proc(l: ^License) -> string {return string(l.key_id[:l.key_len])}
license_name :: proc(l: ^License) -> string {return string(l.name[:l.name_len])}
license_order :: proc(l: ^License) -> string {return string(l.order[:l.order_len])}

// One trusted public key, compiled in (program/license_pubkey.txt).
License_Key :: struct {
	id:     [LICENSE_KEY_ID_MAX]u8,
	id_len: int,
	pub:    [32]u8,
}

License_Keys :: struct {
	keys: [LICENSE_KEYS_MAX]License_Key,
	n:    int,
}

// --- dates ----------------------------------------------------------------------

license_leap :: proc(y: int) -> bool {return (y % 4 == 0 && y % 100 != 0) || y % 400 == 0}

license_month_days :: proc(y, m: int) -> int {
	DAYS := [12]int{31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31}
	if m < 1 || m > 12 {return 0}
	if m == 2 && license_leap(y) {return 29}
	return DAYS[m - 1]
}

license_date_valid :: proc(d: [3]int) -> bool {
	return d[0] >= 2000 && d[0] <= 2199 && d[1] >= 1 && d[1] <= 12 && d[2] >= 1 && d[2] <= license_month_days(d[0], d[1])
}

// Days since 1970-01-01 of a valid date (H. Hinnant's days_from_civil). Only
// differences are used: "14 days since the first run", "not today".
license_day_number :: proc(d: [3]int) -> int {
	y := d[0] - (1 if d[1] <= 2 else 0)
	era := y / 400 // y >= 0 here: dates are 2000..2199
	yoe := y - era * 400
	mp := (d[1] + 9) % 12
	doy := (153 * mp + 2) / 5 + d[2] - 1
	doe := yoe * 365 + yoe / 4 - yoe / 100 + doy
	return era * 146097 + doe - 719468
}

// "YYYY-MM-DD", a real calendar day, 2026..2199 for a key (strict: one spelling).
license_date_parse :: proc(s: string) -> (d: [3]int, ok: bool) {
	if len(s) != 10 || s[4] != '-' || s[7] != '-' {return {}, false}
	for i in 0 ..< 10 {
		if i == 4 || i == 7 {continue}
		if s[i] < '0' || s[i] > '9' {return {}, false}
	}
	d[0] = int(s[0] - '0') * 1000 + int(s[1] - '0') * 100 + int(s[2] - '0') * 10 + int(s[3] - '0')
	d[1] = int(s[5] - '0') * 10 + int(s[6] - '0')
	d[2] = int(s[8] - '0') * 10 + int(s[9] - '0')
	if !license_date_valid(d) {return {}, false}
	return d, true
}

license_date_text :: proc(d: [3]int, buf: []u8) -> string {
	if len(buf) < 10 {return ""}
	put :: proc(b: []u8, n, w: int) {
		v := n
		for i := w - 1; i >= 0; i -= 1 {
			b[i] = u8('0' + v % 10)
			v /= 10
		}
	}
	put(buf[0:4], d[0], 4)
	buf[4] = '-'
	put(buf[5:7], d[1], 2)
	buf[7] = '-'
	put(buf[8:10], d[2], 2)
	return string(buf[:10])
}

// Earlier, equal or later: -1, 0, 1.
license_date_cmp :: proc(a, b: [3]int) -> int {
	for i in 0 ..< 3 {
		if a[i] != b[i] {return -1 if a[i] < b[i] else 1}
	}
	return 0
}

// The "updates until" date of a key issued (or renewed) on `issued`: the same
// day `years` later. A Feb 29 becomes Feb 28 in a year that has none.
license_until_for :: proc(issued: [3]int, years: int) -> [3]int {
	d := [3]int{issued[0] + years, issued[1], issued[2]}
	if d[2] > license_month_days(d[0], d[1]) {d[2] = license_month_days(d[0], d[1])}
	return d
}

// --- the block ----------------------------------------------------------------

@(private = "file")
key_id_ok :: proc(s: string) -> bool {
	if len(s) < 1 || len(s) > LICENSE_KEY_ID_MAX {return false}
	for i in 0 ..< len(s) {
		c := s[i]
		if !((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')) {return false}
	}
	return true
}

@(private = "file")
order_ok :: proc(s: string) -> bool {
	if len(s) < 1 || len(s) > LICENSE_ORDER_MAX {return false}
	for i in 0 ..< len(s) {
		c := s[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == '-' || c == '.' || c == ':'
		if !ok {return false}
	}
	return true
}

// A name with runs of spaces, tabs and NO-BREAK SPACEs (U+00A0) folded to one
// space, trimmed, into `out`. ok=false: empty, too long, not UTF-8, or a control
// character. The signer folds the same way, so the signed name never holds a
// U+00A0 or a double space: a mail client that turns a space into U+00A0, or
// folds spaces, breaks nothing, and there is one canonical message per name.
license_name_fold :: proc(s: string, out: []u8) -> (n: int, ok: bool) {
	if !utf8.valid_string(s) {return 0, false}
	space := false
	for r in s {
		if r == ' ' || r == '\t' || r == 0xA0 {
			space = n > 0
			continue
		}
		if r < 0x20 || (r >= 0x7F && r <= 0x9F) || r == utf8.RUNE_ERROR {return 0, false}
		if space {
			if n >= len(out) {return 0, false}
			out[n] = ' '
			n += 1
			space = false
		}
		b, w := utf8.encode_rune(r)
		if n + w > len(out) {return 0, false}
		copy(out[n:], b[:w])
		n += w
	}
	return n, n > 0
}

// A character that changes how text around it is SHOWN without being seen:
// the bidi marks, embeddings, overrides and isolates, the zero-width ones, and
// the BOM. A signed name may hold them (the signature covers what was sold);
// the name is shown without them, so "Licensed to" cannot be made to read as
// something else.
license_name_hidden_rune :: proc(r: rune) -> bool {
	switch r {
	case 0x061C, 0x200B ..= 0x200F, 0x202A ..= 0x202E, 0x2060 ..= 0x2064, 0x2066 ..= 0x2069, 0xFEFF:
		return true
	}
	return false
}

// The name to SHOW (About, the accepted line): license_name without the
// hidden characters. Display only: never signed, never compared.
license_name_display :: proc(l: ^License, buf: []u8) -> string {
	n := 0
	for r in license_name(l) {
		if license_name_hidden_rune(r) {continue}
		b, w := utf8.encode_rune(r)
		if n + w > len(buf) {break}
		copy(buf[n:], b[:w])
		n += w
	}
	return string(buf[:n])
}

// One line of the pasted text, as the parser reads it: CR gone, leading reply
// quotes and blanks gone, trailing blanks gone.
@(private = "file")
license_line_clean :: proc(s: string) -> string {
	t := s
	for len(t) > 0 && (t[len(t) - 1] == '\r' || t[len(t) - 1] == ' ' || t[len(t) - 1] == '\t') {t = t[:len(t) - 1]}
	for len(t) > 0 && (t[0] == ' ' || t[0] == '\t' || t[0] == '>') {t = t[1:]}
	return t
}

@(private = "file")
is_hex_lower :: proc(s: string) -> bool {
	if len(s) == 0 {return false}
	for i in 0 ..< len(s) {
		c := s[i]
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {return false}
	}
	return true
}

// Parse a pasted block (spec §2.1). ok=false on anything else. Nothing in `l`
// aliases `text`.
license_parse :: proc(text: string) -> (l: License, ok: bool) {
	if len(text) == 0 || len(text) > LICENSE_INPUT_MAX {return}
	body := text
	if b := strings.index(text, "BEGIN NEWTPAD LICENSE"); b >= 0 {
		// From the line after the BEGIN line to the line holding END.
		nl := strings.index_byte(text[b:], '\n')
		if nl < 0 {return}
		rest := text[b + nl + 1:]
		e := strings.index(rest, "END NEWTPAD LICENSE")
		if e < 0 {return}
		ls := strings.last_index_byte(rest[:e], '\n')
		body = rest[:ls + 1] if ls >= 0 else ""
	}
	PREFIX := [7]string{LICENSE_FORMAT_LINE, "key ", "name ", "order ", "issued ", "updates-until ", "ed25519"}
	vals: [7]string
	k := 0
	sig_buf: [128]u8
	sig_n := 0
	rest := body
	for len(rest) > 0 {
		nl := strings.index_byte(rest, '\n')
		raw := rest if nl < 0 else rest[:nl]
		rest = "" if nl < 0 else rest[nl + 1:]
		line := license_line_clean(raw)
		if line == "" {continue}
		if k < 7 {
			if k == 0 {
				if line != LICENSE_FORMAT_LINE {return}
			} else if k == 6 {
				// "ed25519" alone (the hex on the next lines), or "ed25519 <hex>".
				if line != PREFIX[6] && !strings.has_prefix(line, "ed25519 ") {return}
				vals[6] = strings.trim_left(line[len(PREFIX[6]):], " \t")
			} else {
				if !strings.has_prefix(line, PREFIX[k]) {return}
				vals[k] = strings.trim_left(line[len(PREFIX[k]):], " \t")
			}
			if k == 6 && vals[6] != "" {
				// The signature's first piece, on the "ed25519" line.
				if !is_hex_lower(vals[6]) || len(vals[6]) > len(sig_buf) {return}
				sig_n = copy(sig_buf[:], vals[6])
			}
			k += 1
			continue
		}
		// After "ed25519": only the rest of a wrapped signature.
		if !is_hex_lower(line) || sig_n + len(line) > len(sig_buf) {return}
		sig_n += copy(sig_buf[sig_n:], line)
	}
	if k != 7 || sig_n != 128 {return}
	if !key_id_ok(vals[1]) || !order_ok(vals[3]) {return}
	l.key_len = copy(l.key_id[:], vals[1])
	l.order_len = copy(l.order[:], vals[3])
	nok: bool
	l.name_len, nok = license_name_fold(vals[2], l.name[:])
	if !nok {return {}, false}
	iok, uok: bool
	l.issued, iok = license_date_parse(vals[4])
	l.until, uok = license_date_parse(vals[5])
	if !iok || !uok || l.issued[0] < 2026 || license_date_cmp(l.until, l.issued) < 0 {return {}, false}
	if !release_hex_decode(string(sig_buf[:]), l.sig[:]) {return {}, false}
	return l, true
}

// The bytes the signature covers: rebuilt from the fields, one LF per line.
license_signed_text :: proc(l: ^License, allocator := context.temp_allocator) -> string {
	ib, ub: [10]u8
	return strings.concatenate(
		{
			LICENSE_FORMAT_LINE, "\nkey ", license_key_id(l), "\nname ", license_name(l), "\norder ", license_order(l),
			"\nissued ", license_date_text(l.issued, ib[:]), "\nupdates-until ", license_date_text(l.until, ub[:]), "\n",
		},
		allocator,
	)
}

// The block as a buyer gets it, and as license.txt stores it: the signature on
// its own lines of LICENSE_SIG_LINE hex, so no line passes 76 columns.
license_block :: proc(l: ^License, allocator := context.temp_allocator) -> string {
	sig := l.sig
	hex := release_hex_encode(sig[:])
	return strings.concatenate(
		{LICENSE_BEGIN, "\n", license_signed_text(l), "ed25519\n", hex[:LICENSE_SIG_LINE], "\n", hex[LICENSE_SIG_LINE:], "\n", LICENSE_END, "\n"},
		allocator,
	)
}

// --- the trusted keys and the revoked list ---------------------------------------

// program/license_pubkey.txt: "none", or "<key-id> <64 hex>" lines, with "#"
// comments and empty lines. Any other line: NO keys at all (fail closed).
license_keys_parse :: proc(text: string) -> (ks: License_Keys) {
	rest := text
	for len(rest) > 0 {
		nl := strings.index_byte(rest, '\n')
		line := strings.trim_space(rest if nl < 0 else rest[:nl])
		rest = "" if nl < 0 else rest[nl + 1:]
		if line == "" || line[0] == '#' || line == "none" {continue}
		sp := strings.index_byte(line, ' ')
		if sp < 0 || ks.n >= LICENSE_KEYS_MAX {return {}}
		id := line[:sp]
		hex := strings.trim_left(line[sp + 1:], " ")
		k := &ks.keys[ks.n]
		if !key_id_ok(id) || !release_hex_decode(hex, k.pub[:]) {return {}}
		for j in 0 ..< ks.n {
			if string(ks.keys[j].id[:ks.keys[j].id_len]) == id {return {}} // one key per ID
		}
		k.id_len = copy(k.id[:], id)
		ks.n += 1
	}
	return
}

// program/license_revoked.txt: "order <id>" or "key <key-id>" lines, "#"
// comments. An unknown line is ignored here: a typo must not withdraw every key.
// `newtpad-sign revoked-lint` (license_revoked_lint) refuses such a line before
// a release, so a typo is caught instead of silently revoking nothing.
license_revoked :: proc(list: string, l: ^License) -> bool {
	rest := list
	for len(rest) > 0 {
		nl := strings.index_byte(rest, '\n')
		line := strings.trim_space(rest if nl < 0 else rest[:nl])
		rest = "" if nl < 0 else rest[nl + 1:]
		if strings.has_prefix(line, "order ") && strings.trim_space(line[6:]) == license_order(l) {return true}
		if strings.has_prefix(line, "key ") && strings.trim_space(line[4:]) == license_key_id(l) {return true}
	}
	return false
}

// The revoked list's own check, for the tool: 0 when every line is a comment, a
// blank, or EXACTLY "order <id>" / "key <key-id>" (one space, a valid ID, no
// other text); else the 1-based number of the first other line.
license_revoked_lint :: proc(list: string) -> (bad_line: int) {
	rest := list
	no := 0
	for len(rest) > 0 {
		nl := strings.index_byte(rest, '\n')
		line := rest if nl < 0 else rest[:nl]
		rest = "" if nl < 0 else rest[nl + 1:]
		no += 1
		if len(line) > 0 && line[len(line) - 1] == '\r' {line = line[:len(line) - 1]}
		t := strings.trim_space(line)
		if t == "" || t[0] == '#' {continue}
		if strings.has_prefix(line, "order ") && order_ok(line[6:]) {continue}
		if strings.has_prefix(line, "key ") && key_id_ok(line[4:]) {continue}
		return no
	}
	return 0
}

// THE CHECK (spec §2.2). First failure wins. The revoked list is read only for a
// block whose signature verified, so a forgery learns nothing from it.
license_check :: proc(keys: ^License_Keys, revoked: string, text: string) -> (v: License_Verdict, l: License) {
	ok: bool
	l, ok = license_parse(text)
	if !ok {return .Not_License, {}}
	found := -1
	for i in 0 ..< keys.n {
		k := &keys.keys[i]
		if string(k.id[:k.id_len]) == license_key_id(&l) {found = i;break}
	}
	if found < 0 {return .Unknown_Key, l}
	pub := keys.keys[found].pub
	pk: ed25519.Public_Key
	if !ed25519.public_key_set_bytes(&pk, pub[:]) {return .Unknown_Key, l}
	msg := license_signed_text(&l)
	if !ed25519.verify(&pk, transmute([]u8)msg, l.sig[:]) {return .Bad_Signature, l}
	if license_revoked(revoked, &l) {return .Revoked, l}
	return .Ok, l
}

// --- the rules ------------------------------------------------------------------

// THE UPDATE WINDOW (spec §6). `licensed`: a key that passed license_check.
// `release_date` is the date in the release's SIGNED .sig, never the PC clock.
// Evaluation is never refused an update: an evaluator runs the newest build.
license_update_allows :: proc(licensed: bool, until, release_date: [3]int) -> bool {
	if !licensed {return true}
	return license_date_cmp(release_date, until) <= 0
}

// THE REMINDER (spec §4.2). Day numbers (license_day_number) of the local
// calendar; 0 = never. Shown at a save that succeeded, when this is true.
license_reminder_due :: proc(licensed: bool, first_run, last_shown, today: int) -> bool {
	if licensed || first_run <= 0 {return false}
	if today - first_run < LICENSE_QUIET_DAYS {return false}
	return last_shown != today
}

// The first-run day to keep: today when there is none; else the one stored,
// also when it is in the future (the clock went back, or the file was edited).
// A future first run already means "not due" (today - first_run < 14), so it is
// kept and never rewritten.
license_first_run_fix :: proc(first_run, today: int) -> int {
	if first_run <= 0 {return today}
	return first_run
}

// --- signing (tools/sign and the tests) -----------------------------------------

// A signed license for the 32-byte private seed. The fields are checked by the
// same rules the parser uses; ok=false when one fails.
license_sign :: proc(seed: []u8, key_id, name, order: string, issued, until: [3]int) -> (l: License, ok: bool) {
	if !key_id_ok(key_id) || !order_ok(order) || !license_date_valid(issued) || !license_date_valid(until) || issued[0] < 2026 || license_date_cmp(until, issued) < 0 {return {}, false}
	nok: bool
	l.name_len, nok = license_name_fold(name, l.name[:])
	if !nok {return {}, false}
	l.key_len = copy(l.key_id[:], key_id)
	l.order_len = copy(l.order[:], order)
	l.issued, l.until = issued, until
	priv: ed25519.Private_Key
	defer ed25519.private_key_clear(&priv)
	if !ed25519.private_key_set_bytes(&priv, seed) {return {}, false}
	msg := license_signed_text(&l)
	ed25519.sign(&priv, transmute([]u8)msg, l.sig[:])
	return l, true
}
