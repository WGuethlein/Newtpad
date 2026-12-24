// Layer: program -- whether this build carries the headless test modes and the live
// driver. Debug has them, release does not, and `build.bat release tests` puts them back
// for the measurements that must run against an -o:speed build.
//
// A release leaves out more than their code. Every test file starts with
//
//	#+build-project-name !product
//
// and build.bat builds a release through build\product, a junction to src\program:
// Odin names a project after its folder, so there the test files do not exist. What
// they import does not either, and that is the point. core:fmt and core:os cost a
// quarter of a megabyte by being imported, called or not: the start code of core:os
// alone brings the names of all Windows errors (tools\exe_map.py). So the files of the
// product import neither, nor core:path/filepath, which stands on core:os. A new file
// with test code in it starts with the line above; a release that does not build,
// because it misses a name, says where a `when NEWTPAD_TESTS` is missing.
package main

NEWTPAD_TESTS :: #config(NEWTPAD_TESTS, ODIN_DEBUG)

when !NEWTPAD_TESTS {
	// main.odin calls this unconditionally; with the harness gated out it must
	// still exist and must always decline, so argv falls through to the normal
	// "open this path" handling.
	test_mode_dispatch :: proc() -> (handled: bool) {
		return false
	}
}
