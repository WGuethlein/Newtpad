// The private key files of newtpad-sign: the three kinds, and how each one opens.
//
//   plain        64 hex characters (a release key), or "k1 <64 hex>" (a license key).
//                Whoever can read the file has the key.
//   windows      encrypted by Windows for one account on one PC (DPAPI, current user).
//                Opens with no question. It is never a backup.
//   passphrase   encrypted with a passphrase: Argon2id, then XChaCha20-Poly1305.
//                Opens anywhere, for a person who types it.
//
// A protected file is text, LF or CRLF:
//
//     newtpad-protected-key 1
//     kind passphrase
//     key release                    (or: key license k1)
//     public <64 hex>
//     argon2id memory-kib 262144 passes 3 lanes 4
//     salt <32 hex>
//     nonce <48 hex>
//     data <hex: the 32-byte private key, encrypted, and its tag>
//
// A windows one has no argon2id, salt and nonce lines. Every line before "data" is
// plain to read and AUTHENTICATED: it goes into the encryption as associated data (or
// as DPAPI's entropy), so a file with a changed line does not open.
//
// Nothing here prints. What a person is told is in main.odin and console.odin.
package main

import "core:crypto"
import "core:crypto/argon2id"
import "core:crypto/chacha20poly1305"
import "core:fmt"
import "core:strconv"
import "core:strings"
import win "core:sys/windows"
import base "src:base"

KEY_FORMAT_LINE :: "newtpad-protected-key 1"
KEY_FILE_MAX :: 16 * 1024
KEY_SALT :: 16
KEY_NONCE :: chacha20poly1305.XIV_SIZE
KEY_TAG :: chacha20poly1305.TAG_SIZE

// 256 MB, three times, four lanes: four times the memory of RFC 9106's second
// recommended set, about two seconds here. It is the price of every guess at a stolen
// file. The values are in each file, so they can change later.
KEY_ARGON :: argon2id.Parameters{memory_size = 256 * 1024, passes = 3, parallelism = 4}
KEY_ARGON_FAST_TEST :: argon2id.Parameters{memory_size = 1024, passes = 1, parallelism = 1} // only with test_guard's rules
// The most a file may ask for: the library takes any number and would eat the PC.
KEY_ARGON_MEMORY_MAX :: 2 * 1024 * 1024
KEY_ARGON_PASSES_MAX :: 64
KEY_ARGON_LANES_MAX :: 16

Key_Kind :: enum u8 {
	Plain,
	Windows,
	Passphrase,
}

Key_Error :: enum u8 {
	None,
	Not_Opened, // a wrong passphrase, or a changed file: they look the same
	Windows_Refused, // another account, another PC, or a changed file
	No_Memory,
	Wrong_Key, // it opened, and holds another key than its "public" line says
}

Key_File :: struct {
	kind:   Key_Kind,
	id:     string, // the license key's ID; "" for a release key
	pub:    [32]u8,
	seed:   [32]u8, // a plain file only: the private key
	header: string, // a protected file: the lines before "data", LF ends
	argon:  argon2id.Parameters,
	salt:   [KEY_SALT]u8,
	nonce:  [KEY_NONCE]u8,
	data:   []u8,
}

