// Where the key files are, and where a key may not be put.
package main

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import win "core:sys/windows"
import "core:time"
import base "src:base"

// --- the tests -------------------------------------------------------------------------

// NEWTPAD_SIGN_TEST marks a run as a test. "fast": a passphrase costs little, for a test
// that types hundreds of them.
in_fast_test :: proc() -> bool {return os.get_env("NEWTPAD_SIGN_TEST", context.temp_allocator) == "fast"}
in_test :: proc() -> bool {return os.get_env("NEWTPAD_SIGN_TEST", context.temp_allocator) != ""}

// A test must never reach a real key, also when it forgets a variable: the default is the
// real folder. So a marked run does nothing at all unless each variable that can name a
// key is set, and lies in the temp folder.
test_guard :: proc() {
	if !in_test() {return}
	for name in ([]string{"NEWTPAD_RELEASE_KEY", "NEWTPAD_LICENSE_KEY", "USERPROFILE"}) {
		v := os.get_env(name, context.temp_allocator)
		if v == "" || !path_in_temp(v) {die("newtpad-sign: a test (NEWTPAD_SIGN_TEST) must first set %s to a path in the temp folder. Nothing was done.", name)}
	}
}

// --- the key files -----------------------------------------------------------------------

RELEASE_KEY_VAR :: "NEWTPAD_RELEASE_KEY"
LICENSE_KEY_VAR :: "NEWTPAD_LICENSE_KEY"

release_folder :: proc() -> string {
	home := os.get_env("USERPROFILE", context.allocator)
	if home == "" {return ""}
	p, _ := filepath.join({home, ".newtpad-release"}, context.allocator)
	return p
}

// The path that the variable names, else the file in the release folder. It says nothing
// about whether a file is there.
key_path :: proc(license := false) -> string {
	name := LICENSE_KEY_VAR if license else RELEASE_KEY_VAR
	if p := os.get_env(name, context.allocator); p != "" {return p}
	dir := release_folder()
	if dir == "" {die("newtpad-sign: USERPROFILE is not set; set %s to the key file's path", name)}
	p, _ := filepath.join({dir, "license-ed25519.key" if license else "release-ed25519.key"}, context.allocator)
	return p
}

// The key file in use: the one above, or, when it is gone, the protected one beside it.
// So deleting the plain file is all that a person does after `protect`.
key_in_use :: proc(license := false) -> string {
	p := key_path(license)
	if os.exists(p) {return p}
	if q := key_protected_name(p); os.exists(q) {return q}
	return p
}

// The file that a person names. After `protect` and the deletion of the plain file, only
// x.protected.key is left of x.key: the old name still finds it, and it is said.
key_named :: proc(path: string) -> string {
	if os.exists(path) {return path}
	if q := key_protected_name(path); os.exists(q) {
		fmt.eprintfln("newtpad-sign: %s is not there; using %s", path, q)
		return q
	}
	return path
}

// --- which public halves were checked against their key file on this PC --------------------
//
// A public half in release_pubkey.txt with one wrong digit is a spare that nobody has. Only
// its key file can tell. So each time a release key opens here, its PUBLIC half and the day
// go into this list, and a release refuses a trusted key that is not in it. It guards
// against a mistake, not against an attack: nothing here is secret or signed.

CHECKED_FILE :: "checked-public-keys.txt"

@(private = "file")
checked_path :: proc() -> string {
	dir := release_folder()
	if dir == "" {return ""}
	p, _ := filepath.join({dir, CHECKED_FILE}, context.allocator)
	return p
}

// The day this public half was last checked here, "" for never.
checked_on :: proc(pub: [32]u8) -> (day: string) {
	data, err := os.read_entire_file(checked_path(), context.allocator)
	if err != nil {return ""}
	p := pub
	want := base.release_hex_encode(p[:])
	rest := string(data)
	for line in strings.split_lines_iterator(&rest) {
		w := strings.fields(line, context.temp_allocator)
		if len(w) == 2 && w[0] == want {day = w[1]}
	}
	return
}

