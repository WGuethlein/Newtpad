package base

import "core:crypto/ed25519"
import "core:fmt"
import "core:strings"
import "core:testing"

// FIXED TEST SEEDS. Never the owner's license key: its private half is not in
// the repo, and src/program/license_pubkey.txt says "none" until he makes it.
@(private = "file")
LT_SEED := [32]u8{5, 4, 3, 2, 1, 5, 4, 3, 2, 1, 5, 4, 3, 2, 1, 5, 4, 3, 2, 1, 5, 4, 3, 2, 1, 5, 4, 3, 2, 1, 5, 4}
@(private = "file")
LT_OTHER := [32]u8{8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8}

@(private = "file")
lt_keys :: proc(id: string, seed: [32]u8) -> License_Keys {
	s := seed
	pub, _ := release_public_key(s[:])
	return license_keys_parse(fmt.tprintf("# test\n%s %s\n", id, release_hex_encode(pub[:])))
}

@(private = "file")
lt_block :: proc(t: ^testing.T, seed: [32]u8, id := "k1", name := "Jane Example", order := "txn_01hv8example") -> string {
	s := seed
	l, ok := license_sign(s[:], id, name, order, {2026, 12, 20}, {2029, 12, 20})
	testing.expect(t, ok, "license_sign")
	return license_block(&l)
}

// The block in the one-line signature form ("ed25519 <128 hex>"), which the
// parser still takes.
@(private = "file")
lt_one_line :: proc(b: string) -> string {
	i := strings.index(b, "ed25519\n")
	h1 := b[i + 8:i + 8 + 64]
	h2 := b[i + 8 + 65:i + 8 + 65 + 64]
	return strings.concatenate({b[:i], "ed25519 ", h1, h2, b[i + 8 + 65 + 64:]}, context.temp_allocator)
}

// A mail client's word wrap at `cols`: a longer line breaks at its last space
// within the limit (the space dropped), or hard at the limit when it has none.
@(private = "file")
lt_word_wrap :: proc(text: string, cols: int) -> string {
	b := strings.builder_make(context.temp_allocator)
	for line in strings.split_lines(text, context.temp_allocator) {
		rest := line
		for len(rest) > cols {
			cut := strings.last_index_byte(rest[:cols + 1], ' ')
			if cut > 0 {
				strings.write_string(&b, rest[:cut])
				rest = rest[cut + 1:]
			} else {
				strings.write_string(&b, rest[:cols])
				rest = rest[cols:]
			}
			strings.write_byte(&b, '\n')
		}
		strings.write_string(&b, rest)
		strings.write_byte(&b, '\n')
	}
	return strings.to_string(b)
}

@(test)
license_round_trip :: proc(t: ^testing.T) {
	keys := lt_keys("k1", LT_SEED)
	testing.expect(t, keys.n == 1, "one trusted key")
	b := lt_block(t, LT_SEED)
	testing.expect(t, strings.has_prefix(b, "----- BEGIN NEWTPAD LICENSE -----\nnewtpad-license 1\nkey k1\nname Jane Example\norder txn_01hv8example\nissued 2026-12-20\nupdates-until 2029-12-20\ned25519\n"), "the block's format: ed25519 on its own line")
	testing.expect(t, strings.has_suffix(b, "\n----- END NEWTPAD LICENSE -----\n"), "the END line")
	v, l := license_check(&keys, "", b)
	testing.expectf(t, v == .Ok, "a good block checks: %v", v)
	testing.expect(t, license_name(&l) == "Jane Example" && license_order(&l) == "txn_01hv8example" && license_key_id(&l) == "k1", "the fields")
	testing.expect(t, l.issued == {2026, 12, 20} && l.until == {2029, 12, 20}, "the dates")
	// What license.txt stores is the block re-emitted: it checks again.
	again := license_block(&l)
	testing.expect(t, again == b, "the canonical block round-trips byte for byte")
	// A UTF-8 name.
	u := lt_block(t, LT_SEED, name = "José  Müller\tÅström")
	v, l = license_check(&keys, "", u)
	testing.expectf(t, v == .Ok && license_name(&l) == "José Müller Åström", "a UTF-8 name, blanks folded: %v %q", v, license_name(&l))
	// The longest name: no line of the block passes 76 columns.
	long := lt_block(t, LT_SEED, name = strings.repeat("n", LICENSE_NAME_MAX, context.temp_allocator))
	widest := 0
	for line in strings.split_lines(long, context.temp_allocator) {widest = max(widest, len(line))}
	testing.expectf(t, widest <= 76, "no line of a block passes 76 columns: %d", widest)
	v, _ = license_check(&keys, "", long)
	testing.expectf(t, v == .Ok, "the longest name checks: %v", v)
	// A no-break space signs and reads as a space: one canonical message.
	nb := lt_block(t, LT_SEED, name = "Jane\u00a0Example")
	testing.expect(t, nb == b, "a no-break space in the signer's name gives the same block")
	nbsp, _ := strings.replace(b, "name Jane Example", "name Jane\u00a0Example", 1, context.temp_allocator)
	v, l = license_check(&keys, "", nbsp)
	testing.expectf(t, v == .Ok && license_name(&l) == "Jane Example", "a no-break space a mail client put in the name: %v %q", v, license_name(&l))
	// Shown without bidi and zero-width characters; signed and checked with them.
	bidi := lt_block(t, LT_SEED, name = "Jane\u202eelpmaxE\u200b")
	v, l = license_check(&keys, "", bidi)
	db: [LICENSE_NAME_MAX]u8
	testing.expectf(t, v == .Ok && license_name(&l) == "Jane\u202eelpmaxE\u200b" && license_name_display(&l, db[:]) == "JaneelpmaxE", "bidi and zero-width: signed as is, shown without: %v %q", v, license_name_display(&l, db[:]))
}

