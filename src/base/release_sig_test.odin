#+build-project-name !product
package base

import "core:strings"
import "core:testing"

// A FIXED TEST SEED. Never a release key: the product's key is in
// src/program/release_pubkey.txt and its private half is not in the repo.
@(private = "file")
TEST_SEED := [32]u8{1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32}
@(private = "file")
OTHER_SEED := [32]u8{9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9}

@(private = "file")
fake_exe :: proc() -> []u8 {
	b := make([]u8, 3000, context.temp_allocator)
	b[0], b[1] = 'M', 'Z'
	for i in 2 ..< len(b) {b[i] = u8(i * 7)}
	return b
}

@(private = "file")
signed_for :: proc(t: ^testing.T, seed: [32]u8, version: [3]int, exe: []u8) -> string {
	s := seed
	f, ok := release_sign(s[:], version, {2026, 12, 13}, exe)
	testing.expect(t, ok, "release_sign")
	return f
}

@(private = "file")
SPARE_SEED := [32]u8{5, 4, 5, 4, 5, 4, 5, 4, 5, 4, 5, 4, 5, 4, 5, 4, 5, 4, 5, 4, 5, 4, 5, 4, 5, 4, 5, 4, 5, 4, 5, 4}

@(private = "file")
pub_of :: proc(seed: [32]u8) -> [32]u8 {
	s := seed
	k, _ := release_public_key(s[:])
	return k
}

// The list of a build that trusts one key.
@(private = "file")
key_of :: proc(seed: [32]u8) -> Release_Keys {
	return {keys = {0 = pub_of(seed)}, n = 1}
}

// release_pubkey.txt's text for these keys, as the tool writes it.
@(private = "file")
pubkey_text :: proc(seeds: ..[32]u8) -> string {
	b := strings.builder_make(context.temp_allocator)
	for s in seeds {
		k := pub_of(s)
		strings.write_string(&b, release_hex_encode(k[:]))
		strings.write_byte(&b, '\n')
	}
	return strings.to_string(b)
}

@(test)
release_sig_round_trip :: proc(t: ^testing.T) {
	exe := fake_exe()
	f := signed_for(t, TEST_SEED, {0, 138, 0}, exe)
	v, m := release_check(key_of(TEST_SEED), true, transmute([]u8)f, exe, {0, 138, 0}, {0, 137, 0})
	testing.expectf(t, v == .Ok, "a good release verifies: %v", v)
	testing.expect(t, m.version == {0, 138, 0} && m.date == {2026, 12, 13} && m.size == len(exe), "the manifest fields")
	testing.expect(t, strings.has_prefix(f, "newtpad-release 1\nversion 0.138.0\ndate 2026-12-13\nsize 3000\nsha256 "), "the format")
	// The key text the product compiles in.
	k := pub_of(TEST_SEED)
	pk, pok := release_pubkeys_parse(strings.concatenate({release_hex_encode(k[:]), "\r\n"}, context.temp_allocator))
	testing.expect(t, pok && pk == key_of(TEST_SEED), "the public key file round-trips, whitespace ignored")
}

@(test)
release_sig_refusals :: proc(t: ^testing.T) {
	exe := fake_exe()
	f := signed_for(t, TEST_SEED, {0, 138, 0}, exe)
	key := key_of(TEST_SEED)
	fb := transmute([]u8)f

	v: Release_Verdict
	v, _ = release_check(key, false, fb, exe, {0, 138, 0}, {0, 137, 0})
	testing.expectf(t, v == .No_Key, "no compiled-in key refuses everything: %v", v)
	_, nk := release_pubkeys_parse("none\n")
	testing.expect(t, !nk, "\"none\" is no key")
	_, uk := release_pubkeys_parse(strings.to_upper(pubkey_text(TEST_SEED), context.temp_allocator))
	testing.expect(t, !uk, "an upper-case key is not a key")

	v, _ = release_check(key_of(OTHER_SEED), true, fb, exe, {0, 138, 0}, {0, 137, 0})
	testing.expectf(t, v == .Bad_Signature, "another key's signature: %v", v)

	v, _ = release_check(key, true, fb, exe, {0, 139, 0}, {0, 137, 0})
	testing.expectf(t, v == .Wrong_Version, "the API announced 0.139.0 but the file signs 0.138.0: %v", v)

	v, _ = release_check(key, true, fb, exe, {0, 138, 0}, {0, 138, 0})
	testing.expectf(t, v == .Not_Newer, "the same version is not an update: %v", v)
	v, _ = release_check(key, true, fb, exe, {0, 138, 0}, {0, 139, 0})
	testing.expectf(t, v == .Not_Newer, "an older version is not an update (downgrade): %v", v)

	bigger := make([]u8, len(exe) + 1, context.temp_allocator)
	copy(bigger, exe)
	v, _ = release_check(key, true, fb, bigger, {0, 138, 0}, {0, 137, 0})
	testing.expectf(t, v == .Bad_Size, "one byte more: %v", v)

	flipped := make([]u8, len(exe), context.temp_allocator)
	copy(flipped, exe)
	flipped[1500] ~= 1
	v, _ = release_check(key, true, fb, flipped, {0, 138, 0}, {0, 137, 0})
	testing.expectf(t, v == .Bad_Hash, "one bit of the exe: %v", v)

	notexe := make([]u8, len(exe), context.temp_allocator)
	copy(notexe, exe)
	notexe[0] = 'X'
	nf := signed_for(t, TEST_SEED, {0, 138, 0}, notexe)
	v, _ = release_check(key, true, transmute([]u8)nf, notexe, {0, 138, 0}, {0, 137, 0})
	testing.expectf(t, v == .Not_Exe, "signed, but not a PE: %v", v)
}

