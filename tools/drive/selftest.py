"""Self-test for Newtpad's live driver: the T2 and T3 checks of
docs/superpowers/specs/2026-12-09-live-driver-design.md, run against real
driven processes. Standard library only.

    python tools/drive/selftest.py                      # every check, debug build
    python tools/drive/selftest.py --only t2            # one group: t2, refuse, t3
    python tools/drive/selftest.py --release-exe build\\newtpad.exe   # + the exit-3 arm

Prints `ok`/`FAIL` per check and exits non-zero on any failure. Every instance it
starts is hidden (except the one hidden-vs-visible comparison, which shows a window
at the right-hand monitor without activating it), and every one is stopped or
killed before it returns, pass or fail.
"""

import argparse
import ctypes
import ctypes.wintypes as wt
import os
import shutil
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import newtpad_drive as nd  # noqa: E402

BAD = [0]


def check(cond, label):
    if not cond:
        BAD[0] += 1
    print("  %-4s %s" % ("ok" if cond else "FAIL", label))
    return cond


def norm(s):
    return " ".join(s.split())


def _wait_exit(pid, timeout):
    deadline = time.monotonic() + timeout
    while nd._pid_alive(pid):
        if time.monotonic() > deadline:
            return False
        time.sleep(0.05)
    return True


# --- T2: start, type, state, undo, quit ----------------------------------------------

def t2(exe):
    print("-- T2: a hidden instance types, reports state, undoes and quits --")
    ns = "selftest-t2-%d" % os.getpid()
    hello = nd.start(ns, hidden=True, fresh=True, exe=exe)
    pid = hello["pid"]
    try:
        check(hello.get("ok") and hello.get("protocol") == 1, "hello answers with protocol 1")
        check(hello["window"]["visible"] is False, "--hidden: the window is not visible")
        check(os.path.normcase(hello["session_dir"]) == os.path.normcase(hello["client"]["session"]), "the instance runs on the scratch session dir")
        st = nd.send(ns, "state")
        check(st["doc"]["bytes"] == 0 and not st["doc"]["modified"], "precondition: an empty, clean scratch tab")

        rep = nd.send(ns, "type", text="héllo\U0001F600")
        check(rep.get("ok"), "type 'héllo\U0001F600' is accepted")
        st = nd.send(ns, "state")
        doc = st["doc"]
        check(doc["bytes"] == 10, "doc.bytes == 10 (h1 é 2 l1 l1 o1 \U0001F600 4) -- got %d" % doc["bytes"])
        # The CELL column, which is what Newtpad's status bar counts: the emoji is
        # two cells wide, so the caret after six characters is in column 8.
        check(doc["caret"]["col"] == 8 and doc["caret"]["line"] == 1, "caret at line 1, cell column 8 -- got %r" % doc["caret"])
        check(doc["modified"], "the document is modified")
        cells = [norm(c) for c in st["status"]["cells"]]
        check(len(cells) > 0 and cells[0] == "Ln 1, Col 8", "the status bar's first cell reads 'Ln 1, Col 8' -- got %r" % cells[:1])
        check(st["window"]["title"].startswith("*"), "the window title carries the dirty star -- got %r" % st["window"]["title"])

        rep = nd.send(ns, "key", chord="ctrl+z")
        st = nd.send(ns, "state", sections=["doc"])
        check(st["doc"]["bytes"] == 0, "Ctrl+Z undoes the typing: bytes back to 0 -- got %d" % st["doc"]["bytes"])
        check("window" not in st and "doc" in st, "sections limits the reply to the sections named")

        rep = nd.send(ns, "key", chord="ctrl+sihft+l")
        check(not rep["ok"] and rep["error"]["code"] == "bad_chord", "a misspelt chord is bad_chord -- got %r" % rep.get("error"))
        rep = nd.send(ns, "key", chord="f10")
        check(not rep["ok"] and rep["error"]["code"] == "refused_modal_chord", "bare F10 is refused (modal menu loop)")
        rep = nd.request(ns, {"id": "x", "cmd": "frobnicate"})
        check(not rep["ok"] and rep["error"]["code"] == "unknown_cmd" and rep["id"] == "x", "an unknown cmd is unknown_cmd, and the string id is echoed")

        rep = nd.send(ns, "focus", active=False)
        st = nd.send(ns, "state", sections=["window"])
        check(rep["ok"] and st["window"]["active"] is False, "focus off: the window reports inactive")
        nd.send(ns, "focus", active=True)
        rep = nd.send(ns, "mods", down=["ctrl"])
        st = nd.send(ns, "state", sections=["window"])
        check(st["window"]["mods"]["ctrl"] is True, "mods down ctrl: held across commands")
        nd.send(ns, "mods", up=["ctrl"])
        check("warning" not in rep, "no foreground_changed warning on any reply")

        tr = os.path.join(hello["session_dir"], "drive", "transcript.jsonl")
        with open(tr, "r", encoding="utf-8") as f:
            lines = f.read().splitlines()
        check(len(lines) >= 10 and '"cmd": "type"' in "".join(lines), "the transcript recorded every request and reply (%d lines)" % len(lines))

        rep = nd.send(ns, "quit")
        t0 = time.monotonic()
        gone = _wait_exit(pid, 5.0)
        check(rep.get("ok") and gone, "quit: the process exits within 5 s (%.2f s)" % (time.monotonic() - t0))
    finally:
        if nd._pid_alive(pid):
            nd._terminate(pid)