@(test)
license_parse_tolerance :: proc(t: ^testing.T) {
	keys := lt_keys("k1", LT_SEED)
	b := lt_block(t, LT_SEED)
	// CRLF, as Windows mail clients copy it.
	crlf, _ := strings.replace_all(b, "\n", "\r\n", context.temp_allocator)
	v, _ := license_check(&keys, "", crlf)
	testing.expectf(t, v == .Ok, "CRLF: %v", v)
	// Indented, and quoted as a reply.
	ind, _ := strings.replace_all(b, "\n", "\n    ", context.temp_allocator)
	v, _ = license_check(&keys, "", ind)
	testing.expectf(t, v == .Ok, "indented: %v", v)
	quo, _ := strings.replace_all(b, "\n", "\n> ", context.temp_allocator)
	v, _ = license_check(&keys, "", strings.concatenate({"> ", quo}, context.temp_allocator))
	testing.expectf(t, v == .Ok, "quoted as a reply: %v", v)
	// The one-line form, and its 128-character signature wrapped anywhere, with
	// blank lines.
	b1 := lt_one_line(b)
	v, _ = license_check(&keys, "", b1)
	testing.expectf(t, v == .Ok, "the one-line form ed25519 <128 hex>: %v", v)
	i := strings.index(b1, "ed25519 ") + len("ed25519 ")
	wrapped := strings.concatenate({b1[:i + 60], "\n\n", b1[i + 60:i + 100], "\n", b1[i + 100:]}, context.temp_allocator)
	v, _ = license_check(&keys, "", wrapped)
	testing.expectf(t, v == .Ok, "a wrapped signature: %v", v)
	// "ed25519" alone on its line, the hex on the lines after (a client that
	// broke the one-line form at its space).
	alone, _ := strings.replace(b1, "ed25519 ", "ed25519\n", 1, context.temp_allocator)
	v, _ = license_check(&keys, "", alone)
	testing.expectf(t, v == .Ok, "ed25519 alone, 128 hex on the next line: %v", v)
	// A mail client's 76-column word wrap: of the block as written, of the
	// one-line form, and of a block with the longest name.
	v, _ = license_check(&keys, "", lt_word_wrap(b, 76))
	testing.expectf(t, v == .Ok, "the block word-wrapped at 76: %v", v)
	v, _ = license_check(&keys, "", lt_word_wrap(b1, 76))
	testing.expectf(t, v == .Ok, "the one-line form word-wrapped at 76: %v", v)
	longest := lt_block(t, LT_SEED, name = strings.concatenate({strings.repeat("Abcdefghi ", 6, context.temp_allocator), "Abcdefghij"}, context.temp_allocator))
	v, _ = license_check(&keys, "", lt_word_wrap(longest, 76))
	testing.expectf(t, v == .Ok, "a 70-byte name word-wrapped at 76: %v", v)
	// The whole email around it.
	mail := strings.concatenate({"Hello Jane,\n\nThank you. Your key:\n\n", b, "\nKind regards,\nNewtpad\n"}, context.temp_allocator)
	v, _ = license_check(&keys, "", mail)
	testing.expectf(t, v == .Ok, "the email around the block: %v", v)
	// No markers: the bare lines.
	bare := b[len(LICENSE_BEGIN) + 1:len(b) - len(LICENSE_END) - 1]
	v, _ = license_check(&keys, "", bare)
	testing.expectf(t, v == .Ok, "no BEGIN/END lines: %v", v)
}

@(test)
license_parse_refusals :: proc(t: ^testing.T) {
	keys := lt_keys("k1", LT_SEED)
	b := lt_block(t, LT_SEED)
	bad :: proc(t: ^testing.T, keys: ^License_Keys, text, why: string) {
		v, _ := license_check(keys, "", text)
		testing.expectf(t, v == .Not_License, "%s: want Not_License, got %v", why, v)
	}
	swap :: proc(s, from, to: string) -> string {
		r, _ := strings.replace(s, from, to, 1, context.temp_allocator)
		return r
	}
	bad(t, &keys, "", "empty")
	bad(t, &keys, "hello", "not a block")
	bad(t, &keys, strings.concatenate({b[:len(b) - len(LICENSE_END) - 1]}, context.temp_allocator), "BEGIN with no END")
	// "newtpad-license 2" is a later format, not junk: license_later_format.
	bad(t, &keys, swap(b, "newtpad-license 1", "newtpad-release 1"), "a release tag")
	bad(t, &keys, swap(b, "key k1", "key K1"), "key ID upper case")
	bad(t, &keys, swap(b, "key k1", "key k1234567890123456"), "key ID too long")
	bad(t, &keys, swap(b, "order txn_01hv8example", "order txn 01"), "order with a space")
	bad(t, &keys, swap(b, "order txn_01hv8example", strings.concatenate({"order ", strings.repeat("x", 65, context.temp_allocator)}, context.temp_allocator)), "order too long")
	bad(t, &keys, swap(b, "name Jane Example", "name "), "empty name")
	bad(t, &keys, swap(b, "name Jane Example", strings.concatenate({"name ", strings.repeat("n", LICENSE_NAME_MAX + 1, context.temp_allocator)}, context.temp_allocator)), "name too long")
	bad(t, &keys, swap(b, "name Jane Example", "name Jane\x01Example"), "a control character")
	bad(t, &keys, swap(b, "name Jane Example", "name Jane\xc2\x85Example"), "a C1 control character")
	bad(t, &keys, swap(b, "name Jane Example", "name Jane\xffExample"), "not UTF-8")
	bad(t, &keys, swap(b, "issued 2026-12-20", "issued 2026-02-29"), "Feb 29 in a common year")
	bad(t, &keys, swap(b, "issued 2026-12-20", "issued 2026-13-01"), "month 13")
	bad(t, &keys, swap(b, "issued 2026-12-20", "issued 2025-12-20"), "issued before 2026")
	bad(t, &keys, swap(b, "issued 2026-12-20", "issued 2026-12-2"), "a short date")
	bad(t, &keys, swap(b, "updates-until 2029-12-20", "updates-until 2026-12-19"), "until before issued")
	bad(t, &keys, swap(b, "issued 2026-12-20\n", ""), "a line missing")
	bad(t, &keys, swap(b, "order txn_01hv8example\n", "order txn_01hv8example\nseats 1\n"), "an extra line")
	bad(t, &keys, swap(b, "name Jane Example\norder txn_01hv8example", "order txn_01hv8example\nname Jane Example"), "lines out of order")
	b1 := lt_one_line(b)
	i := strings.index(b1, "ed25519 ") + len("ed25519 ")
	bad(t, &keys, strings.concatenate({b1[:i + 127], b1[i + 128:]}, context.temp_allocator), "a signature one character short")
	bad(t, &keys, strings.concatenate({b1[:i + 128], "0", b1[i + 128:]}, context.temp_allocator), "a signature one character long")
	bad(t, &keys, swap(b, "ed25519\n", "ed25519x\n"), "ed25519x")
	bad(t, &keys, swap(b, "ed25519\n", "ed25519\nzz\n"), "a line that is not hex after ed25519")
	upper := strings.concatenate({b1[:i], strings.to_upper(b1[i:i + 128], context.temp_allocator), b1[i + 128:]}, context.temp_allocator)
	bad(t, &keys, upper, "upper-case hex")
	bad(t, &keys, strings.concatenate({b[:len(b) - len(LICENSE_END) - 1], "thank you\n", LICENSE_END, "\n"}, context.temp_allocator), "text after the signature inside the block")
	big := strings.concatenate({strings.repeat(" ", LICENSE_INPUT_MAX, context.temp_allocator), b}, context.temp_allocator)
	bad(t, &keys, big, "over the 64 KB cap")
}