// Read the text of a key file of any kind. Everything it returns is its own memory.
key_parse :: proc(text: string, allocator := context.allocator) -> (k: Key_File, ok: bool) {
	if len(text) == 0 || len(text) > KEY_FILE_MAX {return {}, false}
	t := strings.trim_space(text)
	if !strings.has_prefix(t, KEY_FORMAT_LINE) {
		hex := t
		if sp := strings.index_byte(t, ' '); sp >= 0 {
			if !key_id_valid(t[:sp]) {return {}, false}
			k.id = strings.clone(t[:sp], allocator)
			hex = strings.trim_space(t[sp + 1:])
		}
		if !base.release_hex_decode(hex, k.seed[:]) {return {}, false}
		k.pub, ok = base.release_public_key(k.seed[:])
		return k, ok
	}

	// The lines, in this order and no other.
	value :: proc(rest: ^string, name: string) -> (v: string, ok: bool) {
		line := strings.split_lines_iterator(rest) or_return
		line = strings.trim_right(line, " \t")
		if !strings.has_prefix(line, name) {return "", false}
		return line[len(name):], true
	}
	rest := t
	if line, _ := value(&rest, KEY_FORMAT_LINE); line != "" {return {}, false}
	kind := value(&rest, "kind ") or_return
	switch kind {
	case "windows":
		k.kind = .Windows
	case "passphrase":
		k.kind = .Passphrase
	case:
		return {}, false
	}
	what := value(&rest, "key ") or_return
	if what != "release" {
		if !strings.has_prefix(what, "license ") || !key_id_valid(what[8:]) {return {}, false}
		k.id = strings.clone(what[8:], allocator)
	}
	pub := value(&rest, "public ") or_return
	if !base.release_hex_decode(pub, k.pub[:]) {return {}, false}
	if k.kind == .Passphrase {
		a := value(&rest, "argon2id memory-kib ") or_return
		k.argon = key_argon_parse(a) or_return
		salt := value(&rest, "salt ") or_return
		nonce := value(&rest, "nonce ") or_return
		if !base.release_hex_decode(salt, k.salt[:]) || !base.release_hex_decode(nonce, k.nonce[:]) {return {}, false}
	}
	data := value(&rest, "data ") or_return
	if strings.trim_space(rest) != "" || len(data) % 2 != 0 || len(data) < 2 {return {}, false}
	k.data = make([]u8, len(data) / 2, allocator)
	if !base.release_hex_decode(data, k.data) {return {}, false}
	if k.kind == .Passphrase && len(k.data) != 32 + KEY_TAG {return {}, false}
	k.header = key_header(&k, allocator)
	return k, true
}

key_id_valid :: proc(s: string) -> bool {
	if len(s) < 1 || len(s) > base.LICENSE_KEY_ID_MAX {return false}
	for i in 0 ..< len(s) {
		if !((s[i] >= 'a' && s[i] <= 'z') || (s[i] >= '0' && s[i] <= '9')) {return false}
	}
	return true
}

// "262144 passes 3 lanes 4"
@(private = "file")
key_argon_parse :: proc(s: string) -> (p: argon2id.Parameters, ok: bool) {
	w := strings.fields(s, context.temp_allocator)
	if len(w) != 5 || w[1] != "passes" || w[3] != "lanes" {return {}, false}
	m := strconv.parse_uint(w[0], 10) or_return
	t := strconv.parse_uint(w[2], 10) or_return
	l := strconv.parse_uint(w[4], 10) or_return
	if l < 1 || l > KEY_ARGON_LANES_MAX || t < 1 || t > KEY_ARGON_PASSES_MAX || m < 8 * l || m > KEY_ARGON_MEMORY_MAX {return {}, false}
	return {memory_size = u32(m), passes = u32(t), parallelism = u32(l)}, true
}

// The lines before "data", as they are written and as they are authenticated.
@(private = "file")
key_header :: proc(k: ^Key_File, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	strings.write_string(&b, KEY_FORMAT_LINE + "\nkind ")
	strings.write_string(&b, "windows" if k.kind == .Windows else "passphrase")
	strings.write_string(&b, "\nkey release" if k.id == "" else "\nkey license ")
	strings.write_string(&b, k.id)
	strings.write_string(&b, "\npublic ")
	strings.write_string(&b, base.release_hex_encode(k.pub[:]))
	if k.kind == .Passphrase {
		fmt.sbprintf(&b, "\nargon2id memory-kib %d passes %d lanes %d", k.argon.memory_size, k.argon.passes, k.argon.parallelism)
		strings.write_string(&b, "\nsalt ")
		strings.write_string(&b, base.release_hex_encode(k.salt[:]))
		strings.write_string(&b, "\nnonce ")
		strings.write_string(&b, base.release_hex_encode(k.nonce[:]))
	}
	strings.write_byte(&b, '\n')
	return strings.to_string(b)
}