@(test)
release_sig_tampered_file :: proc(t: ^testing.T) {
	exe := fake_exe()
	f := signed_for(t, TEST_SEED, {0, 138, 0}, exe)
	key := key_of(TEST_SEED)
	check :: proc(t: ^testing.T, key: Release_Keys, file: string, exe: []u8, want: Release_Verdict, why: string) {
		v, _ := release_check(key, true, transmute([]u8)file, exe, {0, 138, 0}, {0, 137, 0})
		testing.expectf(t, v == want, "%s: got %v, want %v", why, v, want)
	}
	rep :: proc(s, a, b: string) -> string {
		out, _ := strings.replace(s, a, b, 1, context.temp_allocator)
		return out
	}
	// Changing a signed field breaks the signature.
	check(t, key, rep(f, "version 0.138.0", "version 0.139.0"), exe, .Bad_Signature, "version edited")
	check(t, key, rep(f, "date 2026-12-13", "date 2026-12-14"), exe, .Bad_Signature, "date edited")
	check(t, key, rep(f, "size 3000", "size 3001"), exe, .Bad_Signature, "size edited")
	sha_at := strings.index(f, "sha256 ") + 7
	c := f[sha_at]
	other := "1" if c != '1' else "2"
	check(t, key, strings.concatenate({f[:sha_at], other, f[sha_at + 1:]}, context.temp_allocator), exe, .Bad_Signature, "hash edited")
	sig_at := strings.index(f, "ed25519 ") + 8
	c = f[sig_at + 10]
	other = "1" if c != '1' else "2"
	check(t, key, strings.concatenate({f[:sig_at + 10], other, f[sig_at + 11:]}, context.temp_allocator), exe, .Bad_Signature, "signature edited")
	// Every way the shape can be wrong is a format refusal.
	check(t, key, rep(f, "\n", "\r\n"), exe, .Bad_Format, "CRLF")
	check(t, key, strings.concatenate({f, "extra 1\n"}, context.temp_allocator), exe, .Bad_Format, "a seventh line")
	check(t, key, strings.concatenate({f, "x"}, context.temp_allocator), exe, .Bad_Format, "a trailing byte")
	check(t, key, f[:len(f) - 1], exe, .Bad_Format, "no final LF")
	check(t, key, rep(f, "date 2026-12-13\n", ""), exe, .Bad_Format, "a missing line")
	check(t, key, rep(f, "newtpad-release 1", "newtpad-release 2"), exe, .Bad_Format, "another format")
	check(t, key, rep(f, "version 0.138.0", "version v0.138.0"), exe, .Bad_Format, "a v prefix")
	check(t, key, rep(f, "size 3000", "size 03000"), exe, .Bad_Format, "a leading zero in size")
	check(t, key, rep(f, "version ", "version  "), exe, .Bad_Format, "two spaces")
	check(t, key, strings.concatenate({f[:sig_at], strings.to_upper(f[sig_at:], context.temp_allocator)}, context.temp_allocator), exe, .Bad_Format, "upper-case hex")
	check(t, key, "", exe, .Bad_Format, "empty")
	big := strings.repeat("a", RELEASE_SIG_MAX + 1, context.temp_allocator)
	check(t, key, big, exe, .Bad_Format, "too long")
}

