package main

import "core:crypto/argon2id"
import "core:crypto/chacha20poly1305"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"
import base "src:base"

// Fixed test values. Never a real key: a real one is made by the tool, outside the
// repository, and no test reads it.
@(private = "file")
SEED := [32]u8{1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32}
@(private = "file")
PASS :: "six words that nobody uses here"
@(private = "file")
QUICK :: argon2id.Parameters{memory_size = 1024, passes = 1, parallelism = 1}

@(private = "file")
bytes :: proc(s: string) -> []u8 {return transmute([]u8)strings.clone(s, context.temp_allocator)}

@(private = "file")
hex :: proc(b: []u8) -> string {return base.release_hex_encode(b)}

// The published values. A compiler whose library gave another answer would lock the
// owner out of a file that was made before it.
@(test)
key_published_values :: proc(t: ^testing.T) {
	// RFC 9106, 5.3: Argon2id.
	p := argon2id.Parameters{memory_size = 32, passes = 3, parallelism = 4}
	pw, salt, secret, ad: [32]u8
	for i in 0 ..< 32 {pw[i], salt[i], secret[i], ad[i] = 1, 2, 3, 4}
	out: [32]u8
	err := argon2id.derive(&p, pw[:], salt[:16], out[:], secret[:8], ad[:12])
	testing.expect(t, err == nil)
	testing.expect_value(t, hex(out[:]), "0d640df58d78766c08c037a34a8b53c9d01ef0452d75b65eb52520e96b01e659")

	// draft-irtf-cfrg-xchacha, A.3.1: XChaCha20-Poly1305. The tag covers all of it.
	key: [32]u8
	iv: [24]u8
	for i in 0 ..< 32 {key[i] = u8(0x80 + i)}
	for i in 0 ..< 24 {iv[i] = u8(0x40 + i)}
	aad := [12]u8{0x50, 0x51, 0x52, 0x53, 0xc0, 0xc1, 0xc2, 0xc3, 0xc4, 0xc5, 0xc6, 0xc7}
	text := bytes("Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it.")
	enc := make([]u8, len(text), context.temp_allocator)
	tag: [16]u8
	ctx: chacha20poly1305.Context
	chacha20poly1305.init_xchacha(&ctx, key[:])
	chacha20poly1305.seal(&ctx, enc, tag[:], iv[:], aad[:], text)
	testing.expect_value(t, hex(enc[:16]), "bd6d179d3e83d43b9576579493c0e939")
	testing.expect_value(t, hex(tag[:]), "c0875924c1c7987947deafd8780acf49")
}

@(test)
key_plain_files :: proc(t: ^testing.T) {
	s := SEED
	pub, _ := base.release_public_key(s[:])
	plain := plain_key_text(SEED)
	defer delete(plain)
	k, ok := key_parse(plain, context.temp_allocator)
	testing.expect(t, ok && k.kind == .Plain && k.id == "" && k.seed == SEED && k.pub == pub, "a release key")
	k, ok = key_parse(strings.concatenate({"k1 ", hex(s[:]), "\r\n"}, context.temp_allocator), context.temp_allocator)
	testing.expect(t, ok && k.kind == .Plain && k.id == "k1" && k.seed == SEED && k.pub == pub, "a license key, CRLF")
	for bad in ([]string{"", "none", hex(s[:31]), strings.to_upper(hex(s[:]), context.temp_allocator), "K1 0102", "newtpad-protected-key 1", "newtpad-protected-key 2\nkind windows\n"}) {
		_, bok := key_parse(bad, context.temp_allocator)
		testing.expectf(t, !bok, "%q is no key file", bad)
	}
}