// The whole file for a header and its encrypted key.
@(private = "file")
key_text :: proc(k: ^Key_File, allocator := context.allocator) -> string {
	return strings.concatenate({k.header, "data ", base.release_hex_encode(k.data), "\n"}, allocator)
}

// --- a passphrase --------------------------------------------------------------------

@(private = "file")
key_from_passphrase :: proc(k: ^Key_File, pass: []u8, key: []u8) -> bool {
	p := k.argon
	return argon2id.derive(&p, pass, k.salt[:], key) == nil
}

// The text of a passphrase file for this private key. The salt and the nonce are new
// ones, unless a test gives them.
key_seal_passphrase :: proc(seed: [32]u8, id: string, pass: []u8, argon := KEY_ARGON, fixed: ^[KEY_SALT + KEY_NONCE]u8 = nil, allocator := context.allocator) -> (text: string, err: Key_Error) {
	s := seed
	defer crypto.zero_explicit(&s, size_of(s))
	k := Key_File{kind = .Passphrase, id = id, argon = argon}
	ok: bool
	k.pub, ok = base.release_public_key(s[:])
	if !ok {return "", .Wrong_Key}
	if fixed != nil {
		copy(k.salt[:], fixed[:KEY_SALT])
		copy(k.nonce[:], fixed[KEY_SALT:])
	} else {
		crypto.rand_bytes(k.salt[:])
		crypto.rand_bytes(k.nonce[:])
	}
	k.header = key_header(&k, context.temp_allocator)
	key: [chacha20poly1305.KEY_SIZE]u8
	defer crypto.zero_explicit(&key, size_of(key))
	if !key_from_passphrase(&k, pass, key[:]) {return "", .No_Memory}
	out: [32 + KEY_TAG]u8
	ctx: chacha20poly1305.Context
	chacha20poly1305.init_xchacha(&ctx, key[:])
	defer chacha20poly1305.reset(&ctx)
	chacha20poly1305.seal(&ctx, out[:32], out[32:], k.nonce[:], transmute([]u8)k.header, s[:])
	k.data = out[:]
	return key_text(&k, allocator), .None
}

// --- Windows (DPAPI) -------------------------------------------------------------------

@(private = "file")
DATA_BLOB :: struct {
	size: u32,
	data: [^]u8,
}
@(private = "file")
CRYPTPROTECT_UI_FORBIDDEN :: 0x1 // never a window

foreign import crypt32 "system:Crypt32.lib"
@(default_calling_convention = "system", private = "file")
foreign crypt32 {
	CryptProtectData :: proc(pDataIn: ^DATA_BLOB, szDataDescr: win.wstring, pOptionalEntropy: ^DATA_BLOB, pvReserved: rawptr, pPromptStruct: rawptr, dwFlags: u32, pDataOut: ^DATA_BLOB) -> win.BOOL ---
	CryptUnprotectData :: proc(pDataIn: ^DATA_BLOB, ppszDataDescr: ^win.wstring, pOptionalEntropy: ^DATA_BLOB, pvReserved: rawptr, pPromptStruct: rawptr, dwFlags: u32, pDataOut: ^DATA_BLOB) -> win.BOOL ---
}