// Two trusted keys: a release signed by either one is good, by a third is not, and
// every other rule holds for the spare as it does for the first key.
@(test)
release_two_keys :: proc(t: ^testing.T) {
	exe := fake_exe()
	both, ok := release_pubkeys_parse(pubkey_text(TEST_SEED, SPARE_SEED))
	testing.expect(t, ok && both.n == 2, "a file with two keys parses")
	testing.expect(t, both.keys[0] == pub_of(TEST_SEED) && both.keys[1] == pub_of(SPARE_SEED), "in the order of the file")
	try :: proc(ks: Release_Keys, ok: bool, f: string, exe: []u8, announced := [3]int{0, 138, 0}, running := [3]int{0, 137, 0}) -> Release_Verdict {
		v, _ := release_check(ks, ok, transmute([]u8)f, exe, announced, running)
		return v
	}
	first := signed_for(t, TEST_SEED, {0, 138, 0}, exe)
	spare := signed_for(t, SPARE_SEED, {0, 138, 0}, exe)
	third := signed_for(t, OTHER_SEED, {0, 138, 0}, exe)
	testing.expect_value(t, try(both, ok, first, exe), Release_Verdict.Ok)
	testing.expect_value(t, try(both, ok, spare, exe), Release_Verdict.Ok)
	testing.expect_value(t, try(both, ok, third, exe), Release_Verdict.Bad_Signature)
	// A build that knows only one of them.
	testing.expect_value(t, try(key_of(TEST_SEED), true, spare, exe), Release_Verdict.Bad_Signature)
	testing.expect_value(t, try(key_of(SPARE_SEED), true, first, exe), Release_Verdict.Bad_Signature)
	testing.expect_value(t, try(both, false, first, exe), Release_Verdict.No_Key)

	// The spare's file, changed: each signed field, the signature, the exe.
	rep :: proc(s, a, b: string) -> string {
		out, _ := strings.replace(s, a, b, 1, context.temp_allocator)
		return out
	}
	testing.expect_value(t, try(both, ok, rep(spare, "version 0.138.0", "version 0.139.0"), exe, {0, 139, 0}), Release_Verdict.Bad_Signature)
	testing.expect_value(t, try(both, ok, rep(spare, "date 2026-12-13", "date 2026-12-14"), exe), Release_Verdict.Bad_Signature)
	testing.expect_value(t, try(both, ok, rep(spare, "size 3000", "size 3001"), exe), Release_Verdict.Bad_Signature)
	// The first key's signature under the spare's lines, and the other way round.
	at := strings.index(spare, "ed25519 ")
	later := signed_for(t, TEST_SEED, {0, 139, 0}, exe)
	testing.expect_value(t, try(both, ok, strings.concatenate({spare[:at], later[strings.index(later, "ed25519 "):]}, context.temp_allocator), exe), Release_Verdict.Bad_Signature)
	testing.expect_value(t, try(both, ok, spare, exe, {0, 139, 0}), Release_Verdict.Wrong_Version)
	testing.expect_value(t, try(both, ok, spare, exe, {0, 138, 0}, {0, 138, 0}), Release_Verdict.Not_Newer)
	flipped := make([]u8, len(exe), context.temp_allocator)
	copy(flipped, exe)
	flipped[1500] ~= 1
	testing.expect_value(t, try(both, ok, spare, flipped), Release_Verdict.Bad_Hash)

	// The file has the six lines that the copies from 0.138 on read, and says
	// nothing about which key signed it.
	testing.expect(t, spare[:at] == first[:at] && len(spare) == len(first) && strings.count(spare, "\n") == 6, "the .sig of the spare differs only in the signature")
}

