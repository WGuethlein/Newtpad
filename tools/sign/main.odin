// newtpad-sign: makes and checks the Ed25519 signature that the updater requires
// on every release (installer/updater spec §8, HANDOFF §6ez). Build it with:
//
//   odin build tools\sign -collection:src=src -out:build\newtpad-sign.exe
//
// from the repo root. release.ps1 builds and runs it; a person runs it once, to
// make the key:
//
//   build\newtpad-sign.exe keygen
//
// Commands (run from the repo root):
//
//   keygen [--rotate] [--allow-temp]
//                          make the release key. Refuses if the key file exists,
//                          and if release_pubkey.txt already holds a key (unless
//                          --rotate: then installed copies refuse later updates).
//                          Writes the PRIVATE key to the key file (below) and the
//                          public key to src\program\release_pubkey.txt.
//                          Refuses a key path in %TEMP% (Windows cleans it)
//                          unless --allow-temp (the tests). So does license-keygen.
//   sign <exe> [<out>]     sign <exe> as the version in src\program\version.odin,
//                          dated today (UTC); writes <exe>.sig (or <out>), then
//                          verifies what it wrote against release_pubkey.txt.
//   verify <exe> <sig>     verify against src\program\release_pubkey.txt -- the
//                          key the next build compiles in.
//   check                  the key file's public key is release_pubkey.txt's.
//
// The key file: $NEWTPAD_RELEASE_KEY, else
// %USERPROFILE%\.newtpad-release\release-ed25519.key -- 64 hex characters, the
// 32-byte Ed25519 seed. OUTSIDE the repo. This tool never prints it.
//
// The format and the check are src/base/release_sig.odin: the same code the
// product reads the file with.
//
// LICENSE KEYS (license spec the design notes (2026-12-13-license.md) §7):
// a SEPARATE key pair. A leaked license key can mint licenses; it can never sign
// an update.
//
//   license-keygen [--rotate] [--allow-temp]
//                               make the license key pair. Refuses if the license
//                               key file exists, and if license_pubkey.txt already
//                               trusts a key (unless --rotate: the new key gets the
//                               next ID and is ADDED; old keys stay trusted).
//   license --name "Jane Example" --order txn_123 [--org "Acme Corp"] [--seats N]
//           [--date YYYY-MM-DD] [--years 3]
//                               print a signed license block to paste into the
//                               buyer's email. --date defaults to today (UTC).
//                               --org and --seats (1 to 1000000) are for a
//                               business key; seats are shown, never enforced.
//   license-verify <file>       check a block as the product will, and print it.
//   revoked-lint <file>         refuse any line of a revoked list that is not a
//                               comment, a blank, or exactly "order <id>" /
//                               "key <key-id>" (the product ignores such a line).
//
// The license key file: $NEWTPAD_LICENSE_KEY, else
// %USERPROFILE%\.newtpad-release\license-ed25519.key -- one line, "<key-id> <64
// hex seed>". OUTSIDE the repo. This tool never prints the private key.
// The format and the check are src/base/license.odin.
package main

import "core:crypto"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import win "core:sys/windows"
import "core:time"
import base "src:base"

PUBKEY_FILE :: "src\\program\\release_pubkey.txt"
VERSION_FILE :: "src\\program\\version.odin"

die :: proc(format: string, args: ..any) -> ! {
	fmt.eprintfln(format, ..args)
	os.exit(1)
}

key_path :: proc() -> string {
	if p := os.get_env("NEWTPAD_RELEASE_KEY", context.allocator); p != "" {return p}
	home := os.get_env("USERPROFILE", context.allocator)
	if home == "" {die("newtpad-sign: USERPROFILE is not set; set NEWTPAD_RELEASE_KEY to the key file's path")}
	p, _ := filepath.join({home, ".newtpad-release", "release-ed25519.key"}, context.allocator)
	return p
}

