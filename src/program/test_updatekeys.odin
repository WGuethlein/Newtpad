#+build-project-name !product
// Layer: program -- updatekeystest: which key may sign an update.
//
// The whole apply (update_apply_run) for a copy that trusts two keys, and for one
// that trusts the first key only. No traffic: the hop answers from memory
// (test_update_apply.odin). The exe it replaces is a file in the scratch store, the
// registry is a table in memory, and every key is a fixed test seed.
package main

import "core:fmt"
import "core:os"
import "core:strings"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	UK_SPARE_SEED := [32]u8{8, 5, 8, 5, 8, 5, 8, 5, 8, 5, 8, 5, 8, 5, 8, 5, 8, 5, 8, 5, 8, 5, 8, 5, 8, 5, 8, 5, 8, 5, 8, 5}

	@(private = "file")
	uk_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	update_keys_test :: proc() -> int {
		bad := 0
		base.log_init(.Warn)
		running, rok := update_running_version()
		uk_chk(&bad, rok, "NEWTPAD_VERSION parses")
		next := running
		next[1] += 1
		next[2] = 0

		// The list this build really carries: none, or one that parses whole. A
		// damaged one would refuse every update.
		_, lok := base.release_pubkeys_parse(RELEASE_PUBKEY_TEXT)
		uk_chk(&bad, lok || strings.trim_space(RELEASE_PUBKEY_TEXT) == "none", "release_pubkey.txt is \"none\", or one or two keys")

		dir := fmt.tprintf("%s\\updatekeys", os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator))
		plat.dir_create(dir)
		target := fmt.tprintf("%s\\newtpad.exe", dir)
		old, neu := ua_exe_bytes(1), ua_exe_bytes(2, 5000)
		first_seed, spare_seed := UA_SEED, UK_SPARE_SEED
		spare, _ := base.release_public_key(spare_seed[:])

		reg: plat.Reg_Fake
		plat.g_reg_fake = &reg
		saved := plat.g_http_hop
		plat.g_http_hop = ua_hop
		g_update_test_key, _ = base.release_public_key(first_seed[:])
		g_update_test_key_on = true
		defer {
			plat.g_http_hop = saved
			plat.g_reg_fake = nil
			g_update_test_key_on = false
			g_update_test_spare = {}
		}

		Case :: struct {
			why:      string,
			seed:     [32]u8,
			knows:    [32]u8, // the copy's second key; zero: it has none
			installs: bool,
			changed:  bool, // one digit of the signed date, after the signing
		}
		cases := []Case {
			{"two keys, signed by the first", UA_SEED, spare, true, false},
			{"two keys, signed by the spare", UK_SPARE_SEED, spare, true, false},
			{"two keys, signed by a third", UA_OTHER_SEED, spare, false, false},
			{"two keys, the spare's file changed after signing", UK_SPARE_SEED, spare, false, true},
			{"one key, signed by the first", UA_SEED, {}, true, false},
			{"one key, signed by the spare", UK_SPARE_SEED, {}, false, false},
		}
		for c in cases {
			plat.file_write_atomic(target, old)
			g_update_test_spare = c.knows
			sig := ua_sign(c.seed, next, neu) // dated 2026-12-13
			if c.changed {sig[strings.index(string(sig), "date 2026-12-13") + 14] = '4'}
			ua_reset()
			ua_publish(next, sig, neu)
			cancel := false
			ok, why, _ := update_apply_run(target, next, &cancel)
			if c.installs {
				uk_chk(&bad, ok && ua_file_is(target, neu), fmt.tprintf("%s: installed (%q)", c.why, why))
			} else {
				uk_chk(&bad, !ok && why == base.release_verdict_text(.Bad_Signature) && ua_file_is(target, old) && !ua_asked_end("/exe"), fmt.tprintf("%s: refused before the exe is fetched (%q)", c.why, why))
			}
			plat.exe_cleanup_beside(target)
		}
		ua_reset()
		return bad
	}
}
