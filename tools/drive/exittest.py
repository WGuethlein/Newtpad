"""A closed Newtpad is a gone Newtpad (HANDOFF 6es). Every instance is HIDDEN.
Standard library only.

    python tools/drive/exittest.py

The owner's installed Newtpad was closed, saved its session, wrote "Newtpad
exiting" -- and the process stayed for 21 hours, hung after main() in the C
runtime's exit / DLL detach. Its hidden window still took every later launch's
hand-over, so Newtpad could not be opened.

A debug exe can make both hangs on demand (platform/exit.odin):

    NEWTPAD_TEST_EXIT_HANG=after_main   an @(fini) that never returns
    NEWTPAD_TEST_EXIT_HANG=teardown     main's teardown never returns
    NEWTPAD_TEST_EXIT_SOFT=1            the hard exit is off (the control)
    NEWTPAD_TEST_WATCHDOG_MS=<n>        the teardown watchdog's time

For each hang there is a CONTROL first -- with the guard off (or far away) the
process must still be alive after 3 s, or the hang is not a hang and the case
after it proves nothing -- and then the case: with the guard, the process is
gone in time, with the exit code that names the guard, and its session saved.
Every process is ended by pid before the run returns, pass or fail.
"""

import ctypes
import ctypes.wintypes as wt
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import newtpad_drive as nd  # noqa: E402

BAD = [0]
WATCHDOG_CODE = 0x4E570D06  # platform.EXIT_WATCHDOG_CODE
HOOKS = ("NEWTPAD_TEST_EXIT_HANG", "NEWTPAD_TEST_EXIT_SOFT", "NEWTPAD_TEST_WATCHDOG_MS")

k32 = ctypes.windll.kernel32
k32.OpenProcess.restype = wt.HANDLE
k32.OpenProcess.argtypes = [wt.DWORD, wt.BOOL, wt.DWORD]
k32.WaitForSingleObject.argtypes = [wt.HANDLE, wt.DWORD]
k32.GetExitCodeProcess.argtypes = [wt.HANDLE, ctypes.POINTER(wt.DWORD)]
k32.CloseHandle.argtypes = [wt.HANDLE]


def check(cond, label):
    if not cond:
        BAD[0] += 1
    print("  %-4s %s" % ("ok" if cond else "FAIL", label))
    return cond


def run(name, env, wait_s):
    """Start hidden, type, close. Returns (gone, seconds, exit code, session saved)."""
    ns = "exit-%d-%s" % (os.getpid(), name)
    for k in HOOKS:
        os.environ.pop(k, None)
    os.environ.update(env)
    try:
        hello = nd.start(ns=ns, hidden=True, fresh=True, parent_pid=os.getpid())
    finally:
        for k in HOOKS:
            os.environ.pop(k, None)
    pid = hello["client"]["pid"]
    # A handle from before the close: the exit code stays readable, and the pid
    # cannot be given to another process while we hold it.
    h = k32.OpenProcess(0x00100000 | 0x1000, False, pid)  # SYNCHRONIZE | QUERY_LIMITED_INFORMATION
    try:
        nd.send(ns, "type", text="unsaved work")
        nd.send(ns, "quit", mode="close")
        t0 = time.monotonic()
        gone = k32.WaitForSingleObject(h, int(wait_s * 1000)) == 0
        secs = time.monotonic() - t0
        code = wt.DWORD(0xFFFFFFFF)
        if gone:
            k32.GetExitCodeProcess(h, ctypes.byref(code))
        saved = os.path.isfile(os.path.join(hello["session_dir"], "session.txt"))
        return gone, secs, code.value, saved
    finally:
        if k32.WaitForSingleObject(h, 0) != 0:
            nd._terminate(pid)  # ours, by pid
        k32.CloseHandle(h)


def main():
    print("-- exittest: a closed instance is gone (HANDOFF 6es) --")

    gone, secs, code, saved = run("plain", {}, 5.0)
    check(gone and code == 0 and saved, "a normal close: gone within 5 s, exit code 0, session saved (gone %s, %.2f s, code 0x%X, saved %s)" % (gone, secs, code, saved))

    print("-- a hang AFTER main (C runtime exit / DLL detach) --")
    gone, secs, code, saved = run("soft", {"NEWTPAD_TEST_EXIT_HANG": "after_main", "NEWTPAD_TEST_EXIT_SOFT": "1"}, 3.0)
    check(not gone and saved, "control: with the hard exit off, the hang is real -- still alive after 3 s, session saved (gone %s, saved %s)" % (gone, saved))
    gone, secs, code, saved = run("hard", {"NEWTPAD_TEST_EXIT_HANG": "after_main"}, 5.0)
    check(gone and code == 0 and saved, "the hard exit: the process is gone within 5 s, exit code 0, session saved (gone %s, %.2f s, code 0x%X, saved %s)" % (gone, secs, code, saved))

    print("-- a hang INSIDE main's teardown --")
    gone, secs, code, saved = run("far", {"NEWTPAD_TEST_EXIT_HANG": "teardown"}, 3.0)
    check(not gone and saved, "control: with the watchdog at its 10 s, the hang is real -- still alive after 3 s, session saved (gone %s, saved %s)" % (gone, saved))
    gone, secs, code, saved = run("dog", {"NEWTPAD_TEST_EXIT_HANG": "teardown", "NEWTPAD_TEST_WATCHDOG_MS": "1500"}, 6.0)
    check(gone and code == WATCHDOG_CODE and saved, "the watchdog: the process is gone within 6 s, by the watchdog's exit code, session saved (gone %s, %.2f s, code 0x%X, saved %s)" % (gone, secs, code, saved))
    check(1.0 <= secs <= 4.0, "...at the 1500 ms it was given (%.2f s)" % secs)

    print("exittest: %s" % ("all ok" if BAD[0] == 0 else "%d FAILURE(S)" % BAD[0]))
    return 1 if BAD[0] else 0


if __name__ == "__main__":
    sys.exit(main())