# --- T3: screenshots -----------------------------------------------------------------

BG_BASE = (0x22, 0x1F, 0x1C)  # theme.odin Bg_Base, the editor background (dark theme)


def _px(w, px, x, y):
    i = (y * w + x) * 4
    return (px[i + 2], px[i + 1], px[i])  # BGRA -> RGB


def _diff_rows(w, h, a, b):
    """The y range (first, last) of rows that differ, or None."""
    first = last = None
    for y in range(h):
        if a[y * w * 4:(y + 1) * w * 4] != b[y * w * 4:(y + 1) * w * 4]:
            first = y if first is None else first
            last = y
    return None if first is None else (first, last)


def t3(exe):
    print("-- T3: screenshots of the true frame --")
    ns = "selftest-t3-%d" % os.getpid()
    # 1100 wide: NOT a multiple of 64 px, so a staging RowPitch is padded and a
    # copy that ignores it shears the image (spec T3 sabotage 2).
    hello = nd.start(ns, hidden=True, fresh=True, exe=exe, size="1100,600")
    pid = hello["pid"]
    vis_ns = None
    try:
        # Pre-dirty the doc so typing X changes no tab-strip pixels (the dirty dot
        # is already drawn), and park the caret blink: the virtual clock does not
        # move between commands, so the caret is in the same phase every shot.
        nd.send(ns, "type", text="ab")
        st = nd.send(ns, "state", sections=["window", "tabs"])
        r1 = nd.send(ns, "screenshot")
        check(r1.get("ok") and r1["w"] == 1100 and r1["h"] == 600, "screenshot returns the client size 1100x600 -- got %r" % ({k: r1.get(k) for k in ("ok", "w", "h", "error")},))
        w, h, a = nd.read_raw(r1["raw"])
        check(_is_under_session(r1["raw"], hello["session_dir"]), "the raw file is under <session>\\drive\\shots")
        got = _px(w, a, 5, h - 60)
        check(all(abs(g - e) <= 1 for g, e in zip(got, BG_BASE)), "an editor pixel is Bg_Base #221F1C +-1 -- got #%02X%02X%02X" % got)
        # The tab strip's own background differs from the editor's: proof the
        # image is not one flat colour, and that rows are where they belong.
        check(_px(w, a, 100, 12) != got, "the active tab at the top is not the editor colour (rows are where they belong)")

        r2 = nd.send(ns, "screenshot")
        _, _, b = nd.read_raw(r2["raw"])
        check(a == b, "two screenshots with no input between them are byte-identical (virtual clock)")

        nd.send(ns, "type", text="X")
        r3 = nd.send(ns, "screenshot")
        _, _, c = nd.read_raw(r3["raw"])
        rows = _diff_rows(w, h, a, c)
        strip_h = int(st.get("window", {}).get("scale", 1) * 40)
        check(rows is not None, "typing X changes the frame")
        check(rows is not None and rows[0] >= strip_h and rows[0] < h - 24, "...in the editor, and not in the tab strip (changed rows %r; strip ends at %d; the status bar repaints too)" % (rows, strip_h))

        # The frame that DREW a step, captured in the same frame: the only shot
        # whose previous frame differs, so the only one a capture taken after
        # Present (FLIP_DISCARD: the buffer then holds an older frame) gets wrong.
        rz = nd.send(ns, "type", text="Z", shot=True)
        _, _, z = nd.read_raw(rz["raw"])
        rz2 = nd.send(ns, "screenshot")
        _, _, z2 = nd.read_raw(rz2["raw"])
        check(rz.get("ok") and z != c, "type Z with shot:true captures a frame that already shows the Z")
        check(z == z2, "...the same pixels a later plain screenshot sees")
        nd.send(ns, "key", chord="backspace")
        c = nd.read_raw(nd.send(ns, "screenshot")["raw"])[2]

        png = os.path.join(nd._inst_dir(ns), "t3.png")
        rep = nd.shot(ns, png)
        pw, ph, prow = nd.read_png(png)
        check(pw == 1100 and ph == 600 and tuple(prow[h - 60][15:18]) == _px(w, c, 5, h - 60), "the PNG decodes, is 1100x600 and matches the raw pixels")
        rep = nd.shot(ns, png, region=(0, 0, 100, 50), zoom=2)
        pw, ph, _ = nd.read_png(png)
        check((pw, ph) == (200, 100), "region 100x50 at zoom 2 is a 200x100 PNG -- got %dx%d" % (pw, ph))
        rep = nd.shot(ns, png, scale=0.5)
        pw, ph, _ = nd.read_png(png)
        check((pw, ph) == (550, 300), "scale 0.5 is a 550x300 PNG -- got %dx%d" % (pw, ph))

        # The same document, shown: at the right-hand monitor, never activated.
        vis_ns = ns + "-vis"
        hv = nd.start(vis_ns, hidden=False, fresh=True, exe=exe, size="1100,600")
        check(hv["window"]["visible"] is True and (hv["window"]["x"], hv["window"]["y"]) == (2560, 32), "a visible instance is at (2560,32)")
        nd.send(vis_ns, "type", text="abX")
        rv = nd.send(vis_ns, "screenshot")
        check("warning" not in rv, "the visible instance never took the foreground (no warning)")
        _, _, v = nd.read_raw(rv["raw"])
        check(v == c, "hidden and visible frames are pixel-identical")
        nd.stop(vis_ns)
        vis_ns = None
        nd.stop(ns)
    finally:
        for n in (ns, vis_ns):
            if n:
                st = nd._load_state(n)
                if st and nd._pid_alive(st["pid"]):
                    nd._terminate(st["pid"])


