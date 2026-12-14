package base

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

@(test)
license_round_trip :: proc(t: ^testing.T) {
	keys := lt_keys("k1", LT_SEED)
	testing.expect(t, keys.n == 1, "one trusted key")
	b := lt_block(t, LT_SEED)
	testing.expect(t, strings.has_prefix(b, "----- BEGIN NEWTPAD LICENSE -----\nnewtpad-license 1\nkey k1\nname Jane Example\norder txn_01hv8example\nissued 2026-12-20\nupdates-until 2029-12-20\ned25519 "), "the block's format")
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
	// The 128-character signature wrapped at 76 columns, and blank lines.
	i := strings.index(b, "ed25519 ") + len("ed25519 ")
	wrapped := strings.concatenate({b[:i + 60], "\n\n", b[i + 60:i + 100], "\n", b[i + 100:]}, context.temp_allocator)
	v, _ = license_check(&keys, "", wrapped)
	testing.expectf(t, v == .Ok, "a wrapped signature: %v", v)
	// The whole email around it.
	mail := strings.concatenate({"Hello Jane,\n\nThank you. Your key:\n\n", b, "\nKind regards,\nWyatt\n"}, context.temp_allocator)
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
	bad(t, &keys, swap(b, "newtpad-license 1", "newtpad-license 2"), "format 2")
	bad(t, &keys, swap(b, "newtpad-license 1", "newtpad-release 1"), "a release tag")
	bad(t, &keys, swap(b, "key k1", "key K1"), "key ID upper case")
	bad(t, &keys, swap(b, "key k1", "key k1234567890123456"), "key ID too long")
	bad(t, &keys, swap(b, "order txn_01hv8example", "order txn 01"), "order with a space")
	bad(t, &keys, swap(b, "order txn_01hv8example", strings.concatenate({"order ", strings.repeat("x", 65, context.temp_allocator)}, context.temp_allocator)), "order too long")
	bad(t, &keys, swap(b, "name Jane Example", "name "), "empty name")
	bad(t, &keys, swap(b, "name Jane Example", strings.concatenate({"name ", strings.repeat("n", 101, context.temp_allocator)}, context.temp_allocator)), "name too long")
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
	i := strings.index(b, "ed25519 ") + len("ed25519 ")
	bad(t, &keys, strings.concatenate({b[:i + 127], b[i + 128:]}, context.temp_allocator), "a signature one character short")
	bad(t, &keys, strings.concatenate({b[:i + 128], "0", b[i + 128:]}, context.temp_allocator), "a signature one character long")
	upper := strings.concatenate({b[:i], strings.to_upper(b[i:i + 128], context.temp_allocator), b[i + 128:]}, context.temp_allocator)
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
	testing.expect(t, license_update_allows(false, {}, {2040, 1, 1}), "evaluation: every update")
	testing.expect(t, license_update_allows(true, until, {2029, 12, 20}), "a release ON the last day")
	testing.expect(t, license_update_allows(true, until, {2027, 6, 1}), "a release inside the window")
	testing.expect(t, !license_update_allows(true, until, {2029, 12, 21}), "a release the day after: refused")
	testing.expect(t, !license_update_allows(true, until, {2030, 1, 1}), "a release a year later: refused")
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
	testing.expect(t, license_first_run_fix(d(30), d(5)) == d(5), "a first run in the future: today")
	testing.expect(t, license_first_run_fix(d(1), d(5)) == d(1), "a first run in the past stays")
}
