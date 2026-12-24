// Layer: base -- THE TRUST CHECK for a downloaded release. Pure: bytes in, a verdict out. No disk, no network.
//
// A release on GitHub carries two assets: `newtpad.exe` and `newtpad.exe.sig`.
// The .sig is six ASCII lines, LF only:
//
//     newtpad-release 1
//     version 0.138.0
//     date 2026-12-13
//     size 2834432
//     sha256 <64 lowercase hex: SHA-256 of newtpad.exe>
//     ed25519 <128 lowercase hex: the signature>
//
// The SIGNED MESSAGE is the first five lines, byte for byte, each with its LF:
// everything before "ed25519 ". The first line is a domain and format tag, so a
// signature this key made over anything else can never pass as a release.
//
// TWO KEYS MAY BE TRUSTED: the first one, and a spare that is kept away from the
// build machine, so that a lost or stolen key does not end the updates. The file
// carries ONE signature, by either key, and does not say which: the copies from
// 0.138 to 0.143 know one key and accept these six lines only, so a seventh line
// would end their updates. A release signed with the first key is good for them too.
//
// release_check is the whole decision, in a fixed order, first failure wins:
//
//     1. no public key compiled in                 -> .No_Key
//     2. the .sig does not parse (strictly)         -> .Bad_Format
//     3. no trusted key made the Ed25519 signature  -> .Bad_Signature
//     4. the signed version is not the announced one -> .Wrong_Version
//     5. the signed version is not newer than ours  -> .Not_Newer
//     6. the exe's size / SHA-256 is not the signed -> .Bad_Size / .Bad_Hash
//     7. the exe does not start with "MZ"           -> .Not_Exe
//
// Only .Ok may let the bytes reach the disk (program/update_apply.odin).
//
// Steps 1 to 5 need the .sig only (release_check_sig). The updater runs them
// before it downloads the exe, so a release it would refuse costs 400 bytes and
// not the whole file, and the signed date is known in time to say what it means
// for the user's license. release_check runs all seven on what then arrived.
//
// The signing half (release_sign) is here too so the tool (tools/sign) and the
// tests make the file with the same code the product reads it with.
package base

import "core:crypto"
import "core:crypto/ed25519"
import "core:crypto/sha2"
import "core:strings"

RELEASE_SIG_MAX :: 512
RELEASE_KEYS_MAX :: 2 // the first key and the spare
RELEASE_FORMAT_LINE :: "newtpad-release 1"

Release_Verdict :: enum u8 {
	Ok,
	No_Key,
	Bad_Format,
	Bad_Signature,
	Wrong_Version,
	Not_Newer,
	Bad_Size,
	Bad_Hash,
	Not_Exe,
}

Release_Manifest :: struct {
	version: [3]int,
	date:    [3]int, // year, month, day (UTC) of the signing
	size:    int,
	sha256:  [32]u8,
	sig:     [64]u8,
	signed:  []u8, // aliases the input: the bytes the signature covers
}

// One plain sentence per refusal, for the user's one line and the log.
release_verdict_text :: proc(v: Release_Verdict) -> string {
	switch v {
	case .Ok:
		return "the download is signed and intact"
	case .No_Key:
		return "this build has no key to check updates with"
	case .Bad_Format:
		return "the signature file could not be read"
	case .Bad_Signature:
		return "the download is not signed by Newtpad"
	case .Wrong_Version:
		return "the download is not the version GitHub announced"
	case .Not_Newer:
		return "the download is not newer than this version"
	case .Bad_Size, .Bad_Hash:
		return "the download is damaged"
	case .Not_Exe:
		return "the download is not a program"
	}
	return "the download could not be checked"
}

// --- small strict parsers ----------------------------------------------------

@(private = "file")
hex_val :: proc(c: u8) -> int {
	switch c {
	case '0' ..= '9':
		return int(c - '0')
	case 'a' ..= 'f':
		return int(c - 'a') + 10
	}
	return -1 // upper case is refused on purpose: one spelling per value
}

// Lowercase hex of exactly len(out)*2 characters into out.
@(optimization_mode = "favor_size")
release_hex_decode :: proc(s: string, out: []u8) -> bool {
	if len(s) != len(out) * 2 {return false}
	for i in 0 ..< len(out) {
		hi, lo := hex_val(s[2 * i]), hex_val(s[2 * i + 1])
		if hi < 0 || lo < 0 {return false}
		out[i] = u8(hi << 4 | lo)
	}
	return true
}

release_hex_encode :: proc(b: []u8, allocator := context.temp_allocator) -> string {
	HEX := "0123456789abcdef"
	out := make([]u8, len(b) * 2, allocator)
	for x, i in b {
		out[2 * i] = HEX[x >> 4]
		out[2 * i + 1] = HEX[x & 15]
	}
	return string(out)
}

