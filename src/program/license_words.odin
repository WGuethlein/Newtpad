// Layer: program -- THE WORDS about paying: the reminder, About and the offer of the first
// version sold. Public text, in one place for the review panel. They tell one story: free to
// use for 14 "days of use", then a notice that asks, and nothing is locked. No price, never
// "one-time" (license.odin). A test reads each of them (licensetest).
package main

import fmt "src:say"
import base "src:base"

// The definition. About, the project notes and the website say it in the same words.
LICENSE_DAY_OF_USE :: "A day of use is a day on which you type, click or scroll in Newtpad for at least five minutes."

// "15 days of use"
license_days_text :: proc(n: int) -> string {
	return fmt.tprintf("%d day%s of use", n, "" if n == 1 else "s")
}

// The offer of an update from 0.x to a version that is sold (update_terms_text).
license_offer_text :: proc() -> string {
	return fmt.tprintf("Versions from 1.0 are paid: after %s, Newtpad asks you to buy a license. Nothing is locked.", license_days_text(base.LICENSE_QUIET_DAYS))
}

// The reminder: for no key, or for a key the running build is newer than.
license_reminder_text :: proc(st: ^License_State) -> string {
	if !st.have {return fmt.tprintf("%s. If you keep using Newtpad, please buy a license. Nothing is locked.", license_days_text(base.license_use_days(st.use)))}
	ub: [10]u8
	until := base.license_date_text(st.lic.until, ub[:])
	// The key's own length: not every key is for three years.
	switch n := base.license_years(st.lic.issued, st.lic.until); n {
	case 0:
		return fmt.tprintf("Your license covers versions released until %s. Renew it to cover newer versions.", until)
	case 1:
		return fmt.tprintf("Your license covers versions released until %s. Renew for 1 more year of updates.", until)
	case:
		return fmt.tprintf("Your license covers versions released until %s. Renew for %d more years of updates.", until, n)
	}
}

// About > License: the description. Two lines beside the buttons, and no more:
// the row cuts the rest.
@(optimization_mode = "favor_size")
license_about :: proc(app: ^App) -> string {
	st := &app.license
	if st.have && !license_covered(st) {
		ub: [10]u8
		nb, ob: [base.LICENSE_NAME_MAX]u8
		who := base.license_name_display(&st.lic, nb[:])
		if org := base.license_org_display(&st.lic, ob[:]); org != "" {who = fmt.tprintf("%s, %s", who, org)}
		return fmt.tprintf("Licensed to %s. This version is newer than your license covers (updates until %s).", who, base.license_date_text(st.lic.until, ub[:]))
	}
	if st.have {return license_summary(st)}
	if !license_selling() {return "Newtpad is free until version 1.0. If you have a license key, copy it, then click Paste license key."}
	return "Not licensed. Nothing is locked. A license gives 3 years of updates."
}