@(test)
license_check_order :: proc(t: ^testing.T) {
	keys := lt_keys("k1", LT_SEED)
	b := lt_block(t, LT_SEED)
	v: License_Verdict
	// Another key pair's signature under a trusted key ID.
	v, _ = license_check(&keys, "", lt_block(t, LT_OTHER))
	testing.expectf(t, v == .Bad_Signature, "signed by another key: %v", v)
	// A key ID no build trusts.
	v, _ = license_check(&keys, "", lt_block(t, LT_SEED, id = "k2"))
	testing.expectf(t, v == .Unknown_Key, "an unknown key ID: %v", v)
	none := license_keys_parse("none\n")
	v, _ = license_check(&none, "", b)
	testing.expectf(t, v == .Unknown_Key, "no trusted key at all: %v", v)
	// One change in each signed field.
	edits := [][2]string {
		{"name Jane Example", "name Jane Exampla"},
		{"order txn_01hv8example", "order txn_01hv8examplf"},
		{"issued 2026-12-20", "issued 2026-12-21"},
		{"updates-until 2029-12-20", "updates-until 2099-12-20"},
	}
	for e in edits {
		r, _ := strings.replace(b, e[0], e[1], 1, context.temp_allocator)
		v, _ = license_check(&keys, "", r)
		testing.expectf(t, v == .Bad_Signature, "%q -> %q: want Bad_Signature, got %v", e[0], e[1], v)
	}
	// Rotation: the same block under k1 verifies when k1 is one of two keys.
	other := LT_OTHER
	op, _ := release_public_key(other[:])
	mine := LT_SEED
	mp, _ := release_public_key(mine[:])
	two := license_keys_parse(fmt.tprintf("k1 %s\nk2 %s\n", release_hex_encode(mp[:]), release_hex_encode(op[:])))
	v, _ = license_check(&two, "", b)
	testing.expectf(t, two.n == 2 && v == .Ok, "k1 of two trusted keys: %v", v)
	v, _ = license_check(&two, "", lt_block(t, LT_OTHER, id = "k2"))
	testing.expectf(t, v == .Ok, "k2 of two trusted keys: %v", v)
	// Revoked: by order, by key ID. Not by a near miss, and never for a forgery.
	v, _ = license_check(&keys, "# refunds\norder txn_01hv8example\n", b)
	testing.expectf(t, v == .Revoked, "revoked by order: %v", v)
	v, _ = license_check(&keys, "key k1\n", b)
	testing.expectf(t, v == .Revoked, "revoked by key ID: %v", v)
	v, _ = license_check(&keys, "order txn_01hv8exampl\norder txn_01hv8example2\nkey k\nnonsense line\n", b)
	testing.expectf(t, v == .Ok, "near misses and an unknown line revoke nothing: %v", v)
	v, _ = license_check(&keys, "order txn_01hv8example\n", lt_block(t, LT_OTHER))
	testing.expectf(t, v == .Bad_Signature, "a forgery of a revoked order is a bad signature, not Revoked: %v", v)
}

@(test)
license_keys_file :: proc(t: ^testing.T) {
	mine := LT_SEED
	mp, _ := release_public_key(mine[:])
	hex := release_hex_encode(mp[:])
	ks := license_keys_parse("none\n")
	testing.expect(t, ks.n == 0, "none: no keys")
	ks = license_keys_parse(fmt.tprintf("# the owner's key\r\n\r\nk1 %s\r\n", hex))
	testing.expect(t, ks.n == 1, "comments, blank lines and CRLF")
	ks = license_keys_parse(fmt.tprintf("k1 %s\nk2 nothex\n", hex))
	testing.expect(t, ks.n == 0, "one bad line: no keys at all (fail closed)")
	ks = license_keys_parse(fmt.tprintf("k1 %s\nk1 %s\n", hex, hex))
	testing.expect(t, ks.n == 0, "the same ID twice: no keys")
	ks = license_keys_parse(hex)
	testing.expect(t, ks.n == 0, "a bare key with no ID: no keys")
}