// A decimal of 1..max_digits digits, no sign, no leading zero (except "0").
@(private = "file")
@(optimization_mode = "favor_size")
dec_parse :: proc(s: string, max_digits: int) -> (n: int, ok: bool) {
	if len(s) == 0 || len(s) > max_digits {return 0, false}
	if len(s) > 1 && s[0] == '0' {return 0, false}
	for i in 0 ..< len(s) {
		c := s[i]
		if c < '0' || c > '9' {return 0, false}
		n = n * 10 + int(c - '0')
	}
	return n, true
}

// "0.138.0" -> {0, 138, 0}. Digits only, no "v", exactly three parts, each at
// most 9 digits (leading zeros allowed, as version_parse in program allows them).
@(optimization_mode = "favor_size")
release_version_parse :: proc(s: string) -> (v: [3]int, ok: bool) {
	at := 0
	for i in 0 ..< 3 {
		if i > 0 {
			if at >= len(s) || s[at] != '.' {return {}, false}
			at += 1
		}
		start := at
		for at < len(s) && s[at] >= '0' && s[at] <= '9' {
			v[i] = v[i] * 10 + int(s[at] - '0')
			at += 1
		}
		if at == start || at - start > 9 {return {}, false}
	}
	return v, at == len(s)
}

// Strictly newer, part by part. Equal is not newer.
release_version_newer :: proc(a, b: [3]int) -> bool {
	for i in 0 ..< 3 {
		if a[i] != b[i] {return a[i] > b[i]}
	}
	return false
}

@(private = "file")
@(optimization_mode = "favor_size")
date_parse :: proc(s: string) -> (d: [3]int, ok: bool) {
	if len(s) != 10 || s[4] != '-' || s[7] != '-' {return {}, false}
	y, yok := dec_parse(s[0:4], 4)
	m, mok := release_two_digits(s[5:7])
	dd, dok := release_two_digits(s[8:10])
	if !yok || !mok || !dok || y < 2026 || m < 1 || m > 12 || dd < 1 || dd > 31 {return {}, false}
	return {y, m, dd}, true
}

@(private = "file")
release_two_digits :: proc(s: string) -> (int, bool) {
	if len(s) != 2 || s[0] < '0' || s[0] > '9' || s[1] < '0' || s[1] > '9' {return 0, false}
	return int(s[0] - '0') * 10 + int(s[1] - '0'), true
}

// The public keys this build trusts: the first key and, beside it, a spare.
Release_Keys :: struct {
	keys: [RELEASE_KEYS_MAX][32]u8,
	n:    int,
}

// The public keys compiled into the product (program/release_pubkey.txt): one or
// two lines of 64 lowercase hex characters. White space around a line and empty
// lines are ignored. "none", or anything else, is no key AT ALL, also when one line
// of it is good: a damaged list must stop the release, not lose the spare silently.
release_pubkeys_parse :: proc(text: string) -> (ks: Release_Keys, ok: bool) {
	rest := text
	for line in strings.split_lines_iterator(&rest) {
		t := strings.trim_space(line)
		if t == "" {continue}
		if ks.n == RELEASE_KEYS_MAX {return {}, false}
		if !release_hex_decode(t, ks.keys[ks.n][:]) {return {}, false}
		// A wrong digit makes most lines no point of the curve. A point of small order is
		// no key: anybody can sign for it (_is_valid is the library's word for that).
		pk: ed25519.Public_Key
		if !ed25519.public_key_set_bytes(&pk, ks.keys[ks.n][:]) || !pk._is_valid {return {}, false}
		ks.n += 1
	}
	if ks.n == 0 || (ks.n == 2 && ks.keys[0] == ks.keys[1]) {return {}, false}
	return ks, true
}

// --- the file ----------------------------------------------------------------

// Parse a .sig strictly: these six lines, in this order, nothing else. Any
// deviation is a refusal. `m.signed` aliases `file`.
release_manifest_parse :: proc(file: []u8) -> (m: Release_Manifest, ok: bool) {
	if len(file) == 0 || len(file) > RELEASE_SIG_MAX || file[len(file) - 1] != '\n' {return}
	s := string(file)
	for i in 0 ..< len(s) {
		c := s[i]
		if c != '\n' && (c < 0x20 || c > 0x7E) {return} // ASCII, no CR, no tab
	}
	KEYS := [6]string{"", "version ", "date ", "size ", "sha256 ", "ed25519 "}
	lines: [6]string
	rest := s
	for k in 0 ..< 6 {
		nl := find_byte(rest, '\n')
		if nl < 0 {return}
		lines[k] = rest[:nl]
		rest = rest[nl + 1:]
	}
	if rest != "" {return} // a seventh line, or trailing bytes
	if lines[0] != RELEASE_FORMAT_LINE {return}
	vals: [6]string
	for k in 1 ..< 6 {
		if !strings.has_prefix(lines[k], KEYS[k]) {return}
		vals[k] = lines[k][len(KEYS[k]):]
	}
	vok, dok, sok: bool
	m.version, vok = release_version_parse(vals[1])
	m.date, dok = date_parse(vals[2])
	m.size, sok = dec_parse(vals[3], 10)
	if !vok || !dok || !sok || m.size <= 0 {return}
	if !release_hex_decode(vals[4], m.sha256[:]) {return}
	if !release_hex_decode(vals[5], m.sig[:]) {return}
	// Everything before the "ed25519 " line is what was signed.
	m.signed = file[:len(file) - len(lines[5]) - 1]
	return m, true
}

