// newtpad-sign's license commands. See main.odin's header.
package main

import "core:crypto"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:time"
import base "src:base"

LICENSE_PUBKEY_FILE :: "src\\program\\license_pubkey.txt"
LICENSE_REVOKED_FILE :: "src\\program\\license_revoked.txt"

// The public file's text and the keys it trusts. A file that is not "none" and
// trusts no key is damaged: stop, a person fixes it.
license_read_pubkeys :: proc() -> (text: string, ks: base.License_Keys) {
	data, err := os.read_entire_file(LICENSE_PUBKEY_FILE, context.allocator)
	if err != nil {die("newtpad-sign: cannot read %s (run from the repo root)", LICENSE_PUBKEY_FILE)}
	text = string(data)
	ks = base.license_keys_parse(text)
	if ks.n == 0 && license_file_has_lines(text) {die("newtpad-sign: %s does not parse. Fix it by hand: one \"<key-id> <64 hex>\" per line.", LICENSE_PUBKEY_FILE)}
	return
}

// Anything but comments, blank lines and "none".
license_file_has_lines :: proc(text: string) -> bool {
	for line in strings.split_lines(text, context.temp_allocator) {
		t := strings.trim_space(line)
		if t != "" && t[0] != '#' && t != "none" {return true}
	}
	return false
}

license_read_revoked :: proc() -> string {
	data, err := os.read_entire_file(LICENSE_REVOKED_FILE, context.allocator)
	if err != nil {die("newtpad-sign: cannot read %s (run from the repo root)", LICENSE_REVOKED_FILE)}
	return string(data)
}

license_keygen :: proc(args: []string) {
	f := keygen_flags(args, "usage: newtpad-sign license-keygen [--rotate]", false)
	rotate := f.rotate
	kp := key_path(true)
	keygen_refuse_temp(kp, f.allow_temp)
	if there := key_in_use(true); os.exists(there) {die("newtpad-sign: %s already exists. Refusing to replace a license key.\nTo rotate, move that file somewhere safe first, then run: newtpad-sign license-keygen --rotate", there)}
	text, ks := license_read_pubkeys()
	if ks.n > 0 && !rotate {
		die("newtpad-sign: %s already trusts a license key. Refusing to add another.\nIf its private key is lost, find the backup: every license sold was signed by it.\nTo add a new key anyway: newtpad-sign license-keygen --rotate", LICENSE_PUBKEY_FILE)
	}
	// The next ID: k1, or one more than the highest kN.
	next := 1
	for i in 0 ..< ks.n {
		id := string(ks.keys[i].id[:ks.keys[i].id_len])
		if len(id) > 1 && id[0] == 'k' {
			if n, ok := strconv.parse_int(id[1:]); ok && n >= next {next = n + 1}
		}
	}
	id := fmt.aprintf("k%d", next)
	seed, pub := new_seed()
	defer crypto.zero_explicit(&seed, size_of(seed))
	os.make_directory_all(filepath.dir(kp))
	write_new_key(kp, plain_key_text(seed, id))
	line := strings.concatenate({id, " ", base.release_hex_encode(pub[:]), "\n"})
	out: string
	if ks.n == 0 {
		out = strings.concatenate({"# Newtpad license public keys: \"<key-id> <64 hex>\", one per line.\n# Written by `newtpad-sign license-keygen`. A license signed by a key listed here is accepted.\n", line})
	} else {
		sep := "" if strings.has_suffix(text, "\n") else "\n"
		out = strings.concatenate({text, sep, line})
	}
	if os.write_entire_file(LICENSE_PUBKEY_FILE, transmute([]u8)out) != nil {
		die("newtpad-sign: wrote the private key to %s but could not write %s -- add this line by hand:\n%s", kp, LICENSE_PUBKEY_FILE, line)
	}
	if rotate && ks.n > 0 {
		fmt.eprintln("newtpad-sign: --rotate ADDED a license key. The old keys stay trusted, so every license sold still works.")
		fmt.eprintln("  To withdraw every license an old key signed (it leaked), delete its line from the public file.")
	}
	fmt.printfln("license key %s", id)
	fmt.printfln("private key: %s  (back this file up somewhere safe; never commit it)", kp)
	fmt.printfln("public key:  %s  (commit this file)", LICENSE_PUBKEY_FILE)
}