def _is_under_session(path, session):
    return nd._is_under(path, os.path.join(session, "drive", "shots"))


# --- refusals ------------------------------------------------------------------------

def _run_copy(exe_copy, args, env, timeout=15.0):
    p = subprocess.run([exe_copy] + args, env=env, capture_output=True, timeout=timeout,
                       creationflags=nd.CREATE_NO_WINDOW, stdin=subprocess.DEVNULL)
    return p.returncode, (p.stdout + p.stderr).decode("utf-8", "replace")


def refuse(exe):
    print("-- T2: refusals (a FAKE %APPDATA%, so a broken guard harms nothing) --")
    root = os.path.join(nd.SCRATCH_ROOT, "selftest-refuse-%d" % os.getpid())
    if os.path.isdir(root):
        shutil.rmtree(root)
    os.makedirs(os.path.join(root, "bin"))
    exe_copy = os.path.join(root, "bin", "newtpad.exe")
    shutil.copy2(nd._check_exe(exe), exe_copy)
    fake = os.path.join(root, "fakeappdata")
    os.makedirs(os.path.join(fake, "Newtpad"))
    base = dict(os.environ)
    base["APPDATA"] = fake
    base.pop("NEWTPAD_DRIVE", None)
    # If a guard is broken the instance starts for real: hidden, and it closes
    # itself after 2 s idle, so the run still ends.
    args = ["drive", "--pipe", "selftest-refuse", "--hidden", "--idle-exit", "2"]

    env = dict(base)
    env.pop("NEWTPAD_SESSION_DIR", None)
    code, out = _run_copy(exe_copy, args, env)
    check(code == 2 and "NEWTPAD_SESSION_DIR is not set" in out, "NEWTPAD_SESSION_DIR unset: exit 2 with the reason (got %d: %s)" % (code, out.strip()[:120]))

    env = dict(base)
    env["NEWTPAD_SESSION_DIR"] = os.path.join(fake, "Newtpad")
    code, out = _run_copy(exe_copy, args, env)
    check(code == 2 and "real store" in out, "NEWTPAD_SESSION_DIR = %%APPDATA%%\\Newtpad: exit 2 with the reason (got %d: %s)" % (code, out.strip()[:120]))

    env["NEWTPAD_SESSION_DIR"] = os.path.join(fake, "Newtpad", "sub")
    code, out = _run_copy(exe_copy, args, env)
    check(code == 2 and "real store" in out, "...and a directory inside it: exit 2 (got %d)" % code)

    env = dict(base)
    env["NEWTPAD_SESSION_DIR"] = os.path.join(root, "session")
    code, out = _run_copy(exe_copy, ["drive"], env)
    check(code == 2 and "usage" in out, "bare `drive`: prints usage and exits 2, never the GUI (got %d)" % code)
    shutil.rmtree(root, ignore_errors=True)


class STARTUPINFOW(ctypes.Structure):
    _fields_ = [("cb", wt.DWORD), ("lpReserved", wt.LPWSTR), ("lpDesktop", wt.LPWSTR), ("lpTitle", wt.LPWSTR),
                ("dwX", wt.DWORD), ("dwY", wt.DWORD), ("dwXSize", wt.DWORD), ("dwYSize", wt.DWORD),
                ("dwXCountChars", wt.DWORD), ("dwYCountChars", wt.DWORD), ("dwFillAttribute", wt.DWORD),
                ("dwFlags", wt.DWORD), ("wShowWindow", wt.WORD), ("cbReserved2", wt.WORD),
                ("lpReserved2", ctypes.c_void_p), ("hStdInput", wt.HANDLE), ("hStdOutput", wt.HANDLE), ("hStdError", wt.HANDLE)]


