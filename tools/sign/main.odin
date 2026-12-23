// newtpad-sign: makes and checks the Ed25519 signature that the updater requires
// on every release, and the license keys.
// Build it with:
//
//   odin build tools\sign -collection:src=src -out:build\newtpad-sign.exe
//
// from the repo root, and run it from there. release.ps1 builds and runs it.
//
// THE RELEASE KEYS. src\program\release_pubkey.txt holds the public halves that the
// next build trusts: one line, or two when there is a spare.
//
//   keygen [--rotate] [--allow-temp]
//                          make the first release key. Refuses if the key file exists,
//                          and if release_pubkey.txt already holds a key (unless
//                          --rotate, for the day when every key is lost: it replaces
//                          the whole list, and installed copies refuse later updates).
//                          Refuses a key path in %TEMP% (Windows cleans it)
//                          unless --allow-temp (the tests). So does license-keygen.
//   keygen --spare <file> [--passphrase]
//                          make a second key into <file>, for example on a USB stick,
//                          and add its public half. The first key is not opened.
//                          --passphrase: <file> is protected from the start.
//   trust-only <file>      after a loss or a theft: trust the key in <file> and no
//                          other one any more.
//   sign <exe> [<out>]     sign <exe> as the version in src\program\version.odin,
//                          dated today (UTC); writes <exe>.sig (or <out>), then
//                          verifies what it wrote against release_pubkey.txt.
//   verify <exe> <sig>     verify against src\program\release_pubkey.txt -- the
//                          keys the next build compiles in.
//
// THE KEY FILES, release and license alike (keyfile.odin has the three kinds):
//
//   protect --windows | --passphrase [--license | <file>] [--to <new file>]
//                          make a protected copy of a key file, beside it
//                          (x.key -> x.protected.key) or at --to. The file may itself
//                          have a passphrase, so a backup or a spare can take over with
//                          Windows protection. Deletes nothing: a file in the way that
//                          does not open any more is kept as x.protected.old-1.key.
//   check [--license | <file>] [--no-ask]
//                          open the key file and find it in the public list. Exit 3:
//                          there is no key file. --no-ask: do not ask for a
//                          passphrase, only say whether somebody could type it.
//   backup-check <file>    prove that a backup opens and fits the public list.
//
// The key file in use: $NEWTPAD_RELEASE_KEY, else
// %USERPROFILE%\.newtpad-release\release-ed25519.key; when that file is gone, the
// .protected.key beside it. OUTSIDE the repo. This tool never prints a private key.
//
// The format of a signature and the check are src/base/release_sig.odin: the same code
// the product reads the file with.
//
// LICENSE KEYS:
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
//   license --renews <old key file> --order txn_456 [--date YYYY-MM-DD] [--yes]
//                               a renewal: the years count from the later of the
//                               renewal day and the old key's last day. Name, org and
//                               seats come from the old key. Shows the result; signs
//                               it only with --yes.
//   license-verify <file>       check a block as the product will, and print it.
//   revoked-lint <file>         refuse any line of a revoked list that is not a
//                               comment, a blank, or exactly "order <id>" /
//                               "key <key-id>" (the product ignores such a line).
//
// The license key file: $NEWTPAD_LICENSE_KEY, else
// %USERPROFILE%\.newtpad-release\license-ed25519.key -- "<key-id> <64 hex seed>".
// The format and the check are src/base/license.odin.
//
// NEWTPAD_SIGN_TEST marks a run as a test: places.odin, test_guard.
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
EXIT_NO_KEY :: 3 // sign-release.ps1 tells "no key file" from every other failure by it

die :: proc(format: string, args: ..any) -> ! {
	fmt.eprintfln(format, ..args)
	os.exit(1)
}

read_pubkeys :: proc() -> base.Release_Keys {
	data, err := os.read_entire_file(PUBKEY_FILE, context.allocator)
	if err != nil {die("newtpad-sign: cannot read %s (run from the repo root)", PUBKEY_FILE)}
	ks, ok := base.release_pubkeys_parse(string(data))
	if !ok {
		if strings.trim_space(string(data)) != "none" {die("newtpad-sign: %s is damaged: it must hold one or two lines of 64 lowercase hex characters", PUBKEY_FILE)}
		die("newtpad-sign: %s holds no key yet (run `keygen` once)", PUBKEY_FILE)
	}
	return ks
}