read_seed :: proc(path: string) -> [32]u8 {
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {die("newtpad-sign: no release key at %s", path)}
	seed: [32]u8
	if !base.release_hex_decode(strings.trim_space(string(data)), seed[:]) {die("newtpad-sign: %s is not a release key (64 lowercase hex)", path)}
	crypto.zero_explicit(raw_data(data), len(data))
	return seed
}

read_pubkey :: proc() -> [32]u8 {
	data, err := os.read_entire_file(PUBKEY_FILE, context.allocator)
	if err != nil {die("newtpad-sign: cannot read %s (run from the repo root)", PUBKEY_FILE)}
	k, ok := base.release_pubkey_parse(string(data))
	if !ok {die("newtpad-sign: %s holds no key yet (run `keygen` once)", PUBKEY_FILE)}
	return k
}

read_version :: proc() -> [3]int {
	data, err := os.read_entire_file(VERSION_FILE, context.allocator)
	if err != nil {die("newtpad-sign: cannot read %s (run from the repo root)", VERSION_FILE)}
	s := string(data)
	i := strings.index(s, "NEWTPAD_VERSION :: \"")
	if i < 0 {die("newtpad-sign: no NEWTPAD_VERSION in %s", VERSION_FILE)}
	rest := s[i + len("NEWTPAD_VERSION :: \""):]
	j := strings.index_byte(rest, '"')
	v, ok := base.release_version_parse(rest[:max(j, 0)])
	if j < 0 || !ok {die("newtpad-sign: NEWTPAD_VERSION does not parse")}
	return v
}

// The arguments as UTF-8, from the wide command line. os.args turns every
// non-ASCII character into "?" here (measured 2026-12-19: U+200B arrived as
// 0x3F), so a name like "José" would have been signed as "Jos?".
wide_args :: proc() -> []string {
	n: i32
	argv := win.CommandLineToArgvW(win.GetCommandLineW(), &n)
	if argv == nil {return os.args}
	defer win.LocalFree(argv)
	out := make([]string, int(n))
	for i in 0 ..< int(n) {
		s, err := win.wstring_to_utf8(argv[i], -1)
		if err != nil {die("newtpad-sign: argument %d is not valid text", i)}
		out[i] = s
	}
	return out
}