@(test)
key_passphrase_files :: proc(t: ^testing.T) {
	text, err := key_seal_passphrase(SEED, "", bytes(PASS), QUICK, nil, context.temp_allocator)
	testing.expect_value(t, err, Key_Error.None)
	s := SEED
	testing.expect(t, !strings.contains(text, hex(s[:])), "the private key is not in the file")
	open :: proc(text, pass: string) -> (Key_Error, [32]u8) {
		k, ok := key_parse(text, context.temp_allocator)
		if !ok {return .Wrong_Key, {}}
		seed, err := key_unlock(&k, bytes(pass))
		return err, seed
	}
	e, seed := open(text, PASS)
	testing.expect(t, e == .None && seed == SEED, "it opens with its passphrase")
	crlf, _ := strings.replace_all(text, "\n", "\r\n", context.temp_allocator)
	e, seed = open(crlf, PASS)
	testing.expect(t, e == .None && seed == SEED, "also after an editor made the lines CRLF")
	for wrong in ([]string{"", "six words that nobody uses her", "Six words that nobody uses here", "six words that nobody uses here "}) {
		e, seed = open(text, wrong)
		testing.expectf(t, e == .Not_Opened && seed == {}, "%q does not open it, and gives nothing back: %v", wrong, e)
	}
	other, _ := key_seal_passphrase(SEED, "", bytes(PASS), QUICK, nil, context.temp_allocator)
	testing.expect(t, other != text, "a new salt and nonce every time")
	// Every line before "data" is authenticated, and so is the data.
	lines := strings.split_lines(text, context.temp_allocator)
	for line, i in lines {
		if line == "" {continue}
		changed := bytes(text)
		at := strings.index(text, line) + len(line) - 1
		changed[at] = '2' if changed[at] != '2' else '3'
		e, seed = open(string(changed), PASS)
		testing.expectf(t, e != .None && seed == {}, "line %d changed (%s): %v", i + 1, line[:min(len(line), 20)], e)
	}
	lic, _ := key_seal_passphrase(SEED, "k1", bytes(PASS), QUICK, nil, context.temp_allocator)
	k, ok := key_parse(lic, context.temp_allocator)
	testing.expect(t, ok && k.id == "k1", "a license key keeps its ID")
	as_release, _ := strings.replace(lic, "key license k1", "key release", 1, context.temp_allocator)
	e, _ = open(as_release, PASS)
	testing.expect_value(t, e, Key_Error.Not_Opened)
	// What a file may ask for is bounded.
	for p in ([]string{"argon2id memory-kib 4194304 passes 1 lanes 1", "argon2id memory-kib 1024 passes 1 lanes 0", "argon2id memory-kib 1024 passes 1000 lanes 1", "argon2id memory-kib 4 passes 1 lanes 1"}) {
		big, _ := strings.replace(text, "argon2id memory-kib 1024 passes 1 lanes 1", p, 1, context.temp_allocator)
		_, bok := key_parse(big, context.temp_allocator)
		testing.expectf(t, big != text && !bok, "%s: refused", p)
	}
}

// A file made on 2026-12-23 with the settings of that day. It must open for as long as
// the tool exists.
@(test)
key_file_of_today :: proc(t: ^testing.T) {
	fixed: [KEY_SALT + KEY_NONCE]u8
	for i in 0 ..< len(fixed) {fixed[i] = u8(i * 3)}
	text, _ := key_seal_passphrase(SEED, "", bytes(PASS), KEY_ARGON, &fixed, context.temp_allocator)
	testing.expect_value(t, text, FILE_OF_TODAY)
	k, ok := key_parse(FILE_OF_TODAY, context.temp_allocator)
	testing.expect(t, ok, "it parses")
	seed, err := key_unlock(&k, bytes(PASS))
	testing.expect(t, err == .None && seed == SEED, "it opens")
}
@(private = "file")
FILE_OF_TODAY :: "newtpad-protected-key 1\n" +
	"kind passphrase\n" +
	"key release\n" +
	"public 79b5562e8fe654f94078b112e8a98ba7901f853ae695bed7e0e3910bad049664\n" +
	"argon2id memory-kib 262144 passes 3 lanes 4\n" +
	"salt 000306090c0f1215181b1e2124272a2d\n" +
	"nonce 303336393c3f4245484b4e5154575a5d606366696c6f7275\n" +
	"data 45624afd7fe72ef3cf39bd2d39e3c6e50e19cb6fdcab6324b836d143bcd30a61464619816202be0de05745ce2a5799a7\n"

@(test)
key_windows_files :: proc(t: ^testing.T) {
	text, err := key_seal_windows(SEED, "", context.temp_allocator)
	testing.expect_value(t, err, Key_Error.None)
	s := SEED
	testing.expect(t, !strings.contains(text, hex(s[:])), "the private key is not in the file")
	k, ok := key_parse(text, context.temp_allocator)
	testing.expect(t, ok && k.kind == .Windows, "it parses")
	seed, uerr := key_unlock(&k)
	testing.expect(t, uerr == .None && seed == SEED, "it opens for this account")
	// The blob's own flags (bytes 40 to 43): 4 is "every account of this PC".
	testing.expect(t, k.data[40] & 4 == 0, "for this account, not for the whole PC")
	// The file of another account: its blob names a master key that is not among this
	// account's (bytes 24 to 39 of the blob).
	data := k.data
	k.data = make([]u8, len(data), context.temp_allocator)
	copy(k.data, data)
	for i in 24 ..< 40 {k.data[i] = 0xAB}
	seed, uerr = key_unlock(&k)
	testing.expect(t, uerr == .Windows_Refused && seed == {}, "a master key that this account does not have")
	copy(k.data, data)
	k.data[len(data) - 1] ~= 1
	seed, uerr = key_unlock(&k)
	testing.expect(t, uerr == .Windows_Refused && seed == {}, "a changed blob")
	changed, _ := strings.replace(text, "key release", "key license k1", 1, context.temp_allocator)
	k, ok = key_parse(changed, context.temp_allocator)
	seed, uerr = key_unlock(&k)
	testing.expect(t, ok && uerr == .Windows_Refused && seed == {}, "a changed line before data")
}