@(private = "file")
license_date_arg :: proc(s: string) -> [3]int {
	d, ok := base.license_date_parse(s)
	if !ok {die("newtpad-sign: --date %q is not a date (YYYY-MM-DD)", s)}
	return d
}

LICENSE_USAGE :: "usage: newtpad-sign license --name \"Jane Example\" --order txn_123 [--org \"Acme Corp\"] [--seats N] [--date YYYY-MM-DD] [--years 3]\n       newtpad-sign license --renews <old key file> --order txn_456 [--date YYYY-MM-DD] [--years 3] [--yes]"

license_issue :: proc(args: []string) {
	name, order, date, org, renews: string
	yes := false
	seats := 0 // no seats line: one seat
	years := base.LICENSE_YEARS
	i := 2
	for i < len(args) {
		if args[i] == "--yes" {
			yes = true
			i += 1
			continue
		}
		if i + 1 >= len(args) {die("newtpad-sign: %s needs a value", args[i])}
		v := args[i + 1]
		switch args[i] {
		case "--name":
			name = v
		case "--order":
			order = v
		case "--date":
			date = v
		case "--renews":
			renews = v
		case "--years":
			n, ok := strconv.parse_int(v)
			if !ok || n < 1 || n > 10 {die("newtpad-sign: --years is 1 to 10")}
			years = n
		case "--org":
			if v == "" {die("newtpad-sign: --org needs a name")}
			org = v
		case "--seats":
			// Digits only: the key's own rule (1 to 1000000, no sign, no leading zero).
			n, ok := strconv.parse_int(v, 10)
			if !ok || n < 1 || n > base.LICENSE_SEATS_MAX || v[0] < '1' || v[0] > '9' {die("newtpad-sign: --seats is 1 to %d", base.LICENSE_SEATS_MAX)}
			seats = n
		case:
			die(LICENSE_USAGE)
		}
		i += 2
	}
	if order == "" || (name == "" && renews == "") || (yes && renews == "") {die(LICENSE_USAGE)}
	issued: [3]int
	if date != "" {
		issued = license_date_arg(date)
	} else {
		y, mo, d := time.date(time.now())
		issued = {y, int(mo), d}
	}
	until := base.license_until_for(issued, years)
	_, ks := license_read_pubkeys()
	revoked := license_read_revoked()
	old: base.License
	if renews != "" {
		data, err := os.read_entire_file(renews, context.allocator)
		if err != nil {die("newtpad-sign: cannot read %s", renews)}
		v: base.License_Verdict
		// The product's own check: a forged, changed or refunded key is not renewed.
		v, old = base.license_check(&ks, revoked, string(data))
		if v != .Ok {die("newtpad-sign: the old key in %s is refused: %v. Nothing was signed.", renews, v)}
		if order == base.license_order(&old) {die("newtpad-sign: --order %s is the order of the old key. A renewal is an order of its own.", order)}
		if base.license_date_cmp(issued, old.issued) < 0 {die("newtpad-sign: the renewal day is before the day the old key was issued. Check --date.")}
		if name == "" {name = strings.clone(base.license_name(&old))}
		if org == "" {org = strings.clone(base.license_org(&old))}
		if seats == 0 {seats = old.seats}
		until = base.license_renew_until(issued, old.until, years)
	}
	// Stricter than the parser: only the vendor signs, so this is the gate.
	if why := base.license_signer_text_refused(name, true); why != "" {die("newtpad-sign: --name refused: %s", why)}
	if why := base.license_signer_text_refused(org, false); why != "" {die("newtpad-sign: --org refused: %s", why)}
	if renews != "" {
		renewal_show(&old, name, org, seats, order, issued, until, years)
		if !yes {
			fmt.eprintln("Nothing is signed yet. Check it, then run the same command again with --yes at the end.")
			return
		}
	}
	path := key_in_use(true)
	k, seed := key_open(path)
	defer crypto.zero_explicit(&seed, size_of(seed))
	id := k.id
	if id == "" {die("newtpad-sign: %s is a release key, not a license key", path)}
	// The key file's key must be one this build trusts, or the block is useless.
	if listed, _ := key_listed(&k); listed == "" {die("newtpad-sign: the key file's key %q is not in %s with the same public key -- a build would refuse what it signs", id, LICENSE_PUBKEY_FILE)}
	l, ok := base.license_sign(seed[:], id, name, order, issued, until, org, seats)
	if !ok {die("newtpad-sign: a field is not allowed. The name and the org: 1 to 70 bytes, no control characters. The order: 1 to 64 of A-Z a-z 0-9 _ - . :")}
	block := base.license_block(&l)
	// Checked as the product checks it, before it is printed.
	v, back := base.license_check(&ks, revoked, block)
	if v != .Ok {die("newtpad-sign: the signed block does NOT check: %v", v)}
	if base.license_name(&back) != base.license_name(&l) || base.license_org(&back) != base.license_org(&l) || back.seats != seats || back.until != until {die("newtpad-sign: the block does not read back")}
	fmt.print(block)
}