main :: proc() {
	args := wide_args()
	if len(args) < 2 {die("usage: newtpad-sign keygen | sign <exe> [<out>] | verify <exe> <sig> | check | license-keygen | license --name N --order O | license-verify <file> | revoked-lint <file>")}
	switch args[1] {
	case "license-keygen":
		license_keygen(args)
	case "license":
		license_issue(args)
	case "license-verify":
		license_verify(args)
	case "revoked-lint":
		license_revoked_lint_cmd(args)
	case "keygen":
		rotate, allow_temp := keygen_flags(args, "newtpad-sign keygen [--rotate] [--allow-temp]")
		kp := key_path()
		keygen_refuse_temp(kp, allow_temp)
		if os.exists(kp) {die("newtpad-sign: %s already exists. Refusing to replace a release key.", kp)}
		// The TRUSTED key is the one in release_pubkey.txt: every installed copy
		// carries it. Replacing it -- even when the private key file is gone --
		// means no installed copy accepts any later update (red-team REVISE 2).
		// Only on purpose, with --rotate.
		if pd, perr := os.read_entire_file(PUBKEY_FILE, context.allocator); perr == nil {
			if _, has := base.release_pubkey_parse(string(pd)); has {
				if !rotate {
					die("newtpad-sign: %s already holds a release key. Refusing to replace it.\nEvery installed copy trusts that key. If its private key is lost, find the backup.\nTo replace it anyway: newtpad-sign keygen --rotate", PUBKEY_FILE)
				}
				fmt.eprintln("newtpad-sign: WARNING: --rotate replaces the trusted public key.")
				fmt.eprintln("  Every copy installed with the old key will REFUSE every later update.")
				fmt.eprintln("  Their users must download the next version by hand.")
			}
		}
		if !crypto.HAS_RAND_BYTES {die("newtpad-sign: no system entropy source")}
		seed: [32]u8
		crypto.rand_bytes(seed[:])
		defer crypto.zero_explicit(&seed, size_of(seed))
		pub, ok := base.release_public_key(seed[:])
		if !ok {die("newtpad-sign: key derivation failed")}
		if !os.exists(PUBKEY_FILE) {die("newtpad-sign: run keygen from the repo root (%s not found)", PUBKEY_FILE)}
		os.make_directory_all(filepath.dir(kp))
		if os.write_entire_file(kp, transmute([]u8)strings.concatenate({base.release_hex_encode(seed[:]), "\n"})) != nil {
			die("newtpad-sign: could not write %s", kp)
		}
		if os.write_entire_file(PUBKEY_FILE, transmute([]u8)strings.concatenate({base.release_hex_encode(pub[:]), "\n"})) != nil {
			die("newtpad-sign: wrote the private key to %s but could not write %s -- copy the public key by hand", kp, PUBKEY_FILE)
		}
		fmt.printfln("private key: %s  (back this file up somewhere safe; never commit it)", kp)
		fmt.printfln("public key:  %s  (commit this file)", PUBKEY_FILE)
		fmt.printfln("             %s", base.release_hex_encode(pub[:]))

	case "sign":
		if len(args) < 3 {die("usage: newtpad-sign sign <exe> [<out>]")}
		exe, err := os.read_entire_file(args[2], context.allocator)
		if err != nil {die("newtpad-sign: cannot read %s", args[2])}
		out := strings.concatenate({args[2], ".sig"}) if len(args) < 4 else args[3]
		seed := read_seed(key_path())
		defer crypto.zero_explicit(&seed, size_of(seed))
		y, mo, d := time.date(time.now())
		version := read_version()
		file, ok := base.release_sign(seed[:], version, {y, int(mo), d}, exe, context.allocator)
		if !ok {die("newtpad-sign: signing failed")}
		if os.write_entire_file(out, transmute([]u8)file) != nil {die("newtpad-sign: could not write %s", out)}
		// Read back what landed and check it as the product will (against the key
		// the build compiles in), as the version just below this one.
		back, rerr := os.read_entire_file(out, context.allocator)
		if rerr != nil {die("newtpad-sign: could not read back %s", out)}
		prev := version
		prev[2] -= 1
		if prev[2] < 0 {prev = {0, 0, 0}}
		v, _ := base.release_check(read_pubkey(), true, back, exe, version, prev)
		if v != .Ok {die("newtpad-sign: wrote %s but it does NOT verify: %v (%s)", out, v, base.release_verdict_text(v))}
		fmt.printfln("signed %s as %d.%d.%d -> %s (verified)", args[2], version[0], version[1], version[2], out)

	case "verify":
		if len(args) < 4 {die("usage: newtpad-sign verify <exe> <sig>")}
		exe, err := os.read_entire_file(args[2], context.allocator)
		if err != nil {die("newtpad-sign: cannot read %s", args[2])}
		sig, serr := os.read_entire_file(args[3], context.allocator)
		if serr != nil {die("newtpad-sign: cannot read %s", args[3])}
		m, mok := base.release_manifest_parse(sig)
		if !mok {die("newtpad-sign: %s: %s", args[3], base.release_verdict_text(.Bad_Format))}
		v, _ := base.release_check(read_pubkey(), true, sig, exe, m.version, {0, 0, 0})
		if v != .Ok {die("newtpad-sign: %v: %s", v, base.release_verdict_text(v))}
		fmt.printfln("ok: %s is version %d.%d.%d, signed %04d-%02d-%02d", args[2], m.version[0], m.version[1], m.version[2], m.date[0], m.date[1], m.date[2])

	case "check":
		seed := read_seed(key_path())
		defer crypto.zero_explicit(&seed, size_of(seed))
		pub, _ := base.release_public_key(seed[:])
		if pub != read_pubkey() {die("newtpad-sign: the key file does not match %s -- a build with this public key would refuse releases signed by this key", PUBKEY_FILE)}
		fmt.printfln("ok: the release key matches %s", PUBKEY_FILE)

	case:
		die("newtpad-sign: unknown command %q", args[1])
	}
}