@(test)
license_revoked_list_lint :: proc(t: ^testing.T) {
	testing.expect(t, license_revoked_lint("") == 0, "empty")
	testing.expect(t, license_revoked_lint("# refunds\r\n\r\norder txn_01abc\r\nkey k1\n") == 0, "comments, blanks, CRLF, order and key lines")
	Bad :: struct {
		text: string,
		line: int,
	}
	bads := []Bad {
		{"order txn_1\norders txn_2\n", 2},
		{"order  txn_1\n", 1}, // two spaces
		{"order txn_1 # refund\n", 1}, // trailing text
		{"Order txn_1\n", 1},
		{"key K1\n", 1}, // key IDs are lower case
		{"txn_1\n", 1}, // no kind
		{"order\n", 1},
		{"order txn 1\n", 1},
		{" order txn_1\n", 1}, // indented
		{"order txn_1 \n", 1}, // a trailing space
	}
	for b in bads {
		got := license_revoked_lint(b.text)
		testing.expectf(t, got == b.line, "%q: want line %d, got %d", b.text, b.line, got)
	}
}

@(test)
license_dates :: proc(t: ^testing.T) {
	testing.expect(t, license_day_number({1970, 1, 1}) == 0 && license_day_number({2000, 3, 1}) == 11017, "day numbers")
	testing.expect(t, license_day_number({2026, 12, 27}) - license_day_number({2026, 12, 13}) == 14, "14 days")
	testing.expect(t, license_day_number({2028, 3, 1}) - license_day_number({2028, 2, 28}) == 2, "a leap day counts")
	testing.expect(t, license_until_for({2026, 12, 20}, 3) == {2029, 12, 20}, "3 years")
	testing.expect(t, license_until_for({2028, 2, 29}, 3) == {2031, 2, 28}, "Feb 29 -> Feb 28")
	testing.expect(t, license_until_for({2028, 2, 29}, 4) == {2032, 2, 29}, "Feb 29 -> Feb 29 in a leap year")
	_, ok := license_date_parse("2100-02-29")
	testing.expect(t, !ok, "2100 is not a leap year")
	_, ok = license_date_parse("2000-02-29")
	testing.expect(t, ok, "2000 is")
	buf: [10]u8
	testing.expect(t, license_date_text({2029, 1, 5}, buf[:]) == "2029-01-05", "the text")
}

@(test)
license_update_rule :: proc(t: ^testing.T) {
	until := [3]int{2029, 12, 20}
	testing.expect(t, license_covers(until, {2029, 12, 20}), "a build released ON the last day: covered")
	testing.expect(t, license_covers(until, {2027, 6, 1}), "a build inside the window: covered")
	testing.expect(t, !license_covers(until, {2029, 12, 21}), "a build the day after: not covered")
	testing.expect(t, !license_covers(until, {2030, 1, 1}), "a build a year later: not covered")
	testing.expect(t, !license_renew_due(5, 5) && license_renew_due(5, 6) && license_renew_due(0, 6) && !license_renew_due(0, 0), "the renewal reminder: once a day, no quiet days")
}

@(test)
license_reminder_rule :: proc(t: ^testing.T) {
	first := license_day_number({2026, 12, 13})
	d :: proc(n: int) -> int {return license_day_number({2026, 12, 13}) + n}
	testing.expect(t, !license_reminder_due(false, first, 0, d(13)), "day 13: quiet")
	testing.expect(t, license_reminder_due(false, first, 0, d(14)), "day 14: due")
	testing.expect(t, !license_reminder_due(false, first, d(14), d(14)), "shown today: not again")
	testing.expect(t, license_reminder_due(false, first, d(14), d(15)), "the next day: due")
	testing.expect(t, !license_reminder_due(true, first, 0, d(400)), "licensed: never")
	testing.expect(t, !license_reminder_due(false, 0, 0, d(400)), "no first run: never")
	testing.expect(t, license_reminder_due(false, first, d(90), d(30)), "last shown in the future (the clock went back): due once, not silenced")
	testing.expect(t, !license_reminder_due(false, d(30), 0, d(20)), "first run in the future: quiet")
	testing.expect(t, license_first_run_fix(0, d(5)) == d(5), "no first run: today")
	testing.expect(t, license_first_run_fix(d(30), d(5)) == d(30), "a first run in the future is kept (not due), never rewritten")
	testing.expect(t, !license_reminder_due(false, d(30), 0, d(40)), "and it is not due until 14 days after it")
	testing.expect(t, license_first_run_fix(d(1), d(5)) == d(1), "a first run in the past stays")
}

// --- the format can grow ---------------

// A key made by the code BEFORE the amendment (main at v0.142.1), with LT_SEED.
// Ed25519 is deterministic, so this proves the signed message of a key with no
// new line is still the same six lines, byte for byte. Never regenerate it.
// A plain string with \n, not a raw one: a CRLF checkout must not change it.
@(private = "file")
LT_OLD_BLOCK :: "----- BEGIN NEWTPAD LICENSE -----\n" +
	"newtpad-license 1\n" +
	"key k1\n" +
	"name Jane Example\n" +
	"order txn_01hv8example\n" +
	"issued 2026-12-20\n" +
	"updates-until 2029-12-20\n" +
	"ed25519\n" +
	"831d9bb9406750c9c9ee60fb75979a714525db0407a12a8c4529244bb164d74b\n" +
	"58270d3522ca6e4e72e30804e6da938bf57fec64ca20bcb1bae2efb43a969302\n" +
	"----- END NEWTPAD LICENSE -----\n"

