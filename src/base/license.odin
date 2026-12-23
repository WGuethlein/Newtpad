// Layer: base -- THE LICENSE CHECK (license spec the design notes; the project notes). Pure: text in, a verdict out. No disk, no
// clock, no network. Every rule a security review needs is in this file:
//
//   license_parse          the pasted block -> fields (strict, mail-tolerant)
//   license_check          parse -> trusted key -> signature -> revoked -> .Ok
//   license_covers         whether a key covers a build (its release date)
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
// No line is longer than 76 columns (LICENSE_LINE_MAX), so a mail client that
// wraps at 76 changes nothing. The parser also takes the one-line form
// "ed25519 <128 hex>", wrapped anywhere.
//
// THE FORMAT CAN GROW (spec "Amended 2026-12-19"). A copy sold today must accept
// keys made years later. Between the format line and "ed25519", every line is
// "<field> <value>". The fields this version knows (key, name, org, seats,
// order, issued, updates-until) must come in that order, at most once each;
// `org` and `seats` are optional. A line whose field it does NOT know is
// signed like any other and then ignored: nothing from it is shown, stored
// apart or acted on. A field whose name starts with "!" is CRITICAL: a version
// that does not know it refuses the key (.Needs_Newer_Version). This version
// knows no critical field, so every "!" line is one.
//
// The SIGNED MESSAGE is every line from "newtpad-license 1" to the line before
// "ed25519", in the order given, each with one LF, in canonical form: the
// mail client's changes (CRLF, indents, reply quotes; inside a VALUE also runs
// of blanks and no-break spaces) taken out, the values otherwise as signed
// (License.signed). Between a field name and its value only an ASCII space
// starts the value: a no-break space there makes the line refused.
// A key with no new line signs the same six lines, byte for byte, as before the
// amendment. The first line is a domain tag: a signature made over anything
// else (a release .sig, "newtpad-release 1") cannot pass as a license, and the
// license key pair is a different pair from the release key pair anyway.
//
// No feature is ever locked. A refused, revoked or absent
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
LICENSE_LINE_MAX :: 76 // every signed line, known or not, in canonical form
LICENSE_FIELD_NAME_MAX :: 32 // without a leading "!"
// Field lines between the format line and "ed25519", known and unknown alike:
// an ignored line still counts, so ignoring cannot make the parser work
// without bound. 5 required + org + seats leaves 17 for later fields.
LICENSE_FIELD_LINES_MAX :: 24
LICENSE_SIGNED_MAX :: 2048 // the format line + 24 lines of at most 76+1 bytes
LICENSE_SEATS_MAX :: 1_000_000
LICENSE_QUIET_DAYS :: 14 // owner decision P01
LICENSE_YEARS :: 3 // owner decision D7

License_Verdict :: enum u8 {
	Ok,
	Not_License, // the block does not parse
	Unknown_Key, // no trusted public key has its key ID
	Bad_Signature,
	Revoked, // a refund, a chargeback, a key posted in public: evaluation, no hostile text
	Needs_Newer_Version, // a signed critical ("!") field this version does not know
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
	org:       [LICENSE_NAME_MAX]u8, // optional; same rules as the name
	org_len:   int,
	seats:     int, // 0: no seats line, which means one seat. Shown only, never enforced
	critical:  bool, // a "!" field this version does not know
	// license_parse failed on a format line "newtpad-license <n>", n > 1: a
	// later format. Set only with ok=false, so it can never become Ok.
	newer_format: bool,
	// The exact bytes the signature covers, unknown lines included: what
	// license_check verifies and license_block writes back.
	signed:    [LICENSE_SIGNED_MAX]u8,
	signed_len: int,
	sig:       [64]u8,
}

license_key_id :: proc(l: ^License) -> string {return string(l.key_id[:l.key_len])}
license_name :: proc(l: ^License) -> string {return string(l.name[:l.name_len])}
license_order :: proc(l: ^License) -> string {return string(l.order[:l.order_len])}
license_org :: proc(l: ^License) -> string {return string(l.org[:l.org_len])}
// The seat count to show: 1 when the key has no seats line.
license_seats :: proc(l: ^License) -> int {return max(l.seats, 1)}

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