// release_pubkey.txt: one or two keys, or nothing at all.
@(test)
release_pubkey_file :: proc(t: ^testing.T) {
	one, two := pubkey_text(TEST_SEED), pubkey_text(TEST_SEED, SPARE_SEED)
	n :: proc(text: string) -> int {
		ks, ok := release_pubkeys_parse(text)
		return ks.n if ok else -1
	}
	cat :: proc(parts: ..string) -> string {return strings.concatenate(parts, context.temp_allocator)}
	crlf, _ := strings.replace_all(two, "\n", "\r\n", context.temp_allocator)
	testing.expect_value(t, n(one), 1)
	testing.expect_value(t, n(two), 2)
	testing.expect_value(t, n(crlf), 2)
	testing.expect_value(t, n(two[:len(two) - 1]), 2)
	testing.expect_value(t, n(cat(one, "\n", pubkey_text(SPARE_SEED))), 2)
	// Damaged: no key at all, never "the part that could be read".
	testing.expect_value(t, n(cat(one, one)), -1)
	testing.expect_value(t, n(cat(two, pubkey_text(OTHER_SEED))), -1)
	testing.expect_value(t, n(cat(one, "none\n")), -1)
	testing.expect_value(t, n(cat(one, two[65:128])), -1)
	testing.expect_value(t, n(cat(one, "# the spare\n", pubkey_text(SPARE_SEED))), -1)
	testing.expect_value(t, n(cat(one[:64], " ", pubkey_text(SPARE_SEED))), -1)
	testing.expect_value(t, n(""), -1)
	testing.expect_value(t, n("none"), -1)
	ks, _ := release_pubkeys_parse(cat(one, one))
	testing.expect(t, ks == {}, "a damaged file leaves no key behind")
}

// The eight points of small order. With such a "key" anybody can make a signature that
// verifies, so it is no key: not in the list, and not in the check either.
@(private = "file")
SMALL_ORDER := [8]string {
	"0100000000000000000000000000000000000000000000000000000000000000",
	"ecffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f",
	"0000000000000000000000000000000000000000000000000000000000000000",
	"0000000000000000000000000000000000000000000000000000000000000080",
	"26e8958fc2b227b045c3f489f2ef98f0d5dfac05d3c63339b13802886d53fc05",
	"26e8958fc2b227b045c3f489f2ef98f0d5dfac05d3c63339b13802886d53fc85",
	"c7176a703d4dd84fba3c0b760d10670f2a2053fa2c39ccc64ec7fd7792ac037a",
	"c7176a703d4dd84fba3c0b760d10670f2a2053fa2c39ccc64ec7fd7792ac03fa",
}

@(test)
release_small_order_keys :: proc(t: ^testing.T) {
	exe := fake_exe()
	// The forgery that needs no private key: R is the neutral point and S is 0.
	head := release_signed_text({0, 138, 0}, {2026, 12, 13}, exe)
	forged := strings.concatenate({head, "ed25519 ", SMALL_ORDER[0], strings.repeat("0", 64, context.temp_allocator), "\n"}, context.temp_allocator)
	good := pubkey_text(TEST_SEED)
	for p in SMALL_ORDER {
		one := strings.concatenate({p, "\n"}, context.temp_allocator)
		_, ok := release_pubkeys_parse(one)
		testing.expectf(t, !ok, "%s alone is no key", p)
		_, ok = release_pubkeys_parse(strings.concatenate({good, one}, context.temp_allocator))
		testing.expectf(t, !ok, "%s is no spare", p)
		// Put past the list by hand: the check itself must hold too.
		ks: Release_Keys
		testing.expect(t, release_hex_decode(p, ks.keys[0][:]), "the point's text")
		ks.n = 1
		v, _ := release_check(ks, true, transmute([]u8)forged, exe, {0, 138, 0}, {0, 137, 0})
		testing.expectf(t, v == .Bad_Signature || v == .No_Key, "a signature made with no private key passes for %s: %v", p, v)
	}
	// A wrong digit makes about every second line no point at all: also no list.
	bad := 0
	for i in 0 ..< 32 {
		line := transmute([]u8)strings.clone(pubkey_text(SPARE_SEED), context.temp_allocator)
		line[i] = '0' if line[i] != '0' else '1'
		if ks, ok := release_pubkeys_parse(strings.concatenate({good, string(line)}, context.temp_allocator)); !ok {
			bad += 1
			testing.expect(t, ks == {}, "and nothing is left of it")
		}
	}
	testing.expectf(t, bad >= 8, "of 32 lines with one wrong digit only %d were refused", bad)
}

@(test)
release_version_rules :: proc(t: ^testing.T) {
	v, ok := release_version_parse("0.138.0")
	testing.expect(t, ok && v == {0, 138, 0}, "parses")
	for s in ([]string{"", "v0.1.0", "0.1", "0.1.0.0", "0.1.0-rc1", "0..1", "1234567890.0.0", " 0.1.0"}) {
		_, bad := release_version_parse(s)
		testing.expectf(t, !bad, "%q refused", s)
	}
	testing.expect(t, release_version_newer({0, 19, 0}, {0, 9, 0}), "0.19.0 > 0.9.0 (not a string compare)")
	testing.expect(t, !release_version_newer({0, 9, 0}, {0, 9, 0}), "equal is not newer")
}