checked_add :: proc(pub: [32]u8) {
	path := checked_path()
	if path == "" {return}
	y, mo, d := time.date(time.now())
	today := fmt.tprintf("%04d-%02d-%02d", y, int(mo), d)
	if checked_on(pub) == today {return}
	p := pub
	old, _ := os.read_entire_file(path, context.allocator)
	os.make_directory_all(filepath.dir(path))
	text := strings.concatenate({string(old), base.release_hex_encode(p[:]), " ", today, "\n"})
	if os.write_entire_file(path, transmute([]u8)text) != nil {
		fmt.eprintfln("newtpad-sign: NOTE: could not write %s, so a later release may ask for this check again.", path)
	}
}

// --- where a key may be put ----------------------------------------------------------------

// A path to compare: absolute, "\", lower case, no "\" at the end. The root of a drive
// keeps it: "x:" alone is the folder that Windows remembers for that drive.
@(private = "file")
path_plain :: proc(s: string) -> string {
	fwd, _ := strings.replace_all(s, "/", "\\", context.temp_allocator)
	full, err := filepath.abs(fwd, context.temp_allocator)
	p := strings.to_lower(strings.trim_right(full if err == nil else fwd, "\\"), context.temp_allocator)
	if len(p) == 2 && p[1] == ':' {p = strings.concatenate({p, "\\"}, context.temp_allocator)}
	return p
}

// The same, with links, short names and substituted drives resolved by Windows; for a
// path that is not there, path_plain. Nothing is read: the handle has no access rights.
@(private = "file")
path_real :: proc(s: string) -> string {
	h := win.CreateFileW(win.utf8_to_wstring(path_plain(s)), 0, win.FILE_SHARE_READ | win.FILE_SHARE_WRITE | win.FILE_SHARE_DELETE, nil, win.OPEN_EXISTING, win.FILE_FLAG_BACKUP_SEMANTICS, nil)
	if h == win.INVALID_HANDLE_VALUE {return path_plain(s)}
	defer win.CloseHandle(h)
	buf: [2048]u16
	n := win.GetFinalPathNameByHandleW(h, cstring16(&buf[0]), len(buf), 0)
	if n == 0 || n >= len(buf) {return path_plain(s)}
	t, _ := win.utf16_to_utf8(buf[:n], context.temp_allocator)
	if strings.has_prefix(t, "\\\\?\\UNC\\") {return path_plain(strings.concatenate({"\\\\", t[8:]}, context.temp_allocator))}
	return path_plain(strings.trim_prefix(t, "\\\\?\\"))
}

path_same :: proc(a, b: string) -> bool {return path_real(a) == path_real(b)}

@(private = "file")
path_under :: proc(p, dir: string) -> bool {
	return dir != "" && (p == dir || strings.has_prefix(p, strings.concatenate({strings.trim_right(dir, "\\"), "\\"}, context.temp_allocator)))
}

// Whether `path` is inside %TEMP% / %TMP%. A key made there is lost to the next
// clean-up, and every key it signed can then never be renewed: keygen refuses it
// unless --allow-temp (the tests) says so.
path_in_temp :: proc(path: string) -> bool {
	for name in ([]string{"TEMP", "TMP"}) {
		t := os.get_env(name, context.temp_allocator)
		if t != "" && path_under(path_plain(path), path_plain(t)) {return true}
	}
	return false
}

// Why a spare key may not be put at `path`; "" when it may. Its folder exists.
spare_place_refused :: proc(path: string) -> string {
	dir := path_real(filepath.dir(path))
	for f in ([]string{release_folder(), filepath.dir(key_path())}) {
		if f != "" && (path_under(dir, path_real(f)) || path_under(path_plain(path), path_plain(f))) {
			return "that is the release folder, where the first key is. One lost disk or one thief would take both keys"
		}
	}
	return repository_refused(path)
}

// Why no private key may be at `path`: a folder above it is a git checkout.
repository_refused :: proc(path: string) -> string {
	for at := path_real(filepath.dir(path)); at != ""; {
		git, _ := filepath.join({at, ".git"}, context.temp_allocator)
		if os.exists(git) {return "that is inside a repository (there is a .git). A key could be committed and published from there"}
		up := filepath.dir(at)
		if up == at {break}
		at = up
	}
	return ""
}

// The spare on the disk of the first key: allowed, and worth a warning.
same_drive :: proc(a, b: string) -> bool {
	x, y := path_real(filepath.dir(a)), path_real(filepath.dir(b))
	return len(x) > 1 && len(y) > 1 && x[1] == ':' && x[:2] == y[:2]
}