// A block whose signature covers `body` exactly as written: the test's own
// signer, independent of license_sign and License.signed.
@(private = "file")
lt_sign_raw :: proc(seed: [32]u8, body: string) -> string {
	s := seed
	priv: ed25519.Private_Key
	ed25519.private_key_set_bytes(&priv, s[:])
	sig: [64]u8
	ed25519.sign(&priv, transmute([]u8)body, sig[:])
	hex := release_hex_encode(sig[:])
	return strings.concatenate({LICENSE_BEGIN, "\n", body, "ed25519\n", hex[:64], "\n", hex[64:], "\n", LICENSE_END, "\n"}, context.temp_allocator)
}

@(private = "file")
LT_BODY :: "newtpad-license 1\nkey k1\nname Jane Example\norder txn_01hv8example\nissued 2026-12-20\nupdates-until 2029-12-20\n"

@(private = "file")
lt_same_fields :: proc(a, b: ^License) -> bool {
	return license_key_id(a) == license_key_id(b) && license_name(a) == license_name(b) && license_order(a) == license_order(b) && license_org(a) == license_org(b) && a.seats == b.seats && a.issued == b.issued && a.until == b.until && a.critical == b.critical
}

@(test)
license_old_format_unchanged :: proc(t: ^testing.T) {
	keys := lt_keys("k1", LT_SEED)
	v, l := license_check(&keys, "", LT_OLD_BLOCK)
	testing.expectf(t, v == .Ok, "a pre-amendment key still checks: %v", v)
	testing.expect(t, license_block(&l) == LT_OLD_BLOCK, "and is written back byte for byte")
	testing.expect(t, lt_block(t, LT_SEED) == LT_OLD_BLOCK, "the signer, with no org and no seats, makes the same block as before")
	testing.expect(t, license_org(&l) == "" && l.seats == 0 && license_seats(&l) == 1 && !l.critical, "no org, one seat, nothing critical")
	testing.expect(t, lt_sign_raw(LT_SEED, LT_BODY) == LT_OLD_BLOCK, "the test's own signer agrees")
}

@(test)
license_format_grows :: proc(t: ^testing.T) {
	keys := lt_keys("k1", LT_SEED)
	_, base_l := license_check(&keys, "", LT_OLD_BLOCK)
	swap :: proc(s, from, to: string) -> string {
		r, _ := strings.replace(s, from, to, 1, context.temp_allocator)
		return r
	}
	// (a) An unknown signed line, anywhere between the format line and ed25519:
	// Ok, and the same fields as without it.
	places := []string {
		swap(LT_BODY, "order txn_01hv8example\n", "order txn_01hv8example\ncolor blue\n"), // the old "an extra line" case
		swap(LT_BODY, "key k1\n", "region eu-west\nkey k1\n"), // before every known field
		swap(LT_BODY, "name Jane Example\n", "name Jane Example\nseat-kind floating\n"),
		strings.concatenate({LT_BODY, "future-field 2031 a value with spaces\n"}, context.temp_allocator),
		strings.concatenate({LT_BODY, "x 1\nx 2\nx 1\n"}, context.temp_allocator), // an unknown name twice: ignored too
	}
	for body in places {
		blk := lt_sign_raw(LT_SEED, body)
		v, l := license_check(&keys, "", blk)
		testing.expectf(t, v == .Ok && lt_same_fields(&l, &base_l), "an unknown signed line is ignored: %v\n%s", v, body)
		testing.expectf(t, license_block(&l) == blk, "and written back with it, byte for byte:\n%s", license_block(&l))
	}
	// Mail damage to an unknown line is taken out like the rest: CRLF, quotes,
	// a run of blanks, a no-break space.
	ub := lt_sign_raw(LT_SEED, strings.concatenate({LT_BODY, "note two words\n"}, context.temp_allocator))
	mailed, _ := strings.replace_all(swap(ub, "note two words", "note  two\u00a0words  "), "\n", "\r\n> ", context.temp_allocator)
	v, l := license_check(&keys, "", mailed)
	testing.expectf(t, v == .Ok && license_block(&l) == ub, "an unknown line through a mail client: %v", v)

	// (b) Every byte of an unknown line is signed: added, removed or changed
	// after signing, it is a bad signature.
	signed_unknown := lt_sign_raw(LT_SEED, strings.concatenate({LT_BODY, "color blue\n"}, context.temp_allocator))
	tampers := []string {
		swap(LT_OLD_BLOCK, "order txn_01hv8example\n", "order txn_01hv8example\ncolor blue\n"),
		swap(LT_OLD_BLOCK, "updates-until 2029-12-20\n", "updates-until 2029-12-20\ncolor blue\n"),
		swap(signed_unknown, "color blue\n", ""),
		swap(signed_unknown, "color blue", "color bluf"),
		swap(signed_unknown, "color blue", "colour blue"),
		swap(signed_unknown, "color blue", "!color blue"),
	}
	for tb in tampers {
		v, _ = license_check(&keys, "", tb)
		testing.expectf(t, v == .Bad_Signature, "an unknown line changed after signing: want Bad_Signature, got %v\n%s", v, tb)
	}

	// (c) A critical field this version does not know: refused, after the
	// signature (a forgery is a bad signature, a revoked key is Revoked).
	crit := lt_sign_raw(LT_SEED, strings.concatenate({LT_BODY, "!future 1\n"}, context.temp_allocator))
	v, _ = license_check(&keys, "", crit)
	testing.expectf(t, v == .Needs_Newer_Version, "a signed !future line: %v", v)
	v, _ = license_check(&keys, "", lt_sign_raw(LT_SEED, swap(LT_BODY, "key k1\n", "key k1\n!seats 5\n")))
	testing.expectf(t, v == .Needs_Newer_Version, "a ! before a known field's name is critical too: %v", v)
	v, _ = license_check(&keys, "", swap(LT_OLD_BLOCK, "updates-until 2029-12-20\n", "updates-until 2029-12-20\n!future 1\n"))
	testing.expectf(t, v == .Bad_Signature, "an unsigned !future line: %v", v)
	v, _ = license_check(&keys, "", lt_sign_raw(LT_OTHER, strings.concatenate({LT_BODY, "!future 1\n"}, context.temp_allocator)))
	testing.expectf(t, v == .Bad_Signature, "a !future line signed by another key: %v", v)
	v, _ = license_check(&keys, "order txn_01hv8example\n", crit)
	testing.expectf(t, v == .Revoked, "a revoked key with a !future line: %v", v)

	// (i) Revocation by order and by key ID with unknown lines in the key.
	v, _ = license_check(&keys, "order txn_01hv8example\n", signed_unknown)
	testing.expectf(t, v == .Revoked, "revoked by order, with an unknown line: %v", v)
	v, _ = license_check(&keys, "key k1\n", signed_unknown)
	testing.expectf(t, v == .Revoked, "revoked by key ID, with an unknown line: %v", v)
	v, _ = license_check(&keys, "color blue\norder blue\n", signed_unknown)
	testing.expectf(t, v == .Ok, "an unknown line's value revokes nothing: %v", v)
}