// A file whose authenticated "public" line names another key than the one inside. No
// tool makes one; without the comparison the wrong key would sign.
@(test)
key_that_is_not_what_it_says :: proc(t: ^testing.T) {
	text, _ := key_seal_passphrase(SEED, "", bytes(PASS), QUICK, nil, context.temp_allocator)
	other := SEED
	other[0] = 99
	want, _ := base.release_public_key(other[:])
	k, _ := key_parse(text, context.temp_allocator)
	head, _ := strings.replace(k.header, hex(k.pub[:]), hex(want[:]), 1, context.temp_allocator)
	key: [32]u8
	p := k.argon
	_ = argon2id.derive(&p, bytes(PASS), k.salt[:], key[:])
	ctx: chacha20poly1305.Context
	chacha20poly1305.init_xchacha(&ctx, key[:])
	seed := SEED
	out: [48]u8
	chacha20poly1305.seal(&ctx, out[:32], out[32:], k.nonce[:], transmute([]u8)head, seed[:])
	lie, ok := key_parse(strings.concatenate({head, "data ", hex(out[:]), "\n"}, context.temp_allocator), context.temp_allocator)
	testing.expect(t, ok && lie.pub == want, "it parses, and says the other key")
	got, err := key_unlock(&lie, bytes(PASS))
	testing.expect(t, err == .Wrong_Key && got == {}, "it is not given out")
}

// Where a key may go, for the root of a drive: a USB stick is one. Reads only.
@(test)
key_places_on_a_drive :: proc(t: ^testing.T) {
	if !in_test() {
		testing.fail_now(t, "run it through tools\\sign\\test.ps1: without its variables this test would look at the real key folder")
	}
	// Windows remembers a folder for each drive, and "C:" with no "\" is that folder. Here
	// it is a repository: the root of the drive must not be taken for it.
	was, _ := os.get_working_directory(context.temp_allocator)
	tmp := os.get_env("TEMP", context.temp_allocator)
	repo, _ := filepath.join({tmp, "newtpad-places-test"}, context.temp_allocator)
	git, _ := filepath.join({repo, ".git"}, context.temp_allocator)
	os.make_directory_all(git)
	testing.expect(t, os.set_working_directory(repo) == nil)
	defer {
		os.set_working_directory(was)
		os.remove(git)
		os.remove(repo)
	}
	inside, _ := filepath.join({repo, "a.key"}, context.temp_allocator)
	testing.expect(t, repository_refused(inside) != "", "in the repository")
	testing.expect(t, os.is_dir(filepath.dir("C:\\newtpad-spare.key")), "the root of a drive is a folder")
	testing.expect_value(t, spare_place_refused("C:\\newtpad-spare.key"), "")
	testing.expect_value(t, repository_refused("C:\\newtpad-spare.key"), "")
	testing.expect(t, same_drive("C:\\a.key", "c:\\Windows\\b.key"), "one drive")
	testing.expect(t, !same_drive("C:\\a.key", "Q:\\b.key"), "two drives")
	taken := proc(p: string) -> bool {return p == "C:\\a.protected.old-1.key"}
	testing.expect_value(t, key_kept_name("C:\\a.protected.key", taken, context.temp_allocator), "C:\\a.protected.old-2.key")
	testing.expect_value(t, key_kept_name("C:\\x.y\\key", taken, context.temp_allocator), "C:\\x.y\\key.old-1")
}

@(test)
key_file_names :: proc(t: ^testing.T) {
	A := context.temp_allocator
	testing.expect_value(t, key_protected_name("C:\\a.b\\release-ed25519.key", A), "C:\\a.b\\release-ed25519.protected.key")
	testing.expect_value(t, key_protected_name("C:\\a.b\\key", A), "C:\\a.b\\key.protected.key")
	testing.expect_value(t, key_plain_name("C:\\a.b\\release-ed25519.protected.key", A), "C:\\a.b\\release-ed25519.key")
	testing.expect_value(t, key_plain_name("C:\\a.b\\release-ed25519.key", A), "")
}