// The text of a windows file for this private key: the current account only.
key_seal_windows :: proc(seed: [32]u8, id: string, allocator := context.allocator) -> (text: string, err: Key_Error) {
	s := seed
	defer crypto.zero_explicit(&s, size_of(s))
	k := Key_File{kind = .Windows, id = id}
	ok: bool
	k.pub, ok = base.release_public_key(s[:])
	if !ok {return "", .Wrong_Key}
	k.header = key_header(&k, context.temp_allocator)
	given := DATA_BLOB{len(s), raw_data(s[:])}
	entropy := DATA_BLOB{u32(len(k.header)), raw_data(k.header)}
	out: DATA_BLOB
	if !CryptProtectData(&given, nil, &entropy, nil, nil, CRYPTPROTECT_UI_FORBIDDEN, &out) {return "", .Windows_Refused}
	defer win.LocalFree(out.data)
	k.data = out.data[:out.size]
	return key_text(&k, allocator), .None
}

// --- opening -----------------------------------------------------------------------------

// The private key. `pass` is for a passphrase file only.
key_unlock :: proc(k: ^Key_File, pass: []u8 = nil) -> (seed: [32]u8, err: Key_Error) {
	switch k.kind {
	case .Plain:
		return k.seed, .None
	case .Windows:
		given := DATA_BLOB{u32(len(k.data)), raw_data(k.data)}
		entropy := DATA_BLOB{u32(len(k.header)), raw_data(k.header)}
		out: DATA_BLOB
		if !CryptUnprotectData(&given, nil, &entropy, nil, nil, CRYPTPROTECT_UI_FORBIDDEN, &out) {return {}, .Windows_Refused}
		defer {
			crypto.zero_explicit(out.data, int(out.size))
			win.LocalFree(out.data)
		}
		if out.size != size_of(seed) {return {}, .Windows_Refused}
		copy(seed[:], out.data[:out.size])
	case .Passphrase:
		key: [chacha20poly1305.KEY_SIZE]u8
		defer crypto.zero_explicit(&key, size_of(key))
		if !key_from_passphrase(k, pass, key[:]) {return {}, .No_Memory}
		ctx: chacha20poly1305.Context
		chacha20poly1305.init_xchacha(&ctx, key[:])
		defer chacha20poly1305.reset(&ctx)
		if !chacha20poly1305.open(&ctx, seed[:], k.nonce[:], transmute([]u8)k.header, k.data[:32], k.data[32:]) {return {}, .Not_Opened}
	}
	if pub, ok := base.release_public_key(seed[:]); !ok || pub != k.pub {
		crypto.zero_explicit(&seed, size_of(seed))
		return {}, .Wrong_Key
	}
	return seed, .None
}

// --- names --------------------------------------------------------------------------------

KEY_PROTECTED :: ".protected"

// "x\release-ed25519.key" -> "x\release-ed25519.protected.key"
key_protected_name :: proc(path: string, allocator := context.allocator) -> string {
	dot := strings.last_index_byte(path, '.')
	if dot <= strings.last_index_any(path, "\\/") {return strings.concatenate({path, KEY_PROTECTED, ".key"}, allocator)}
	return strings.concatenate({path[:dot], KEY_PROTECTED, path[dot:]}, allocator)
}

// A free name for a protected file that makes room for a new one:
// "x.protected.key" -> "x.protected.old-1.key". Nothing looks for keys under it.
key_kept_name :: proc(path: string, taken: proc(path: string) -> bool, allocator := context.allocator) -> string {
	dot := strings.last_index_byte(path, '.')
	if dot <= strings.last_index_any(path, "\\/") {dot = len(path)}
	for n := 1;; n += 1 {
		p := fmt.aprintf("%s.old-%d%s", path[:dot], n, path[dot:], allocator = allocator)
		if !taken(p) {return p}
	}
}

// The plain file that a protected one was made from; "" when the name is not one of ours.
key_plain_name :: proc(path: string, allocator := context.allocator) -> string {
	dot := strings.last_index_byte(path, '.')
	if dot < 0 || !strings.has_suffix(path[:dot], KEY_PROTECTED) {return ""}
	return strings.concatenate({path[:dot - len(KEY_PROTECTED)], path[dot:]}, allocator)
}