@(test)
license_org_and_seats :: proc(t: ^testing.T) {
	keys := lt_keys("k1", LT_SEED)
	s := LT_SEED
	l, ok := license_sign(s[:], "k1", "Dana Smith", "txn_02org", {2026, 12, 19}, {2029, 12, 19}, org = "Acme  Corp", seats = 25)
	testing.expect(t, ok, "license_sign with org and seats")
	blk := license_block(&l)
	testing.expectf(t, strings.contains(blk, "\nname Dana Smith\norg Acme Corp\nseats 25\norder txn_02org\n"), "org and seats in their one place, org folded:\n%s", blk)
	v, back := license_check(&keys, "", blk)
	testing.expectf(t, v == .Ok && license_org(&back) == "Acme Corp" && back.seats == 25 && license_seats(&back) == 25, "they parse: %v %q %d", v, license_org(&back), back.seats)
	ob: [LICENSE_NAME_MAX]u8
	bidi, _ := license_sign(s[:], "k1", "Dana", "txn_02org", {2026, 12, 19}, {2029, 12, 19}, org = "Acme\u202eproC")
	testing.expect(t, license_org_display(&bidi, ob[:]) == "AcmeproC", "the org is shown without bidi characters")
	// Only an org, only seats, the top seat count.
	l, ok = license_sign(s[:], "k1", "Dana", "txn_x", {2026, 12, 19}, {2029, 12, 19}, org = "Acme")
	v, back = license_check(&keys, "", license_block(&l))
	testing.expect(t, ok && v == .Ok && license_org(&back) == "Acme" && license_seats(&back) == 1, "only an org")
	l, ok = license_sign(s[:], "k1", "Dana", "txn_x", {2026, 12, 19}, {2029, 12, 19}, seats = LICENSE_SEATS_MAX)
	v, back = license_check(&keys, "", license_block(&l))
	testing.expect(t, ok && v == .Ok && back.seats == 1_000_000 && license_org(&back) == "", "only seats, 1000000")
	// The signer refuses what the parser would refuse.
	_, ok = license_sign(s[:], "k1", "Dana", "txn_x", {2026, 12, 19}, {2029, 12, 19}, seats = LICENSE_SEATS_MAX + 1)
	testing.expect(t, !ok, "the signer: 1000001 seats")
	_, ok = license_sign(s[:], "k1", "Dana", "txn_x", {2026, 12, 19}, {2029, 12, 19}, seats = -3)
	testing.expect(t, !ok, "the signer: -3 seats")
	_, ok = license_sign(s[:], "k1", "Dana\nseats 9", "txn_x", {2026, 12, 19}, {2029, 12, 19})
	testing.expect(t, !ok, "the signer: a line break in the name never becomes a line")
	_, ok = license_sign(s[:], "k1", "Dana", "txn_x", {2026, 12, 19}, {2029, 12, 19}, org = "Acme\n!x 1")
	testing.expect(t, !ok, "the signer: a line break in the org never becomes a line")

	// Each malformed or misplaced known field refuses the key, signed or not.
	ORG_BODY :: "newtpad-license 1\nkey k1\nname Dana Smith\norg Acme Corp\nseats 25\norder txn_02org\nissued 2026-12-19\nupdates-until 2029-12-19\n"
	v, _ = license_check(&keys, "", lt_sign_raw(LT_SEED, ORG_BODY))
	testing.expectf(t, v == .Ok, "the raw-signed org body checks: %v", v)
	bads := [][2]string {
		{"seats 25", "seats 0"},
		{"seats 25", "seats -1"},
		{"seats 25", "seats +1"},
		{"seats 25", "seats 025"},
		{"seats 25", "seats 1x"},
		{"seats 25", "seats 2 5"},
		{"seats 25", "seats 1000001"},
		{"seats 25", "seats 99999999999999999999"},
		{"seats 25", "seats"},
		{"org Acme Corp", "org "},
		{"org Acme Corp", "org Acme\x01Corp"},
		{"org Acme Corp", strings.concatenate({"org ", strings.repeat("o", LICENSE_NAME_MAX + 1, context.temp_allocator)}, context.temp_allocator)},
		// (e) A known field twice, and known fields out of order.
		{"seats 25\n", "seats 25\nseats 25\n"},
		{"org Acme Corp\n", "org Acme Corp\norg Acme Corp\n"},
		{"name Dana Smith\n", "name Dana Smith\nname Dana Smith\n"},
		{"key k1\n", "key k1\nkey k1\n"},
		{"order txn_02org\n", "order txn_02org\norder txn_02org\n"},
		{"org Acme Corp\nseats 25\n", "seats 25\norg Acme Corp\n"},
		{"name Dana Smith\norg Acme Corp\n", "org Acme Corp\nname Dana Smith\n"},
		{"seats 25\norder txn_02org\n", "order txn_02org\nseats 25\n"},
		{"seats 25\n", "seats 25\nnewtpad-license 1\n"},
		// Field names and line shapes.
		{"seats 25\n", "seats 25\nColor blue\n"},
		{"seats 25\n", "seats 25\nco_lor blue\n"},
		{"seats 25\n", "seats 25\n1color blue\n"},
		{"seats 25\n", "seats 25\n! blue\n"},
		{"seats 25\n", "seats 25\n!!x blue\n"},
		{"seats 25\n", "seats 25\ncolor\n"}, // no value
		{"seats 25\n", "seats 25\ncolor blue\x01\n"},
		{"seats 25\n", "seats 25\ncolor \xff\n"},
		{"seats 25\n", strings.concatenate({"seats 25\n", strings.repeat("a", LICENSE_FIELD_NAME_MAX + 1, context.temp_allocator), " 1\n"}, context.temp_allocator)},
	}
	for b in bads {
		body, _ := strings.replace(ORG_BODY, b[0], b[1], 1, context.temp_allocator)
		testing.expectf(t, body != ORG_BODY, "the swap applies: %q", b[0])
		v, _ = license_check(&keys, "", lt_sign_raw(LT_SEED, body))
		testing.expectf(t, v == .Not_License, "%q -> %q, signed: want Not_License, got %v", b[0], b[1], v)
	}
	v, _ = license_check(&keys, "", lt_sign_raw(LT_SEED, strings.concatenate({ORG_BODY, strings.repeat("a", LICENSE_FIELD_NAME_MAX, context.temp_allocator), " 1\n"}, context.temp_allocator)))
	testing.expectf(t, v == .Ok, "a 32-character field name: %v", v)
}

