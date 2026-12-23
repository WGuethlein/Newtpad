// Layer: platform -- whether this is a moment for a notice that nobody asked for.
package platform

import win "core:sys/windows"

foreign import shell32_notify "system:Shell32.lib"

@(default_calling_convention = "system")
foreign shell32_notify {
	SHQueryUserNotificationState :: proc(state: ^i32) -> win.HRESULT ---
}

when NEWTPAD_TESTS {
	// What Windows would say. A test and a driven instance never ask the real PC, whose
	// owner may be in a game.
	user_state_for_test: i32 = QUNS_ACCEPTS_NOTIFICATIONS
}

QUNS_ACCEPTS_NOTIFICATIONS :: 5

// False while Windows says that a program fills the screen (a slide show, a video, a
// game), that presentation settings are on or that the screen is locked, and while this
// window fills the screen itself (F11). A window that is shared in a call looks like any
// other to Windows.
window_may_notify :: proc(w: ^Window) -> bool {
	if w.full.on {return false}
	state := i32(QUNS_ACCEPTS_NOTIFICATIONS)
	when NEWTPAD_TESTS {
		state = user_state_for_test
	} else {
		if SHQueryUserNotificationState(&state) != 0 {return true} // it cannot say
	}
	return state == QUNS_ACCEPTS_NOTIFICATIONS
}

when NEWTPAD_TESTS {
	// The real answer, for a look at the call itself: 1 to 7.
	user_state_real :: proc() -> (state: i32, ok: bool) {
		ok = SHQueryUserNotificationState(&state) == 0
		return
	}
}