write_pubkeys :: proc(ks: ^base.Release_Keys) -> bool {
	b := strings.builder_make(context.temp_allocator)
	for i in 0 ..< ks.n {
		strings.write_string(&b, base.release_hex_encode(ks.keys[i][:]))
		strings.write_byte(&b, '\n')
	}
	return os.write_entire_file(PUBKEY_FILE, transmute([]u8)strings.to_string(b)) == nil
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

// --- key files --------------------------------------------------------------------------

key_read :: proc(path: string) -> Key_File {
	if !os.exists(path) {
		fmt.eprintfln("newtpad-sign: there is no key file at %s", path)
		os.exit(EXIT_NO_KEY)
	}
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {die("newtpad-sign: cannot read %s", path)}
	k, ok := key_parse(string(data))
	crypto.zero_explicit(raw_data(data), len(data))
	if !ok {die("newtpad-sign: %s is not a key file, or it is damaged", path)}
	return k
}

// Try to open what key_parse read; a passphrase is asked for, three times at most.
key_try :: proc(k: ^Key_File, path: string) -> (seed: [32]u8, err: Key_Error) {
	if k.kind != .Passphrase {return key_unlock(k)}
	pass: [PASS_MAX]u8
	defer crypto.zero_explicit(&pass, size_of(pass))
	for try in 1 ..= 3 {
		n := ask_passphrase(fmt.tprintf("Passphrase for %s (you do not see it): ", path), pass[:])
		seed, err = key_unlock(k, pass[:max(n, 0)])
		if err != .Not_Opened {break}
		if try < 3 {console_say("That does not open it. Try again.\r\n")}
	}
	return
}

// Open a key file of any kind, or end with the reason.
key_open :: proc(path: string) -> (k: Key_File, seed: [32]u8) {
	k = key_read(path)
	err: Key_Error
	seed, err = key_try(&k, path)
	crypto.zero_explicit(&k.seed, size_of(k.seed))
	switch err {
	case .None:
		if k.id == "" {checked_add(k.pub)}
	case .Not_Opened:
		die("newtpad-sign: the passphrase for %s is wrong, or the file is damaged.", path)
	case .Windows_Refused:
		die("newtpad-sign: Windows cannot open %s here. Only the Windows account that protected it can, on the same PC, and only while the file is unchanged. Use your backup.", path)
	case .No_Memory:
		die("newtpad-sign: not enough free memory to open %s (it needs %d MB).", path, k.argon.memory_size / 1024)
	case .Wrong_Key:
		die("newtpad-sign: %s is damaged: it holds another key than it says.", path)
	}
	return
}

// Which key of the public lists this is, for a person: "release key 1 of 2 (the first
// key)", "license key k1"; "" when it is in no list. `number` is for a release key.
key_listed :: proc(k: ^Key_File) -> (text: string, number: int) {
	if k.id != "" {
		_, ks := license_read_pubkeys()
		for i in 0 ..< ks.n {
			if string(ks.keys[i].id[:ks.keys[i].id_len]) == k.id && ks.keys[i].pub == k.pub {return fmt.tprintf("license key %s", k.id), 0}
		}
		return "", 0
	}
	ks := read_pubkeys()
	for i in 0 ..< ks.n {
		if ks.keys[i] != k.pub {continue}
		if ks.n == 1 {return "the release key", 1}
		return fmt.tprintf("release key %d of %d (%s)", i + 1, ks.n, "the first key" if i == 0 else "the spare"), i + 1
	}
	return "", 0
}

// The other trusted release key: was its line ever checked against its key file here?
// `release`: refuse when not, because that line would go out compiled into the program.
other_key_checked :: proc(pub: [32]u8, release: bool) {
	ks := read_pubkeys()
	for i in 0 ..< ks.n {
		if ks.keys[i] == pub {continue}
		short := base.release_hex_encode(ks.keys[i][:4])
		if day := checked_on(ks.keys[i]); day != "" {
			if !release {fmt.printfln("The other key, line %d (%s...), was checked against its key file on this PC on %s. Its file was not opened now.", i + 1, short, day)}
			continue
		}
		WHY :: "line %d of %s (%s...) was NEVER checked against its key file on this PC. With one wrong digit it is a key that nobody has.\nPut the USB stick of that key in and run: build\\newtpad-sign.exe backup-check \"<its key file>\""
		if release {die("newtpad-sign: " + WHY, i + 1, PUBKEY_FILE, short)}
		fmt.printfln("NOTE: " + WHY, i + 1, PUBKEY_FILE, short)
	}
}

// The first characters of the PUBLIC half, to compare with the list.
key_short :: proc(k: ^Key_File) -> string {return base.release_hex_encode(k.pub[:4])}

key_list_file :: proc(k: ^Key_File) -> string {return PUBKEY_FILE if k.id == "" else LICENSE_PUBKEY_FILE}

// Write a key file that must not be there yet, and read it back.
write_new_key :: proc(path, text: string) {
	f, err := os.open(path, {.Write, .Create, .Excl})
	if err != nil {
		if os.exists(path) {die("newtpad-sign: %s already exists. Nothing was changed.", path)}
		die("newtpad-sign: could not write %s", path)
	}
	n, werr := os.write(f, transmute([]u8)text)
	os.sync(f)
	os.close(f)
	back, rerr := os.read_entire_file(path, context.allocator)
	defer crypto.zero_explicit(raw_data(back), len(back))
	if werr != nil || n != len(text) || rerr != nil || string(back) != text {die("newtpad-sign: %s was not written completely. Delete it and try again.", path)}
}

// The text of a new passphrase file, opened again before anybody trusts it.
seal_with_passphrase :: proc(seed: [32]u8, id, path: string) -> string {
	pass: [PASS_MAX]u8
	defer crypto.zero_explicit(&pass, size_of(pass))
	n := ask_new_passphrase(path, pass[:])
	text, err := key_seal_passphrase(seed, id, pass[:n], KEY_ARGON_FAST_TEST if in_fast_test() else KEY_ARGON)
	if err != .None {die("newtpad-sign: could not protect the key (%v). Nothing was written.", err)}
	k, ok := key_parse(text)
	if !ok {die("newtpad-sign: the protected key does not read back. Nothing was written.")}
	back, uerr := key_unlock(&k, pass[:n])
	if uerr != .None || back != seed {die("newtpad-sign: the protected key does not open again. Nothing was written.")}
	crypto.zero_explicit(&back, size_of(back))
	return text
}

new_seed :: proc() -> (seed, pub: [32]u8) {
	if !crypto.HAS_RAND_BYTES {die("newtpad-sign: no system entropy source")}
	crypto.rand_bytes(seed[:])
	ok: bool
	pub, ok = base.release_public_key(seed[:])
	if !ok {die("newtpad-sign: key derivation failed")}
	return
}

plain_key_text :: proc(seed: [32]u8, id := "") -> string {
	s := seed
	if id == "" {return strings.concatenate({base.release_hex_encode(s[:]), "\n"})}
	return strings.concatenate({id, " ", base.release_hex_encode(s[:]), "\n"})
}

// --- the commands ------------------------------------------------------------------------

KEYGEN_USAGE :: "usage: newtpad-sign keygen [--rotate]\n       newtpad-sign keygen --spare <file> [--passphrase]"

Keygen_Flags :: struct {
	rotate, allow_temp, spare, passphrase: bool,
	file:                                  string,
}

keygen_flags :: proc(args: []string, usage: string, may_spare: bool) -> (f: Keygen_Flags) {
	for i := 2; i < len(args); i += 1 {
		switch args[i] {
		case "--rotate":
			f.rotate = true
		case "--allow-temp":
			f.allow_temp = true
		case "--spare":
			if !may_spare || i + 1 >= len(args) || strings.has_prefix(args[i + 1], "--") {die(usage)}
			i += 1
			f.spare, f.file = true, args[i]
		case "--passphrase":
			f.passphrase = true
		case:
			die(usage)
		}
	}
	if f.passphrase && !f.spare || f.spare && f.rotate {die(usage)}
	if f.allow_temp && !in_test() {die("newtpad-sign: --allow-temp is for the tests, which set NEWTPAD_SIGN_TEST first. Nothing was done.")}
	return
}

keygen_refuse_temp :: proc(kp: string, allow_temp: bool) {
	if !allow_temp && path_in_temp(kp) {
		die("newtpad-sign: %s is in the temp folder, which Windows cleans. Refusing to put a key there.\nPoint the key path somewhere kept and backed up (tests: add --allow-temp).", kp)
	}
}

keygen_first :: proc(f: Keygen_Flags) {
	kp := key_path()
	keygen_refuse_temp(kp, f.allow_temp)
	if there := key_in_use(); os.exists(there) {die("newtpad-sign: %s already exists. Refusing to replace a release key.", there)}
	// The TRUSTED key is the one in release_pubkey.txt: every installed copy
	// carries it. Replacing it -- even when the private key file is gone --
	// means no installed copy accepts any later update.
	// Only on purpose, with --rotate.
	if pd, perr := os.read_entire_file(PUBKEY_FILE, context.allocator); perr == nil && strings.trim_space(string(pd)) != "none" {
		if !f.rotate {
			die("newtpad-sign: %s already holds a release key. Refusing to replace it.\nEvery installed copy trusts that key. If its private key is lost, use the spare, or find the backup.\nIf every key is lost: newtpad-sign keygen --rotate", PUBKEY_FILE)
		}
		fmt.eprintln("newtpad-sign: WARNING: --rotate replaces every trusted public key, the spare too.")
		fmt.eprintln("  Every copy installed with the old key will REFUSE every later update.")
		fmt.eprintln("  Their users must download the next version by hand.")
	}
	if !os.exists(PUBKEY_FILE) {die("newtpad-sign: run keygen from the repo root (%s not found)", PUBKEY_FILE)}
	if why := repository_refused(kp); why != "" {die("newtpad-sign: refusing to put a key at %s:\n%s.", kp, why)}
	seed, pub := new_seed()
	defer crypto.zero_explicit(&seed, size_of(seed))
	os.make_directory_all(filepath.dir(kp))
	write_new_key(kp, plain_key_text(seed))
	checked_add(pub)
	ks := base.Release_Keys{keys = {0 = pub}, n = 1}
	if !write_pubkeys(&ks) {
		die("newtpad-sign: wrote the private key to %s but could not write %s -- copy the public key by hand:\n%s", kp, PUBKEY_FILE, base.release_hex_encode(pub[:]))
	}
	fmt.printfln("private key: %s  (back this file up somewhere safe; never commit it)", kp)
	fmt.printfln("public key:  %s  (commit this file)", PUBKEY_FILE)
	fmt.printfln("             %s", base.release_hex_encode(pub[:]))
}

keygen_spare :: proc(f: Keygen_Flags) {
	path := f.file
	if full, err := filepath.abs(path, context.allocator); err == nil {path = full}
	keygen_refuse_temp(path, f.allow_temp)
	data, err := os.read_entire_file(PUBKEY_FILE, context.allocator)
	if err != nil {die("newtpad-sign: cannot read %s (run from the repo root)", PUBKEY_FILE)}
	if strings.trim_space(string(data)) == "none" {die("newtpad-sign: there is no first key yet. Run `newtpad-sign keygen` first.")}
	ks := read_pubkeys()
	if ks.n >= base.RELEASE_KEYS_MAX {die("newtpad-sign: %s already holds two keys. After a loss or a theft, take the bad one out first: newtpad-sign trust-only <the good key's file>", PUBKEY_FILE)}
	if os.exists(path) {die("newtpad-sign: %s already exists. Nothing was changed.", path)}
	if !os.is_dir(filepath.dir(path)) {die("newtpad-sign: there is no folder %s. Is the USB stick in this PC?", filepath.dir(path))}
	if why := spare_place_refused(path); why != "" {die("newtpad-sign: refusing to put the spare at %s:\n%s. Put it on a USB stick.", path, why)}

	seed, pub := new_seed()
	defer crypto.zero_explicit(&seed, size_of(seed))
	write_new_key(path, seal_with_passphrase(seed, "", path) if f.passphrase else plain_key_text(seed))
	checked_add(pub) // write_new_key read the file back
	// The private half first: a key that is trusted and that nobody has is worth nothing.
	ks.keys[ks.n] = pub
	ks.n += 1
	if !write_pubkeys(&ks) {die("newtpad-sign: made %s, but could not write %s. Add this as its second line by hand:\n%s", path, PUBKEY_FILE, base.release_hex_encode(pub[:]))}

	fmt.printfln("The spare key is in %s", path)
	fmt.printfln("Its public half %s... is now line 2 of %s. The first key did not change.", base.release_hex_encode(pub[:4]), PUBKEY_FILE)
	if same_drive(path, key_path()) {
		fmt.eprintln("newtpad-sign: WARNING: this is the drive of the first key. If the drive breaks or is stolen, both are gone. Move the file to a USB stick.")
	}
	fmt.println("What to do now:")
	fmt.printfln("  1. Test it:  build\\newtpad-sign.exe backup-check \"%s\"", path)
	fmt.printfln("  2. Commit %s. The next release tells every copy that installs it about the spare.", PUBKEY_FILE)
	fmt.println("  3. Take the stick out and keep it in another place than this PC.")
	if f.passphrase {
		fmt.println("  4. Write the passphrase on paper and keep it apart from the stick. Without it the file is worth nothing.")
	} else {
		fmt.println("  4. This file is NOT protected: whoever finds the stick can sign an update for every copy.")
	}
	fmt.println("Releases are still signed with the first key. You need the spare only when the first key is lost or stolen.")
}

keygen_cmd :: proc(args: []string) {
	f := keygen_flags(args, KEYGEN_USAGE, true)
	if f.spare {keygen_spare(f)} else {keygen_first(f)}
}

// Trust one key and no other: the thief's, or the lost one, goes. The person shows the
// key that stays, by its file, so the wrong line cannot be the one that is deleted.
trust_only_cmd :: proc(args: []string) {
	if len(args) != 3 {die("usage: newtpad-sign trust-only <the file of the key that stays>")}
	path := key_named(args[2])
	k, seed := key_open(path)
	crypto.zero_explicit(&seed, size_of(seed))
	if k.id != "" {die("newtpad-sign: %s is a license key, not a release key", path)}
	_, number := key_listed(&k)
	ks := read_pubkeys()
	if number == 0 {die("newtpad-sign: the key in %s is not trusted: it is not in %s. No installed copy would accept it. Nothing was changed.", path, PUBKEY_FILE)}
	if ks.n == 1 {
		fmt.printfln("ok: %s holds this key only. There is nothing to take out.", PUBKEY_FILE)
		return
	}
	gone := ks.keys[2 - number]
	ks = {keys = {0 = k.pub}, n = 1}
	if !write_pubkeys(&ks) {die("newtpad-sign: could not write %s", PUBKEY_FILE)}
	fmt.printfln("%s now trusts only the key in %s (%s...).", PUBKEY_FILE, path, key_short(&k))
	fmt.printfln("The key %s... is out: a copy that installs the next release never accepts it again.", base.release_hex_encode(gone[:4]))
	fmt.println("A copy that does not know the key that stays refuses that release, and must be downloaded by hand.")
	fmt.println("Go on with the next step of docs\\release-keys.md.")
}

sign_cmd :: proc(args: []string) {
	if len(args) < 3 {die("usage: newtpad-sign sign <exe> [<out>]")}
	exe, err := os.read_entire_file(args[2], context.allocator)
	if err != nil {die("newtpad-sign: cannot read %s", args[2])}
	out := strings.concatenate({args[2], ".sig"}) if len(args) < 4 else args[3]
	path := key_in_use()
	k, seed := key_open(path)
	defer crypto.zero_explicit(&seed, size_of(seed))
	if k.id != "" {die("newtpad-sign: %s is a license key, not a release key", path)}
	// Before anything is written: a file signed by a key that the build does not trust
	// is of no use to any copy.
	_, number := key_listed(&k)
	if number == 0 {die("newtpad-sign: the key in %s is not in %s. Every copy would refuse this release. Nothing was signed.", path, PUBKEY_FILE)}
	other_key_checked(k.pub, true)
	y, mo, d := time.date(time.now())
	version := read_version()
	file, ok := base.release_sign(seed[:], version, {y, int(mo), d}, exe, context.allocator)
	if !ok {die("newtpad-sign: signing failed")}
	if os.write_entire_file(out, transmute([]u8)file) != nil {die("newtpad-sign: could not write %s", out)}
	// Read back what landed and check it as the product will (against the keys
	// the build compiles in), as the version just below this one.
	back, rerr := os.read_entire_file(out, context.allocator)
	if rerr != nil {die("newtpad-sign: could not read back %s", out)}
	prev := version
	prev[2] -= 1
	if prev[2] < 0 {prev = {0, 0, 0}}
	v, _ := base.release_check(read_pubkeys(), true, back, exe, version, prev)
	if v != .Ok {die("newtpad-sign: wrote %s but it does NOT verify: %v (%s)", out, v, base.release_verdict_text(v))}
	fmt.printfln("signed %s as %d.%d.%d -> %s (verified)", args[2], version[0], version[1], version[2], out)
	if number == 2 {
		fmt.eprintln("newtpad-sign: NOTE: signed with the spare. A copy from before the spare was added refuses this release and must be downloaded by hand.")
	}
}

verify_cmd :: proc(args: []string) {
	if len(args) < 4 {die("usage: newtpad-sign verify <exe> <sig>")}
	exe, err := os.read_entire_file(args[2], context.allocator)
	if err != nil {die("newtpad-sign: cannot read %s", args[2])}
	sig, serr := os.read_entire_file(args[3], context.allocator)
	if serr != nil {die("newtpad-sign: cannot read %s", args[3])}
	m, mok := base.release_manifest_parse(sig)
	if !mok {die("newtpad-sign: %s: %s", args[3], base.release_verdict_text(.Bad_Format))}
	v, _ := base.release_check(read_pubkeys(), true, sig, exe, m.version, {0, 0, 0})
	if v != .Ok {die("newtpad-sign: %v: %s", v, base.release_verdict_text(v))}
	fmt.printfln("ok: %s is version %d.%d.%d, signed %04d-%02d-%02d", args[2], m.version[0], m.version[1], m.version[2], m.date[0], m.date[1], m.date[2])
}

check_cmd :: proc(args: []string) {
	USAGE :: "usage: newtpad-sign check [--license | <key file>] [--no-ask]"
	path := ""
	license, no_ask := false, false
	for a in args[2:] {
		switch {
		case a == "--license":
			license = true
		case a == "--no-ask":
			no_ask = true
		case strings.has_prefix(a, "--") || path != "":
			die(USAGE)
		case:
			path = a
		}
	}
	if license && path != "" {die(USAGE)}
	named := path != ""
	path = key_named(path) if named else key_in_use(license)
	k: Key_File
	if no_ask {
		k = key_read(path)
		if k.kind != .Passphrase {
			seed: [32]u8
			k, seed = key_open(path)
			crypto.zero_explicit(&seed, size_of(seed))
		}
	} else {
		seed: [32]u8
		k, seed = key_open(path)
		crypto.zero_explicit(&seed, size_of(seed))
	}
	if !named && (k.id != "") != license {die("newtpad-sign: %s is %s", path, "a license key, not a release key" if k.id != "" else "a release key, not a license key")}
	text, _ := key_listed(&k)
	if text == "" {die("newtpad-sign: the key in %s is not in %s -- a build with that list would refuse what it signs", path, key_list_file(&k))}
	if no_ask && k.id == "" {other_key_checked(k.pub, true)}
	if no_ask && k.kind == .Passphrase {
		if !console_can_ask() {die("newtpad-sign: %s needs its passphrase, and nobody can type it here. Open a PowerShell window yourself and run the release there.", path)}
		fmt.printfln("ok: %s says that it is %s. Its passphrase is asked for when it signs.", path, text)
		return
	}
	fmt.printfln("ok: %s is %s, %s...", path, text, key_short(&k))
	if k.id == "" {other_key_checked(k.pub, false)}
	if k.kind == .Plain {
		fmt.println("This file is not protected: whoever has it has the key.")
		return
	}
	// The one moment to say what to delete: the protected file has just been proved.
	plain := key_plain_name(path)
	if plain == "" || !os.exists(plain) {return}
	data, err := os.read_entire_file(plain, context.allocator)
	if err != nil {return}
	p, ok := key_parse(string(data))
	crypto.zero_explicit(raw_data(data), len(data))
	crypto.zero_explicit(&p.seed, size_of(p.seed))
	switch {
	case !ok || p.pub != k.pub:
		fmt.printfln("NOTE: %s is still the file in use, and it does not hold this key. Move it away.", plain)
	case p.kind == .Plain:
		fmt.println("The protected file works. The plain file is still there and still the one in use.")
		fmt.println("When your backup has passed backup-check, delete the plain file with this command:")
		fmt.printfln("  Remove-Item \"%s\"", plain)
	case:
		fmt.println("The protected file works. The file with the passphrase is still the one in use, and a release asks for it.")
		fmt.println("When another copy of it has passed backup-check, delete this one:")
		fmt.printfln("  Remove-Item \"%s\"", plain)
	}
}

backup_check_cmd :: proc(args: []string) {
	if len(args) != 3 {die("usage: newtpad-sign backup-check <file>")}
	path := key_named(args[2])
	k := key_read(path)
	if k.kind == .Windows {die("newtpad-sign: %s is not a backup. Windows protects it for this account on this PC: a new PC, a new Windows or a reset password cannot open it.\nMake one with a passphrase on a USB stick: build\\newtpad-sign.exe protect --passphrase --to \"X:\\newtpad-backup.key\"", path)}
	if path_same(path, key_in_use(k.id != "")) {die("newtpad-sign: %s is the key file itself, not a backup of it.", path)}
	seed: [32]u8
	k, seed = key_open(path)
	crypto.zero_explicit(&seed, size_of(seed))
	text, _ := key_listed(&k)
	if text == "" {die("newtpad-sign: %s opens, but its key (%s...) is not trusted: it is not in %s. It is no use as a backup.", path, key_short(&k), key_list_file(&k))}
	fmt.printfln("ok: this backup opens, and it is %s, %s...", text, key_short(&k))
	if k.kind == .Plain {fmt.println("It is not protected: whoever has this file has the key.")}
}

// What lies where a new protected file has to go.
@(private = "file")
In_The_Way :: enum u8 {
	Same, // opens, this key, this kind: there is nothing to do
	Other_Kind, // opens, this key, protected in another way
	Other_Key, // opens, and holds another key: never moved by this tool
	Dead, // does not open: after a password reset, cut off, a forgotten passphrase
}

@(private = "file")
in_the_way :: proc(path: string, pub: [32]u8, want: Key_Kind) -> In_The_Way {
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {die("newtpad-sign: cannot read %s, which is already there. Nothing was changed.", path)}
	k, ok := key_parse(string(data))
	if !ok {return .Dead}
	if k.kind == .Passphrase {
		if !console_can_ask() {die("newtpad-sign: there is already a file with a passphrase at %s, and nobody can type it here. Nothing was changed.", path)}
		console_say("There is already a file with a passphrase there. Does it still open?\r\n")
	}
	seed, uerr := key_try(&k, path)
	crypto.zero_explicit(&seed, size_of(seed))
	crypto.zero_explicit(&k.seed, size_of(k.seed))
	switch {
	case uerr == .No_Memory:
		die("newtpad-sign: not enough free memory to open %s. Nothing was changed.", path)
	case uerr != .None:
		return .Dead
	case k.pub != pub:
		return .Other_Key
	case k.kind != want:
		return .Other_Kind
	}
	return .Same
}

// Put the new file in its place. It is complete and read back before the old one moves, and
// no step replaces a file.
@(private = "file")
write_protected :: proc(out, text, keep: string) {
	part := strings.concatenate({out, ".part"}) // protected text only; one from a cut off run is worth nothing
	f, err := os.open(part, {.Write, .Create, .Trunc})
	if err != nil {die("newtpad-sign: could not write %s. Nothing was changed.", part)}
	n, werr := os.write(f, transmute([]u8)text)
	os.sync(f)
	os.close(f)
	back, rerr := os.read_entire_file(part, context.allocator)
	if werr != nil || n != len(text) || rerr != nil || string(back) != text {die("newtpad-sign: could not write %s completely. Is the disk full? Nothing was changed.", part)}
	move :: proc(from, to: string) -> bool {
		return bool(win.MoveFileExW(win.utf8_to_wstring(from), win.utf8_to_wstring(to), win.MOVEFILE_WRITE_THROUGH)) // no REPLACE_EXISTING
	}
	if keep != "" && !move(out, keep) {die("newtpad-sign: could not rename %s. Nothing was changed.", out)}
	if !move(part, out) {
		if keep != "" {move(keep, out)}
		die("newtpad-sign: could not put the new file at %s. Nothing was changed.", out)
	}
}

protect_cmd :: proc(args: []string) {
	USAGE :: "usage: newtpad-sign protect --windows [--license | <key file>] [--to <new file>]\n       newtpad-sign protect --passphrase [--license | <key file>] [--to <new file>]\n--windows: opens by itself, for your Windows account on this PC only.\n--passphrase: opens anywhere, for a person who types the passphrase."
	path, to := "", ""
	windows, passphrase, license := false, false, false
	for i := 2; i < len(args); i += 1 {
		a := args[i]
		switch {
		case a == "--windows":
			windows = true
		case a == "--passphrase":
			passphrase = true
		case a == "--license":
			license = true
		case a == "--to":
			i += 1
			if i >= len(args) || to != "" || args[i] == "" || strings.has_prefix(args[i], "--") {die(USAGE)}
			to = args[i]
		case strings.has_prefix(a, "--") || path != "":
			die(USAGE)
		case:
			path = a
		}
	}
	if windows == passphrase || license && path != "" {die(USAGE)}
	want := Key_Kind.Windows if windows else Key_Kind.Passphrase
	path = key_in_use(license) if path == "" else key_named(path)
	out := to
	if to != "" {
		if full, err := filepath.abs(to, context.allocator); err == nil {out = full}
		if !os.is_dir(filepath.dir(out)) {die("newtpad-sign: there is no folder %s. Is the USB stick in this PC?", filepath.dir(out))}
		if why := repository_refused(out); why != "" {die("newtpad-sign: refusing to put a key at %s:\n%s.", out, why)}
	} else {
		plain := key_plain_name(path)
		out = key_protected_name(path if plain == "" else plain)
	}
	itself := path_same(path, out)

	k, seed := key_open(path)
	defer crypto.zero_explicit(&seed, size_of(seed))
	if itself && k.kind == .Plain {die("newtpad-sign: %s is the plain key itself. Give the new file another name. Nothing was changed.", out)}
	if k.kind == want && (itself || to == "") {
		fmt.printfln("ok: %s is protected in this way already, and it opens. Nothing was changed.", path)
		return
	}
	keep, note := "", ""
	if itself {
		keep, note = key_kept_name(out, os.exists), "The old file still opens. It is kept as"
	} else if os.exists(out) {
		switch in_the_way(out, k.pub, want) {
		case .Same:
			fmt.printfln("ok: %s is there already, it opens, and it holds this key. Nothing was changed.", out)
			return
		case .Other_Key:
			die("newtpad-sign: %s is there already. It opens, and it holds another key. Nothing was changed.\nIf you do not need it, move it away yourself, then run this command again.", out)
		case .Other_Kind:
			keep, note = key_kept_name(out, os.exists), "The file that was there still opens. It is kept as"
		case .Dead:
			keep, note = key_kept_name(out, os.exists), "The file that was there does not open any more. It is kept as"
		}
	}

	text: string
	if passphrase {
		text = seal_with_passphrase(seed, k.id, out)
	} else {
		err: Key_Error
		text, err = key_seal_windows(seed, k.id)
		if err != .None {die("newtpad-sign: Windows could not protect the key (%v). Nothing was written.", err)}
		p, ok := key_parse(text)
		if !ok {die("newtpad-sign: the protected key does not read back. Nothing was written.")}
		back, uerr := key_unlock(&p)
		if uerr != .None || back != seed {die("newtpad-sign: the protected key does not open again. Nothing was written.")}
		crypto.zero_explicit(&back, size_of(back))
	}
	write_protected(out, text, keep)
	fmt.printfln("Made %s", out)
	if keep != "" {fmt.printfln("%s %s", note, keep)}
	if windows {
		fmt.println("Only your Windows account on this PC can open it. It is not a backup: a new PC, a new")
		fmt.println("Windows or a reset password cannot open it.")
	} else {
		fmt.println("It opens anywhere, with the passphrase. Nobody can open it without the passphrase.")
		if to != "" && same_drive(out, path) {fmt.println("NOTE: this is the drive of the key itself. If the drive breaks or is stolen, both are gone.")}
	}
	if plain := key_plain_name(out); plain != "" && os.exists(plain) {
		fmt.println("The other file is still there and still the one in use. Do not delete it yet:")
		fmt.printfln("  %s", plain)
	}
	fmt.println("Test the new file now:")
	fmt.printfln("  build\\newtpad-sign.exe %s \"%s\"", "backup-check" if passphrase && to != "" else "check", out)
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
	test_guard()
	args := wide_args()
	if len(args) < 2 {die("usage: newtpad-sign keygen | keygen --spare <file> | trust-only <file> | protect --windows|--passphrase | check | backup-check <file> | sign <exe> [<out>] | verify <exe> <sig> | license-keygen | license --name N --order O | license --renews <file> --order O | license-verify <file> | revoked-lint <file>")}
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
		keygen_cmd(args)
	case "trust-only":
		trust_only_cmd(args)
	case "protect":
		protect_cmd(args)
	case "sign":
		sign_cmd(args)
	case "verify":
		verify_cmd(args)
	case "check":
		check_cmd(args)
	case "backup-check":
		backup_check_cmd(args)
	case:
		die("newtpad-sign: unknown command %q", args[1])
	}
}