@(test)
license_later_format :: proc(t: ^testing.T) {
	keys := lt_keys("k1", LT_SEED)
	swap :: proc(s, from, to: string) -> string {
		r, _ := strings.replace(s, from, to, 1, context.temp_allocator)
		return r
	}
	for later in ([]string{"newtpad-license 2", "newtpad-license 10", "newtpad-license 999999999"}) {
		v, l := license_check(&keys, "", swap(LT_OLD_BLOCK, "newtpad-license 1", later))
		testing.expectf(t, v == .Needs_Newer_Version && license_key_id(&l) == "", "%q: want Needs_Newer_Version and no fields, got %v", later, v)
	}
	// Signed or not, it is never Ok.
	v, _ := license_check(&keys, "", lt_sign_raw(LT_SEED, swap(LT_BODY, "newtpad-license 1", "newtpad-license 2")))
	testing.expectf(t, v == .Needs_Newer_Version, "a signed format 2: %v", v)
	for not_format in ([]string{"newtpad-license x", "newtpad-license", "newtpad-license 01", "newtpad-license 0", "newtpad-license 2x", "newtpad-license -2", "newtpad-license 1000000000", "newtpad-licence 2", "newtpad-release 2"}) {
		v, _ = license_check(&keys, "", swap(LT_OLD_BLOCK, "newtpad-license 1", not_format))
		testing.expectf(t, v == .Not_License, "%q: want Not_License, got %v", not_format, v)
	}
}

@(test)
license_signer_text :: proc(t: ^testing.T) {
	// The red-team's examples, each accepted and displayed by the parser.
	refused := []string {
		"Jane\u00a0Example", "Jane\u2007Example", "Jane\u3000Example", "Jane\u200bExample", "Jane\u200dExample",
		"Jane\u2060Example", "Jane\u00adExample", "Jane\u2028Example", "Jane\u2029Example", "Jane\u202eelpmaxE",
		"Jane\u2066Example", "Jane\ufeffExample", "Jane\u115fExample", "\u1160", "\u3164", "\uffa0", "Jane\u034fExample",
		"\u2800", "Jane\U000e0041Example", "Jane\u061cExample", "Jane\u180eExample", "Jane\u205fExample", "Jane\u1680Example",
	}
	for s in refused {
		testing.expectf(t, license_signer_text_refused(s, true) != "" && license_signer_text_refused(s, false) != "", "the signer refuses %q", s)
	}
	for s in ([]string{"Jane (Acme)", "Jane Example (250 seats", "Jane)", "Jane 250 SEATS", "Seats", "Jane, Acme Corp (25 Seats"}) {
		testing.expectf(t, license_signer_text_refused(s, true) != "", "the signer refuses the name %q", s)
	}
	testing.expect(t, license_signer_text_refused("Acme (Europe) GmbH", false) == "", "an org may hold parentheses")
	for s in ([]string{"Jane Example", "José Müller Åström", "李小龍", "O'Brien-Smith, Jr.", "Dana Smith"}) {
		testing.expectf(t, license_signer_text_refused(s, true) == "", "the signer allows %q", s)
	}
	// The parser is unchanged: a key with such a name, signed, still checks.
	keys := lt_keys("k1", LT_SEED)
	v, _ := license_check(&keys, "", lt_block(t, LT_SEED, name = "Jane\u2800Example"))
	testing.expectf(t, v == .Ok, "the parser stays lenient: %v", v)
}

