// Layer: program Ã¢â‚¬â€ the single source of truth for the product version. The
// release script (release.ps1) greps this to derive the git tag, so the tag and
// the running binary can never disagree. Bump it in the same commit as the
// changes a release covers; SemVer-ish (0.x while pre-1.0).
package main

import "core:fmt"
import "core:time"

NEWTPAD_VERSION :: "0.137.0"

// The day this exe was compiled, "2026-12-12" (UTC), for Settings > About: two
// builds of one version are told apart by it. Temp-allocated.
build_date :: proc() -> string {
	y, mo, d := time.date(time.unix(0, ODIN_COMPILE_TIMESTAMP))
	return fmt.tprintf("%04d-%02d-%02d", y, int(mo), d)
}