class PROCESS_INFORMATION(ctypes.Structure):
    _fields_ = [("hProcess", wt.HANDLE), ("hThread", wt.HANDLE), ("dwProcessId", wt.DWORD), ("dwThreadId", wt.DWORD)]


def run_on_hidden_desktop(argv, env, timeout):
    """Run a process on a private, never-shown desktop. A window it opens cannot be
    seen, cannot take the foreground, and FindWindowW from it cannot see any window
    on the owner's desktop -- which is what makes the release-arm sabotage safe."""
    u32, k32 = ctypes.windll.user32, ctypes.windll.kernel32
    u32.CreateDesktopW.restype = wt.HANDLE
    name = "newtpad-selftest-%d" % os.getpid()
    hdesk = u32.CreateDesktopW(name, None, None, 0, 0x10000000, None)  # GENERIC_ALL
    if not hdesk:
        raise OSError("CreateDesktopW failed: %d" % k32.GetLastError())
    try:
        si = STARTUPINFOW()
        si.cb = ctypes.sizeof(si)
        si.lpDesktop = name
        pi = PROCESS_INFORMATION()
        block = "".join("%s=%s\0" % kv for kv in env.items()) + "\0"
        cmd = subprocess.list2cmdline(argv)
        ok = k32.CreateProcessW(None, ctypes.create_unicode_buffer(cmd), None, None, False,
                                0x00000400 | nd.CREATE_NO_WINDOW,  # CREATE_UNICODE_ENVIRONMENT
                                ctypes.create_unicode_buffer(block), None, ctypes.byref(si), ctypes.byref(pi))
        if not ok:
            raise OSError("CreateProcessW failed: %d" % k32.GetLastError())
        try:
            if k32.WaitForSingleObject(pi.hProcess, int(timeout * 1000)) != 0:
                k32.TerminateProcess(pi.hProcess, 99)
                k32.WaitForSingleObject(pi.hProcess, 5000)
                return None
            code = wt.DWORD()
            k32.GetExitCodeProcess(pi.hProcess, ctypes.byref(code))
            return code.value
        finally:
            k32.CloseHandle(pi.hProcess)
            k32.CloseHandle(pi.hThread)
    finally:
        u32.CloseDesktop(hdesk)


def release_arm(release_exe):
    print("-- T2: a RELEASE exe given `drive` exits 3 (run on a hidden desktop) --")
    root = os.path.join(nd.SCRATCH_ROOT, "selftest-release-%d" % os.getpid())
    os.makedirs(os.path.join(root, "session"), exist_ok=True)
    exe_copy = os.path.join(root, "newtpad.exe")
    shutil.copy2(release_exe, exe_copy)
    check(nd._pe_subsystem(exe_copy) == 2, "precondition: the exe is a release (GUI-subsystem) build")
    env = dict(os.environ)
    env["NEWTPAD_SESSION_DIR"] = os.path.join(root, "session")
    env["APPDATA"] = os.path.join(root, "fakeappdata")
    env.pop("NEWTPAD_DRIVE", None)
    code = run_on_hidden_desktop([exe_copy, "drive", "--pipe", "x"], env, 5.0)
    check(code == 3, "release `newtpad drive --pipe x` exits 3 (got %s)" % ("still running after 5 s -- killed" if code is None else code))
    shutil.rmtree(root, ignore_errors=True)


# --- main ----------------------------------------------------------------------------

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--exe", default=nd.DEFAULT_EXE)
    ap.add_argument("--only", default=None, help="t2, refuse, t3 or release")
    ap.add_argument("--release-exe", default=None)
    a = ap.parse_args()
    groups = {"t2": lambda: t2(a.exe), "refuse": lambda: refuse(a.exe)}
    if "t3" in globals():
        groups["t3"] = lambda: globals()["t3"](a.exe)
    if a.release_exe:
        groups["release"] = lambda: release_arm(a.release_exe)
    for name, fn in groups.items():
        if a.only and a.only != name:
            continue
        try:
            fn()
        except Exception as e:  # a crash in a group is a failure, not a stack trace and a green exit
            check(False, "%s raised %s: %s" % (name, type(e).__name__, e))
    left = nd.driven_processes()
    check(not [p for p, x in left if "selftest" in x], "no selftest instance is left running")
    print("selftest: %s" % ("all ok" if BAD[0] == 0 else "FAIL -- %d failure(s)" % BAD[0]))
    return 1 if BAD[0] else 0


if __name__ == "__main__":
    sys.exit(main())