@(optimization_mode = "favor_size")
release_sha256 :: proc(data: []u8) -> (sum: [32]u8) {
	ctx: sha2.Context_256
	sha2.init_256(&ctx)
	sha2.update(&ctx, data)
	sha2.final(&ctx, sum[:])
	return
}

// THE DECISION. `keys` are the compiled-in ones (ok=false: none). `expected` is the
// version the API announced, `running` this build's. See the file header for
// the order; it matters (a replayed old release must fail on its version before
// anything compares hashes, so the reason is the true one).
@(optimization_mode = "favor_size")
release_check :: proc(
	keys: Release_Keys,
	keys_ok: bool,
	sig_file: []u8,
	exe: []u8,
	expected: [3]int,
	running: [3]int,
) -> (
	verdict: Release_Verdict,
	m: Release_Manifest,
) {
	verdict, m = release_check_sig(keys, keys_ok, sig_file, expected, running)
	if verdict != .Ok {return}
	if len(exe) != m.size {return .Bad_Size, m}
	sum := release_sha256(exe)
	if crypto.compare_constant_time(sum[:], m.sha256[:]) != 1 {return .Bad_Hash, m}
	if len(exe) < 2 || exe[0] != 'M' || exe[1] != 'Z' {return .Not_Exe, m}
	return .Ok, m
}

// Steps 1 to 5: everything the signature file says by itself. .Ok here is not a
// verdict on any exe.
@(optimization_mode = "favor_size")
release_check_sig :: proc(keys: Release_Keys, keys_ok: bool, sig_file: []u8, expected, running: [3]int) -> (verdict: Release_Verdict, m: Release_Manifest) {
	if !keys_ok || keys.n < 1 {return .No_Key, {}}
	pks: [RELEASE_KEYS_MAX]ed25519.Public_Key
	for i in 0 ..< keys.n {
		pub := keys.keys[i]
		if !ed25519.public_key_set_bytes(&pks[i], pub[:]) {return .No_Key, {}}
	}
	ok: bool
	m, ok = release_manifest_parse(sig_file)
	if !ok {return .Bad_Format, {}}
	signed := false
	for i in 0 ..< keys.n {
		if ed25519.verify(&pks[i], m.signed, m.sig[:]) {
			signed = true
			break
		}
	}
	if !signed {return .Bad_Signature, m}
	if m.version != expected {return .Wrong_Version, m}
	if !release_version_newer(m.version, running) {return .Not_Newer, m}
	return .Ok, m
}

// --- signing (tools/sign and the tests) -----------------------------------------

// The first five lines for `exe`.
release_signed_text :: proc(version, date: [3]int, exe: []u8, allocator := context.temp_allocator) -> string {
	sum := release_sha256(exe)
	b := strings.builder_make(allocator)
	strings.write_string(&b, RELEASE_FORMAT_LINE)
	strings.write_string(&b, "\nversion ")
	for i in 0 ..< 3 {
		if i > 0 {strings.write_byte(&b, '.')}
		strings.write_int(&b, version[i])
	}
	strings.write_string(&b, "\ndate ")
	strings.write_int(&b, date[0])
	strings.write_byte(&b, '-')
	if date[1] < 10 {strings.write_byte(&b, '0')}
	strings.write_int(&b, date[1])
	strings.write_byte(&b, '-')
	if date[2] < 10 {strings.write_byte(&b, '0')}
	strings.write_int(&b, date[2])
	strings.write_string(&b, "\nsize ")
	strings.write_int(&b, len(exe))
	strings.write_string(&b, "\nsha256 ")
	strings.write_string(&b, release_hex_encode(sum[:], context.temp_allocator))
	strings.write_byte(&b, '\n')
	return strings.to_string(b)
}

// The whole .sig for `exe`, signed by the 32-byte private seed. ok=false on a
// bad seed.
release_sign :: proc(seed: []u8, version, date: [3]int, exe: []u8, allocator := context.temp_allocator) -> (file: string, ok: bool) {
	priv: ed25519.Private_Key
	defer ed25519.private_key_clear(&priv)
	if !ed25519.private_key_set_bytes(&priv, seed) {return "", false}
	head := release_signed_text(version, date, exe, context.temp_allocator)
	sig: [ed25519.SIGNATURE_SIZE]u8
	ed25519.sign(&priv, transmute([]u8)head, sig[:])
	return strings.concatenate({head, "ed25519 ", release_hex_encode(sig[:], context.temp_allocator), "\n"}, allocator), true
}

// The public key for a 32-byte private seed.
release_public_key :: proc(seed: []u8) -> (pub: [32]u8, ok: bool) {
	priv: ed25519.Private_Key
	defer ed25519.private_key_clear(&priv)
	if !ed25519.private_key_set_bytes(&priv, seed) {return {}, false}
	ed25519.private_key_public_bytes(&priv, pub[:])
	return pub, true
}