// What a renewal gives, before it is signed. On standard error: standard output is the
// key that goes to the buyer.
@(private = "file")
renewal_show :: proc(old: ^base.License, name, org: string, seats: int, order: string, issued, until: [3]int, years: int) {
	a, b, c, d: [10]u8
	early := base.license_date_cmp(old.until, issued) > 0
	fmt.eprintln("RENEWAL")
	fmt.eprintfln("  name           %s", name)
	if org != "" {fmt.eprintfln("  organization   %s", org)}
	if seats != 0 {fmt.eprintfln("  seats          %d", seats)}
	fmt.eprintfln("  old key        order %s, issued %s, updates until %s", base.license_order(old), base.license_date_text(old.issued, a[:]), base.license_date_text(old.until, b[:]))
	fmt.eprintfln("  new key        order %s, issued %s, updates until %s", order, base.license_date_text(issued, c[:]), base.license_date_text(until, d[:]))
	fmt.eprintfln("  counted        %d year%s from the %s", years, "" if years == 1 else "s", "last day of the old key, because that is later than the renewal day" if early else "renewal day, because the old key has no day left after it")
}

// revoked-lint <file>: every line not a comment or blank must be EXACTLY
// "order <id>" or "key <key-id>". The product ignores any other line (a typo
// must not withdraw every key), so a typo would silently revoke nothing: this
// refuses it before a release.
license_revoked_lint_cmd :: proc(args: []string) {
	if len(args) != 3 {die("usage: newtpad-sign revoked-lint <file>")}
	data, err := os.read_entire_file(args[2], context.allocator)
	if err != nil {die("newtpad-sign: cannot read %s", args[2])}
	if n := base.license_revoked_lint(string(data)); n > 0 {
		die("newtpad-sign: %s line %d is not \"order <id>\" or \"key <key-id>\" (one space, nothing else). Fix it: the product would ignore it.", args[2], n)
	}
	fmt.printfln("ok: %s", args[2])
}

license_verify :: proc(args: []string) {
	if len(args) < 3 {die("usage: newtpad-sign license-verify <file>")}
	data, err := os.read_entire_file(args[2], context.allocator)
	if err != nil {die("newtpad-sign: cannot read %s", args[2])}
	_, ks := license_read_pubkeys()
	v, l := base.license_check(&ks, license_read_revoked(), string(data))
	if v != .Ok {die("newtpad-sign: %v", v)}
	ib, ub: [10]u8
	fmt.printf("ok: key %s, name %q", base.license_key_id(&l), base.license_name(&l))
	if base.license_org(&l) != "" {fmt.printf(", org %q", base.license_org(&l))}
	if l.seats != 0 {fmt.printf(", seats %d", l.seats)}
	fmt.printfln(", order %s, issued %s, updates until %s", base.license_order(&l), base.license_date_text(l.issued, ib[:]), base.license_date_text(l.until, ub[:]))
}