// The same for a renewal: the years count from the LATER of the renewal day and the
// old key's last day, so a customer who renews early loses nothing.
license_renew_until :: proc(renewed, old_until: [3]int, years: int) -> [3]int {
	return license_until_for(old_until if license_date_cmp(old_until, renewed) > 0 else renewed, years)
}

// How many years of updates a key gives: license_until_for's inverse. 0 when its
// two dates are not a whole number of years apart.
license_years :: proc(issued, until: [3]int) -> int {
	n := until[0] - issued[0]
	return n if n > 0 && license_until_for(issued, n) == until else 0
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
	return license_text_display(license_name(l), buf)
}

// The organization to show, by the same rule as the name.
license_org_display :: proc(l: ^License, buf: []u8) -> string {
	return license_text_display(license_org(l), buf)
}

@(private = "file")
license_text_display :: proc(s: string, buf: []u8) -> string {
	n := 0
	for r in s {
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

// The known fields, in their one canonical order. 0: a field this version does
// not know (ignored, or refused when critical). -1: not a field name at all.
@(private = "file")
LICENSE_FIELD_KEY :: 1
@(private = "file")
LICENSE_FIELD_NAME :: 2
@(private = "file")
LICENSE_FIELD_ORG :: 3
@(private = "file")
LICENSE_FIELD_SEATS :: 4
@(private = "file")
LICENSE_FIELD_ORDER :: 5
@(private = "file")
LICENSE_FIELD_ISSUED :: 6
@(private = "file")
LICENSE_FIELD_UNTIL :: 7

// A field name: an optional "!" (critical), then a-z, then a-z 0-9 "-", at most
// LICENSE_FIELD_NAME_MAX after the "!". "newtpad-license" and "ed25519" are the
// block's own lines, never fields.
@(private = "file")
license_field_rank :: proc(name: string) -> int {
	f := name[1:] if len(name) > 0 && name[0] == '!' else name
	if len(f) < 1 || len(f) > LICENSE_FIELD_NAME_MAX || f[0] < 'a' || f[0] > 'z' {return -1}
	for i in 0 ..< len(f) {
		c := f[i]
		if !((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-') {return -1}
	}
	if f != name {return 0} // every "!" field: this version knows no critical field
	switch f {
	case "key":
		return LICENSE_FIELD_KEY
	case "name":
		return LICENSE_FIELD_NAME
	case "org":
		return LICENSE_FIELD_ORG
	case "seats":
		return LICENSE_FIELD_SEATS
	case "order":
		return LICENSE_FIELD_ORDER
	case "issued":
		return LICENSE_FIELD_ISSUED
	case "updates-until":
		return LICENSE_FIELD_UNTIL
	case "newtpad-license", "ed25519":
		return -1
	}
	return 0
}

// "1" to "1000000": digits only, no sign, no leading zero. 0 when not.
@(private = "file")
license_seats_parse :: proc(s: string) -> int {
	if len(s) < 1 || len(s) > 7 || s[0] == '0' {return 0}
	n := 0
	for i in 0 ..< len(s) {
		if s[i] < '0' || s[i] > '9' {return 0}
		n = n * 10 + int(s[i] - '0')
	}
	return n if n <= LICENSE_SEATS_MAX else 0
}

// One canonical line, "<field> <value>\n", onto the signed bytes. false: the
// line passes LICENSE_LINE_MAX, or the bytes would pass LICENSE_SIGNED_MAX.
@(private = "file")
license_signed_put :: proc(l: ^License, field, value: string) -> bool {
	n := len(field) + (1 + len(value) if value != "" else 0)
	if n > LICENSE_LINE_MAX || l.signed_len + n + 1 > LICENSE_SIGNED_MAX {return false}
	l.signed_len += copy(l.signed[l.signed_len:], field)
	if value != "" {
		l.signed[l.signed_len] = ' '
		l.signed_len += 1
		l.signed_len += copy(l.signed[l.signed_len:], value)
	}
	l.signed[l.signed_len] = '\n'
	l.signed_len += 1
	return true
}

// "newtpad-license <n>" with n a later format: digits, no leading zero, not 1,
// at most 9 of them. "newtpad-license 01" is not a format line at all.
@(private = "file")
license_format_later :: proc(line: string) -> bool {
	P :: "newtpad-license "
	if !strings.has_prefix(line, P) {return false}
	n := line[len(P):]
	if len(n) < 1 || len(n) > 9 || n[0] < '1' || n[0] > '9' || n == "1" {return false}
	for i in 0 ..< len(n) {if n[i] < '0' || n[i] > '9' {return false}}
	return true
}

// Parse a pasted block (spec and its amendment). ok=false on anything
// else. A critical field this version does not know still parses (l.critical):
// license_check refuses it only after the signature verified. Nothing in `l`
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
	Stage :: enum {Format, Fields, Signature}
	stage := Stage.Format
	last := 0 // the rank of the last known field: they come in order, once each
	seen: bit_set[0 ..= LICENSE_FIELD_UNTIL]
	fields := 0
	issued, until: string
	sig_buf: [128]u8
	sig_n := 0
	rest := body
	for len(rest) > 0 {
		nl := strings.index_byte(rest, '\n')
		raw := rest if nl < 0 else rest[:nl]
		rest = "" if nl < 0 else rest[nl + 1:]
		line := license_line_clean(raw)
		if line == "" {continue}
		switch stage {
		case .Format:
			if line != LICENSE_FORMAT_LINE {
				return {newer_format = license_format_later(line)}, false
			}
			if !license_signed_put(&l, LICENSE_FORMAT_LINE, "") {return {}, false}
			stage = .Fields
		case .Fields:
			if line == "ed25519" || strings.has_prefix(line, "ed25519 ") {
				// "ed25519" alone (the hex on the next lines), or "ed25519 <hex>".
				first := strings.trim_left(line[len("ed25519"):], " \t")
				if first != "" {
					if !is_hex_lower(first) || len(first) > len(sig_buf) {return {}, false}
					sig_n = copy(sig_buf[:], first)
				}
				stage = .Signature
				continue
			}
			fields += 1
			if fields > LICENSE_FIELD_LINES_MAX {return {}, false}
			sp := strings.index_byte(line, ' ')
			if sp < 0 {return {}, false}
			field := line[:sp]
			value := strings.trim_left(line[sp + 1:], " \t")
			rank := license_field_rank(field)
			if rank < 0 {return {}, false}
			if rank == 0 {
				// Not known here: kept for the signature only, in canonical form.
				vb: [LICENSE_LINE_MAX]u8
				vn, vok := license_name_fold(value, vb[:])
				if !vok || !license_signed_put(&l, field, string(vb[:vn])) {return {}, false}
				if field[0] == '!' {l.critical = true}
				continue
			}
			if rank <= last {return {}, false} // out of order, or a known field twice
			last = rank
			seen += {rank}
			canon := value
			switch rank {
			case LICENSE_FIELD_KEY:
				if !key_id_ok(value) {return {}, false}
				l.key_len = copy(l.key_id[:], value)
			case LICENSE_FIELD_NAME:
				nok: bool
				l.name_len, nok = license_name_fold(value, l.name[:])
				if !nok {return {}, false}
				canon = license_name(&l)
			case LICENSE_FIELD_ORG:
				ook: bool
				l.org_len, ook = license_name_fold(value, l.org[:])
				if !ook {return {}, false}
				canon = license_org(&l)
			case LICENSE_FIELD_SEATS:
				l.seats = license_seats_parse(value)
				if l.seats == 0 {return {}, false}
			case LICENSE_FIELD_ORDER:
				if !order_ok(value) {return {}, false}
				l.order_len = copy(l.order[:], value)
			case LICENSE_FIELD_ISSUED:
				issued = value
			case LICENSE_FIELD_UNTIL:
				until = value
			}
			if !license_signed_put(&l, field, canon) {return {}, false}
		case .Signature:
			// After "ed25519": only the rest of a wrapped signature.
			if !is_hex_lower(line) || sig_n + len(line) > len(sig_buf) {return {}, false}
			sig_n += copy(sig_buf[sig_n:], line)
		}
	}
	REQUIRED :: bit_set[0 ..= LICENSE_FIELD_UNTIL]{LICENSE_FIELD_KEY, LICENSE_FIELD_NAME, LICENSE_FIELD_ORDER, LICENSE_FIELD_ISSUED, LICENSE_FIELD_UNTIL}
	if stage != .Signature || sig_n != 128 || seen & REQUIRED != REQUIRED {return {}, false}
	iok, uok: bool
	l.issued, iok = license_date_parse(issued)
	l.until, uok = license_date_parse(until)
	if !iok || !uok || l.issued[0] < 2026 || license_date_cmp(l.until, l.issued) < 0 {return {}, false}
	if !release_hex_decode(string(sig_buf[:]), l.sig[:]) {return {}, false}
	return l, true
}

// The bytes the signature covers: every line of the block before "ed25519",
// unknown ones included, in canonical form, one LF each. A view into `l`.
license_signed_text :: proc(l: ^License) -> string {
	return string(l.signed[:l.signed_len])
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

// THE CHECK. First failure wins: does not parse, no trusted key,
// bad signature, revoked, a critical field this version does not know. The revoked list is read only for a
// block whose signature verified, so a forgery learns nothing from it.
license_check :: proc(keys: ^License_Keys, revoked: string, text: string) -> (v: License_Verdict, l: License) {
	ok: bool
	l, ok = license_parse(text)
	// A later format grants nothing here, so it needs no signature: it only
	// changes the words ("needs a newer version"), never the outcome.
	if !ok {return .Needs_Newer_Version if l.newer_format else .Not_License, {}}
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
	// After the signature: a forgery cannot make a key ask for an update.
	if l.critical {return .Needs_Newer_Version, l}
	return .Ok, l
}

// --- the rules ------------------------------------------------------------------

// Before the first version sold: the version's major number is 0.
// "0.142.2" yes; "1.0.0", "1.0.0-rc1", "10.0.0" no. A string with no digits
// before its first "." is not a version and counts as before sales (sells
// nothing rather than something by accident).
license_version_before_sales :: proc(v: string) -> bool {
	dot := strings.index_byte(v, '.')
	if dot < 1 {return true}
	major := 0
	for i in 0 ..< dot {
		if v[i] < '0' || v[i] > '9' {return true}
		major = major * 10 + int(v[i] - '0')
		if major > 1000 {return false}
	}
	return major == 0
}

// WHAT A KEY COVERS. A key covers a build whose
// release date is on or before the key's updates-until. Nothing is refused or
// locked: a copy that runs a build its key does not cover acts as a copy with
// no key (the reminder, worded for a renewal). `build_date` is the build's own
// compile date (UTC), never the PC clock.
license_covers :: proc(until, build_date: [3]int) -> bool {
	return license_date_cmp(build_date, until) <= 0
}

// THE RENEWAL REMINDER: a key the running build is newer than. No quiet days:
// the key was paid for and used; it is due the first day the build is not
// covered, then once a day.
license_renew_due :: proc(last_shown, today: int) -> bool {
	return today > 0 && last_shown != today
}

// THE REMINDER. Day numbers (license_day_number) of the local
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

// A rune the SIGNER refuses in a name or an org. The parser
// still accepts them (it stays lenient; released keys must keep checking), but
// only the vendor signs, so refusing them here protects every copy. Hard-coded
// from Unicode 15.1, as core has no category tables: general category Cf
// (format), Zl and Zp (line and paragraph separators), Zs (space separators)
// other than U+0020, the Hangul fillers U+115F U+1160 U+3164 U+FFA0, U+034F
// COMBINING GRAPHEME JOINER, U+2800 BRAILLE PATTERN BLANK. Each one can make a
// name look blank, empty or like something else.
license_signer_rune_refused :: proc(r: rune) -> bool {
	switch r {
	// Cf
	case 0x00AD, 0x0600 ..= 0x0605, 0x061C, 0x06DD, 0x070F, 0x0890 ..= 0x0891, 0x08E2, 0x180E, 0x200B ..= 0x200F, 0x202A ..= 0x202E, 0x2060 ..= 0x2064, 0x2066 ..= 0x206F, 0xFEFF, 0xFFF9 ..= 0xFFFB, 0x110BD, 0x110CD, 0x13430 ..= 0x1343F, 0x1BCA0 ..= 0x1BCA3, 0x1D173 ..= 0x1D17A, 0xE0001, 0xE0020 ..= 0xE007F:
		return true
	// Zl, Zp
	case 0x2028, 0x2029:
		return true
	// Zs other than U+0020
	case 0x00A0, 0x1680, 0x2000 ..= 0x200A, 0x202F, 0x205F, 0x3000:
		return true
	// Fillers and blanks that are letters or marks, not spaces
	case 0x115F, 0x1160, 0x3164, 0xFFA0, 0x034F, 0x2800:
		return true
	}
	return false
}

// The signer's own rule for --name (is_name) and --org: "" when allowed, else
// why not. On top of the parser's rules: no rune of license_signer_rune_refused,
// and a NAME holds no "(" or ")" and no word "seats" in any case, so a personal
// key cannot be made to read "Name, Org (250 seats)" in About.
license_signer_text_refused :: proc(s: string, is_name: bool) -> string {
	for r in s {
		if license_signer_rune_refused(r) {return "an invisible, blank or format character (spaces must be plain U+0020)"}
	}
	if is_name {
		if strings.contains_any(s, "()") {return "\"(\" or \")\" in the name"}
		if strings.contains(strings.to_lower(s, context.temp_allocator), "seats") {return "the word \"seats\" in the name"}
	}
	return ""
}

// A signed license for the 32-byte private seed. org "" and seats 0 write no
// line (the block is then byte for byte a pre-amendment key). The block is
// built as text and read back by license_parse, so the signer cannot write
// what the parser would read differently; ok=false when a field fails.
license_sign :: proc(seed: []u8, key_id, name, order: string, issued, until: [3]int, org := "", seats := 0) -> (l: License, ok: bool) {
	// Folded first: a name or org with a line break must fail, never become a
	// second line of the block.
	nb, ob: [LICENSE_NAME_MAX]u8
	nn, nok := license_name_fold(name, nb[:])
	if !nok {return {}, false}
	on := 0
	if org != "" {
		ook: bool
		on, ook = license_name_fold(org, ob[:])
		if !ook {return {}, false}
	}
	if !key_id_ok(key_id) || !order_ok(order) || !license_date_valid(issued) || !license_date_valid(until) {return {}, false}
	if seats != 0 && (seats < 1 || seats > LICENSE_SEATS_MAX) {return {}, false}
	ib, ub: [10]u8
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, LICENSE_FORMAT_LINE + "\nkey ")
	strings.write_string(&b, key_id)
	strings.write_string(&b, "\nname ")
	strings.write_string(&b, string(nb[:nn]))
	if on > 0 {
		strings.write_string(&b, "\norg ")
		strings.write_string(&b, string(ob[:on]))
	}
	if seats != 0 {
		strings.write_string(&b, "\nseats ")
		strings.write_int(&b, seats)
	}
	strings.write_string(&b, "\norder ")
	strings.write_string(&b, order)
	strings.write_string(&b, "\nissued ")
	strings.write_string(&b, license_date_text(issued, ib[:]))
	strings.write_string(&b, "\nupdates-until ")
	strings.write_string(&b, license_date_text(until, ub[:]))
	strings.write_string(&b, "\ned25519 ")
	strings.write_string(&b, strings.repeat("0", 128, context.temp_allocator))
	strings.write_string(&b, "\n")
	l, ok = license_parse(strings.to_string(b))
	if !ok || l.critical {return {}, false}
	priv: ed25519.Private_Key
	defer ed25519.private_key_clear(&priv)
	if !ed25519.private_key_set_bytes(&priv, seed) {return {}, false}
	msg := license_signed_text(&l)
	ed25519.sign(&priv, transmute([]u8)msg, l.sig[:])
	return l, true
}
