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
key_of :: proc(seed: [32]u8) -> [32]u8 {
	s := seed
	k, _ := release_public_key(s[:])
	return k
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
	k := key_of(TEST_SEED)
	pk, pok := release_pubkey_parse(strings.concatenate({release_hex_encode(k[:]), "\r\n"}, context.temp_allocator))
	testing.expect(t, pok && pk == k, "the public key file round-trips, whitespace ignored")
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
	_, nk := release_pubkey_parse("none\n")
	testing.expect(t, !nk, "\"none\" is no key")
	_, uk := release_pubkey_parse(strings.to_upper(release_hex_encode(key[:]), context.temp_allocator))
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
	check :: proc(t: ^testing.T, key: [32]u8, file: string, exe: []u8, want: Release_Verdict, why: string) {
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