@(test)
license_red_team_gaps :: proc(t: ^testing.T) {
	keys := lt_keys("k1", LT_SEED)
	// Two blocks in one paste: the first wins, its fields unchanged.
	second := lt_block(t, LT_SEED, name = "Other Person", order = "txn_99other")
	v, l := license_check(&keys, "", strings.concatenate({LT_OLD_BLOCK, "\nand an older one:\n", second}, context.temp_allocator))
	testing.expectf(t, v == .Ok && license_name(&l) == "Jane Example" && license_order(&l) == "txn_01hv8example" && license_block(&l) == LT_OLD_BLOCK, "two blocks: the first, unchanged: %v %q", v, license_name(&l))
	// A no-break space between a field name and its value: refused (only an
	// ASCII space starts a value), whereas one inside the value is folded.
	r, _ := strings.replace(LT_OLD_BLOCK, "name Jane", "name\u00a0Jane", 1, context.temp_allocator)
	v, _ = license_check(&keys, "", r)
	testing.expectf(t, v == .Not_License, "a no-break space after the field name: %v", v)
	r, _ = strings.replace(LT_OLD_BLOCK, "name Jane Example", "name\u00a0Jane\u00a0Example", 1, context.temp_allocator)
	v, _ = license_check(&keys, "", r)
	testing.expectf(t, v == .Not_License, "no ASCII space at all in the name line: %v", v)
	// The version string that turns selling on.
	Vc :: struct {
		v:      string,
		before: bool,
	}
	for c in ([]Vc{{"0.142.2", true}, {"0.1.0", true}, {"1.0.0", false}, {"1.0.0-rc1", false}, {"10.0.0", false}, {"2.3.4", false}, {"", true}, {"x.1.0", true}, {".1.0", true}, {"00.5.0", true}}) {
		testing.expectf(t, license_version_before_sales(c.v) == c.before, "%q: before sales %v", c.v, c.before)
	}
}

@(test)
license_format_caps :: proc(t: ^testing.T) {
	keys := lt_keys("k1", LT_SEED)
	// (f) LICENSE_FIELD_LINES_MAX field lines, known and unknown together: 5
	// known + 19 unknown is the most; one more is refused, signed or not.
	body := func_lines(LT_BODY, LICENSE_FIELD_LINES_MAX - 5)
	v, _ := license_check(&keys, "", lt_sign_raw(LT_SEED, body))
	testing.expectf(t, v == .Ok, "%d field lines: %v", LICENSE_FIELD_LINES_MAX, v)
	body = func_lines(LT_BODY, LICENSE_FIELD_LINES_MAX - 4)
	v, _ = license_check(&keys, "", lt_sign_raw(LT_SEED, body))
	testing.expectf(t, v == .Not_License, "%d field lines: want Not_License, got %v", LICENSE_FIELD_LINES_MAX + 1, v)
	// The longest line, unknown: 76 bytes in, 77 out.
	at :: proc(n: int) -> string {return strings.concatenate({LT_BODY, "z ", strings.repeat("v", n - 2, context.temp_allocator), "\n"}, context.temp_allocator)}
	v, _ = license_check(&keys, "", lt_sign_raw(LT_SEED, at(LICENSE_LINE_MAX)))
	testing.expectf(t, v == .Ok, "a %d-byte unknown line: %v", LICENSE_LINE_MAX, v)
	v, _ = license_check(&keys, "", lt_sign_raw(LT_SEED, at(LICENSE_LINE_MAX + 1)))
	testing.expectf(t, v == .Not_License, "a %d-byte unknown line: %v", LICENSE_LINE_MAX + 1, v)
	// A paste padded with unknown lines to just under the 64 KB cap: refused at
	// the 25th field line, whatever follows.
	pad := strings.concatenate({LT_BODY, strings.repeat("pad x\n", (LICENSE_INPUT_MAX - 400) / 6, context.temp_allocator)}, context.temp_allocator)
	padded := lt_sign_raw(LT_SEED, pad)
	testing.expect(t, len(padded) <= LICENSE_INPUT_MAX, "the padded block is under the input cap")
	v, _ = license_check(&keys, "", padded)
	testing.expectf(t, v == .Not_License, "a block padded with unknown lines: %v", v)

	func_lines :: proc(body: string, n: int) -> string {
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, body)
		for i in 0 ..< n {fmt.sbprintf(&b, "extra-%d %d\n", i, i)}
		return strings.to_string(b)
	}
}

@(test)
license_renewal_from_the_later_day :: proc(t: ^testing.T) {
	OLD :: [3]int{2029, 12, 20}
	testing.expect_value(t, license_renew_until({2029, 11, 1}, OLD, 3), [3]int{2032, 12, 20}) // early
	testing.expect_value(t, license_renew_until({2029, 12, 19}, OLD, 3), [3]int{2032, 12, 20}) // the day before
	testing.expect_value(t, license_renew_until({2029, 12, 20}, OLD, 3), [3]int{2032, 12, 20}) // the last day
	testing.expect_value(t, license_renew_until({2029, 12, 21}, OLD, 3), [3]int{2032, 12, 21}) // the day after
	testing.expect_value(t, license_renew_until({2031, 1, 5}, OLD, 1), [3]int{2032, 1, 5}) // late, one year
	testing.expect_value(t, license_renew_until({2027, 6, 1}, {2028, 2, 29}, 3), [3]int{2031, 2, 28}) // a leap day
}

@(test)
license_years_from_the_dates :: proc(t: ^testing.T) {
	for y in 1 ..= 10 {
		for d in ([][3]int{{2026, 12, 20}, {2027, 1, 1}, {2028, 2, 29}, {2030, 12, 31}}) {
			testing.expect_value(t, license_years(d, license_until_for(d, y)), y)
		}
	}
	testing.expect_value(t, license_years({2026, 12, 20}, {2027, 6, 30}), 0)
	testing.expect_value(t, license_years({2026, 12, 20}, {2026, 12, 20}), 0)
	testing.expect_value(t, license_years({2026, 12, 20}, {2025, 12, 20}), 0)
	testing.expect_value(t, license_years({2026, 12, 20}, {2027, 12, 19}), 0)
}
