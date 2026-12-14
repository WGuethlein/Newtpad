"""Self-test for Newtpad's live driver: the T2 and T3 checks of
docs/superpowers/specs/2026-12-09-live-driver-design.md, the side-channel checks
(clipboard, dialogs, shell, network, the second launch) and the clock / wait /
stalled-client checks, run against real driven processes. Standard library only.

    python tools/drive/selftest.py                      # every check, debug build, ALL HIDDEN
    python tools/drive/selftest.py --only t2            # one group: t2 refuse t3 sinks clock stall second t4 mcp
    python tools/drive/selftest.py --visible            # + the hidden-vs-visible comparison
    python tools/drive/selftest.py --release-exe build\\newtpad.exe   # + the exit-3 arm

Prints `ok`/`FAIL` per check and exits non-zero on any failure. By default every
instance it starts is hidden: nothing appears on screen. `--visible` adds the one
check that needs a shown window (hidden and visible frames are pixel-identical); it
shows a window at the right-hand monitor (2560,32) WITHOUT activating it. Every
instance is stopped or killed before the run returns, pass or fail.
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
import seamtest  # noqa: E402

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
        # The footer lists its cells left to right; position is the rightmost
        # (Hearth batch 5), so find it by its text rather than by its place.
        pos = [c for c in cells if c.startswith("Ln ")]
        check(pos == ["Ln 1, Col 8"], "the footer's position cell reads 'Ln 1, Col 8' -- got %r" % pos)
        check(st["window"]["title"].startswith("*"), "the window title carries the dirty star -- got %r" % st["window"]["title"])

        rep = nd.send(ns, "key", chord="ctrl+z")
        st = nd.send(ns, "state", sections=["doc"])
        check(st["doc"]["bytes"] == 0, "Ctrl+Z undoes the typing: bytes back to 0 -- got %d" % st["doc"]["bytes"])
        check("window" not in st and "doc" in st, "sections limits the reply to the sections named")

        # A misspelled chord RAISES (§6en): "escape" for "esc" once went on as a
        # quiet ok:false and a reported bug was not real. The raw reply is still
        # bad_chord, and its message names the valid keys.
        rep = nd.request(ns, {"id": "bc", "cmd": "key", "chord": "ctrl+sihft+l"})
        check(not rep["ok"] and rep["error"]["code"] == "bad_chord", "a misspelled chord is bad_chord -- got %r" % rep.get("error"))
        for chord in ("ctrl+sihft+l", "escape"):
            try:
                nd.send(ns, "key", chord=chord)
                check(False, "nd.send raises on the bad chord %r" % chord)
            except nd.DriveError as e:
                check("bad_chord" in str(e) and " esc " in str(e).lower(), "nd.send raises on the bad chord %r and names the valid keys" % chord)
        cli = subprocess.run([sys.executable, os.path.join(os.path.dirname(os.path.abspath(__file__)), "newtpad_drive.py"), "--ns", ns, "key", "escape"],
                             capture_output=True, text=True)
        check(cli.returncode != 0 and "bad_chord" in cli.stdout and " esc " in cli.stdout.lower(), "the CLI exits non-zero on `key escape` and prints the valid names (exit %d)" % cli.returncode)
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

        # Field wrap's label is in state, from the producer the status bar draws
        # (HANDOFF 6dy owed): on an empty tab it says no fields were found.
        st = nd.send(ns, "state", sections=["doc"])
        check(st["doc"].get("field_wrap") is False and st["doc"].get("field_wrap_label") == "", "field wrap off: state's field_wrap_label is empty -- got %r" % st["doc"].get("field_wrap_label"))
        nd.send(ns, "key", chord="alt+shift+z")
        st = nd.send(ns, "state")
        lbl = st["doc"].get("field_wrap_label")
        check(st["doc"].get("field_wrap") is True and lbl == "Field Wrap - no fields found (Alt+Shift+Z)", "Alt+Shift+Z: state names the field-wrap label -- got %r" % lbl)
        check(st["doc"].get("wrap") is not True, "...and Alt+Shift+Z is not Alt+Z: word wrap stays off -- got %r" % st["doc"].get("wrap"))
        nd.send(ns, "key", chord="alt+shift+z")
        # Shift+Alt+F (owner D15) is Format Document: a real WM_SYSKEYDOWN and
        # WM_SYSCHAR pair, so the File menu's Alt+F mnemonic must not ALSO open.
        nd.send(ns, "key", chord="shift+alt+f")
        nd.send(ns, "wait", frames=2)
        st = nd.send(ns, "state")
        check(not st["overlay"]["menu"]["active"] and st["overlay"]["menu"]["open"] < 0,
              "Shift+Alt+F opens no menu -- got %r" % st["overlay"]["menu"])
        nd.send(ns, "key", chord="esc")
        # ...while Alt+F alone still opens the File menu (the check above can fail).
        nd.send(ns, "key", chord="alt+f")
        nd.send(ns, "wait", frames=2)
        st = nd.send(ns, "state")
        check(st["overlay"]["menu"]["open"] == 0, "Alt+F still opens the File menu -- got %r" % st["overlay"]["menu"])
        nd.send(ns, "key", chord="esc")
        nd.send(ns, "key", chord="esc")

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

BG_BASE = (0x1C, 0x1B, 0x1A)  # theme.odin Bg_Base, the editor background (dark theme; Hearth D since 0.118.0)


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


def t3(exe, visible=False):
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
        check(all(abs(g - e) <= 1 for g, e in zip(got, BG_BASE)), "an editor pixel is Bg_Base #1C1B1A +-1 -- got #%02X%02X%02X" % got)
        # The tab strip's own background differs from the editor's: proof the
        # image is not one flat color, and that rows are where they belong.
        check(_px(w, a, 100, 12) != got, "the active tab at the top is not the editor color (rows are where they belong)")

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
        # OPT-IN (--visible): this is the only check in the file that puts a window
        # on screen.
        if visible:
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
        else:
            print("  (skipped: hidden-vs-visible comparison -- pass --visible to show a window at 2560,32)")
        nd.stop(ns)
    finally:
        for n in (ns, vis_ns):
            if n:
                st = nd._load_state(n)
                if st and nd._pid_alive(st["pid"]):
                    nd._terminate(st["pid"])


def _is_under_session(path, session):
    return nd._is_under(path, os.path.join(session, "drive", "shots"))


# --- side channels: clipboard, dialogs, shell, network ---------------------------------

class Events:
    """Every reply carries the side-channel events since the previous reply;
    collect them across a script."""

    def __init__(self, ns):
        self.ns = ns
        self.all = {}
        self.tripped = 0

    def send(self, cmd, **kw):
        rep = nd.send(self.ns, cmd, **kw)
        for k, v in (rep.get("events") or {}).items():
            self.all.setdefault(k, []).extend(v)
        self.tripped = rep.get("tripped", self.tripped)
        return rep

    def take(self, k):
        v = self.all.get(k, [])
        self.all[k] = []
        return v


def _seq():
    return ctypes.windll.user32.GetClipboardSequenceNumber()


def sinks(exe):
    print("-- side channels: virtual clipboard, dialog oracle, shell and network stubs --")
    ns = "selftest-sinks-%d" % os.getpid()
    hello = nd.start(ns, hidden=True, fresh=True, exe=exe)
    pid = hello["pid"]
    E = Events(ns)
    try:
        # Clipboard. The real clipboard's change counter must not move across a
        # driven Ctrl+A, Ctrl+C, Ctrl+X, Ctrl+V -- that cannot pass while the real
        # clipboard is touched (each write bumps it).
        seq0 = _seq()
        E.send("type", text="abc")
        for ch in ("ctrl+a", "ctrl+c", "ctrl+x", "ctrl+v", "ctrl+v"):
            E.send("key", chord=ch)
        seq1 = _seq()
        check(seq0 == seq1, "GetClipboardSequenceNumber unchanged across driven Ctrl+A/C/X/V (%d -> %d)" % (seq0, seq1))
        st = E.send("state", sections=["doc"])
        check(st["doc"]["bytes"] == 6, "Ctrl+X then Ctrl+V twice pasted 'abc' twice from the virtual clipboard (bytes %d)" % st["doc"]["bytes"])
        rep = E.send("clipboard", op="get")
        check(rep.get("text") == "abc" and rep.get("has_text") is True, "clipboard get returns the virtual text -- got %r" % rep.get("text"))
        E.send("clipboard", op="set", text="XYZ")
        E.send("key", chord="ctrl+v")
        st = E.send("state", sections=["doc"])
        check(st["doc"]["bytes"] == 9, "clipboard set, then Ctrl+V pastes it (bytes %d)" % st["doc"]["bytes"])
        cl = E.take("clipboard")
        check(any(e["op"] == "set" for e in cl) and any(e["op"] == "get" for e in cl), "events.clipboard records sets and gets (%d events)" % len(cl))
        check(_seq() == seq0, "...and the real clipboard still has not changed")

        # Dialogs. Ctrl+W on a dirty tab with nothing queued: answered at once with
        # Cancel. A modal here would block the loop and this reply would time out.
        t0 = time.monotonic()
        rep = E.send("key", chord="ctrl+w")
        dt = time.monotonic() - t0
        dl = E.take("dialogs")
        check(rep.get("ok") and dt < 5.0, "Ctrl+W on a dirty tab with nothing queued replies promptly (%.2f s)" % dt)
        check(len(dl) == 1 and dl[0]["kind"] == "confirm_discard" and dl[0]["answered"] == "default-cancel", "events.dialogs[0] = confirm_discard, answered default-cancel -- got %r" % dl)
        st = E.send("state", sections=["tabs"])
        check(len(st["tabs"]) == 1, "...and the tab is still open")

        tdir = os.path.join(nd._inst_dir(ns), "files")
        os.makedirs(tdir, exist_ok=True)
        saved = os.path.join(tdir, "saved-as.txt")
        if os.path.exists(saved):
            os.remove(saved)
        rep = E.send("dialog", queue=[{"kind": "save_file", "path": saved}])
        check(rep.get("pending") == 1, "dialog queue: one answer pending")
        E.send("key", chord="ctrl+shift+s")
        dl = E.take("dialogs")
        check(os.path.isfile(saved) and len(dl) == 1 and dl[0]["answered"] == "queued", "Ctrl+Shift+S with save_file queued saves to that path (exists %s, %r)" % (os.path.isfile(saved), dl))
        E.send("type", text="!")
        E.send("dialog", queue=[{"kind": "confirm_discard", "answer": "discard"}])
        E.send("key", chord="ctrl+w")
        st = E.send("state", sections=["tabs", "doc"])
        dl = E.take("dialogs")
        check(len(dl) == 1 and dl[0]["answer"] == "discard" and st["doc"]["bytes"] == 0, "a queued discard closes the dirty tab (a fresh scratch takes its place) -- %r" % dl)

        rep = E.send("key", chord="ctrl+o")
        dl = E.take("dialogs")
        check(rep.get("ok") and len(dl) == 1 and dl[0]["kind"] == "open_file" and dl[0]["answered"] == "default-cancel", "Ctrl+O with nothing queued: open_file, default-cancel -- %r" % dl)
        E.send("dialog", queue=[{"kind": "open_file", "path": saved}])
        E.send("key", chord="ctrl+o")
        st = E.send("state", sections=["tabs"])
        check(any(nd._is_under(t["path"], saved) for t in st["tabs"] if t["path"]), "Ctrl+O with open_file queued opens that file")

        # Shell and network, through the real command palette.
        def palette(name):
            E.send("key", chord="ctrl+p")
            E.send("type", text=">" + name, burst=True)  # '>' is the palette's Commands mode
            st = E.send("state", sections=["overlay"])
            check(st["overlay"]["palette"]["mode"] == "Commands" and st["overlay"]["palette"]["results"] >= 1, "palette '>%s' lists the command (%r)" % (name, st["overlay"]["palette"]))
            E.send("key", chord="enter")

        palette("open logs folder")
        sh = E.take("shell")
        check(len(sh) == 1 and sh[0]["op"] == "open_folder" and sh[0]["target"].lower().endswith("logs"), "Open Logs Folder: events.shell records open_folder, no Explorer -- %r" % sh)
        palette("check for updates")
        rep = E.send("wait", until="idle", timeout_ms=10000)
        check(rep.get("ok"), "wait idle after the update check -- %r" % rep.get("error"))
        st = E.send("state", sections=["notice"])
        nw = E.take("network")
        check(len(nw) == 1 and nw[0]["op"] == "http_get" and nw[0]["result"] == "canned-no-update", "Check for Updates: events.network records http_get, canned -- %r" % nw)
        check("latest version" in st["notice"]["text"], "...and the canned answer reads as up to date (%r)" % st["notice"]["text"])
        check(E.tripped == 0 and not E.take("tripwire"), "no tripwire hit: every real side-channel call was gated (tripped %d)" % E.tripped)
        nd.stop(ns)
    finally:
        if nd._pid_alive(pid):
            nd._terminate(pid)


# --- the virtual clock, wait, autosave ---------------------------------------------------

def clock(exe):
    print("-- clock advance / wait frames|ms|idle, and autosave under the virtual clock --")
    ns = "selftest-clock-%d" % os.getpid()
    hello = nd.start(ns, hidden=True, fresh=True, exe=exe)
    pid = hello["pid"]
    sess = os.path.join(hello["session_dir"], "session.txt")
    try:
        r0 = nd.send(ns, "wait", frames=3)
        r1 = nd.send(ns, "wait", frames=5)
        check(r0["ok"] and r1["frame"] - r0["frame"] >= 5, "wait frames 5 runs at least 5 frames (%d -> %d)" % (r0["frame"], r1["frame"]))
        v0 = r1["vclock_ms"]
        t0 = time.monotonic()
        r2 = nd.send(ns, "wait", ms=300)
        dt = time.monotonic() - t0
        check(r2["ok"] and r2["vclock_ms"] == v0 + 300 and dt >= 0.3, "wait ms 300: real time passes (%.2f s) and the virtual clock moves by exactly 300 (%d -> %d)" % (dt, v0, r2["vclock_ms"]))

        before = os.path.getmtime(sess) if os.path.exists(sess) else None
        nd.send(ns, "type", text="autosave me")
        time.sleep(2.5)  # REAL time past the 2 s debounce: must not save, the clock is virtual
        nd.send(ns, "wait", frames=2)
        mid = os.path.getmtime(sess) if os.path.exists(sess) else None
        check(mid == before, "2.5 s of real time does not autosave: the debounce reads the virtual clock")
        rc = nd.send(ns, "clock", advance_ms=2100)
        after = os.path.getmtime(sess) if os.path.exists(sess) else None
        check(rc["ok"] and rc["vclock_ms"] == r2["vclock_ms"] + 2100, "clock advance 2100 moves the virtual clock (%d)" % rc["vclock_ms"])
        text = ""
        if after is not None:
            with open(sess, "r", encoding="utf-8", errors="replace") as f:
                text = f.read()
        check(after is not None and after != before, "...and the autosave fires in the frame that sees it (session.txt written)")
        rep = nd.send(ns, "wait", until="idle", timeout_ms=5000)
        check(rep["ok"], "wait idle succeeds on a quiet instance -- %r" % rep.get("error"))
        rep = nd.send(ns, "wait", frames=1, ms=5)
        check(not rep["ok"] and rep["error"]["code"] == "bad_args", "wait with two forms is bad_args")
        nd.stop(ns)
    finally:
        if nd._pid_alive(pid):
            nd._terminate(pid)


# --- a client that connects and never sends --------------------------------------------

def stall(exe):
    print("-- a stalled client is dropped after ~5 s; the next client gets through --")
    ns = "selftest-stall-%d" % os.getpid()
    hello = nd.start(ns, hidden=True, fresh=True, exe=exe)
    pid = hello["pid"]
    squatter = None
    try:
        squatter = nd._open_pipe(ns, 5.0)  # connects, never writes
        time.sleep(0.2)
        t0 = time.monotonic()
        try:
            rep = nd.send(ns, "hello")
            err = None
        except nd.DriveError as e:
            rep, err = None, str(e)
        dt = time.monotonic() - t0
        check(rep is not None and rep.get("ok"), "the next client is answered once the squatter is dropped (%.1f s; error %r)" % (dt, err))
        check(rep is not None and 3.5 <= dt <= 9.0, "...after roughly the 5 s stall limit, not the client's 10 s give-up (%.1f s)" % dt)
        check(rep is not None and rep.get("stalled_clients") == 1, "hello counts the dropped client (stalled_clients %r)" % (rep or {}).get("stalled_clients"))
        nd.stop(ns)
    finally:
        if squatter:
            try:
                squatter.close()
            except OSError:
                pass
        if nd._pid_alive(pid):
            nd._terminate(pid)


def busy_message():
    print("-- the client names a busy pipe as busy --")
    # A pipe server of our own with one instance, held by a first client: the
    # second must get "pipe busy", not "no driver".
    k32 = ctypes.windll.kernel32
    k32.CreateNamedPipeW.restype = wt.HANDLE
    ns = "selftest-busy-%d" % os.getpid()
    h = k32.CreateNamedPipeW("\\\\.\\pipe\\" + nd.PIPE_PREFIX + ns, 3, 0, 1, 4096, 4096, 0, None)
    first = None
    try:
        first = open("\\\\.\\pipe\\" + nd.PIPE_PREFIX + ns, "r+b", buffering=0)
        try:
            nd._open_pipe(ns, 1.0)
            msg = ""
        except nd.DriveError as e:
            msg = str(e)
        check(msg.startswith("pipe busy"), "a held pipe is reported as 'pipe busy' -- got %r" % msg)
    finally:
        if first:
            first.close()
        k32.CloseHandle(h)


# --- a second launch in the same namespace ----------------------------------------------

def second(exe):
    print("-- a second driven launch in a live namespace exits 2 and touches nothing --")
    ns = "selftest-second-%d" % os.getpid()
    hello = nd.start(ns, hidden=True, fresh=True, exe=exe)
    pid = hello["pid"]
    try:
        st0 = nd.send(ns, "state", sections=["tabs"])
        run_exe = hello["client"]["exe"]
        env = dict(os.environ)
        env["NEWTPAD_SESSION_DIR"] = os.path.join(nd._inst_dir(ns), "session2")
        env.pop("NEWTPAD_DRIVE", None)
        f = os.path.join(nd._inst_dir(ns), "files", "second.txt")
        os.makedirs(os.path.dirname(f), exist_ok=True)
        with open(f, "w") as fh:
            fh.write("x")
        code, out = _run_copy(run_exe, ["drive", "--pipe", ns, "--hidden", "--idle-exit", "2", f], env)
        check(code == 2 and "already has a driven instance" in out, "the second launch exits 2 with the reason (got %d: %s)" % (code, out.strip()[:160]))
        st1 = nd.send(ns, "state", sections=["tabs", "window"])
        check(len(st1["tabs"]) == len(st0["tabs"]), "the first instance gained no tab (%d -> %d)" % (len(st0["tabs"]), len(st1["tabs"])))
        check(st1["window"]["visible"] is False, "...and is still hidden")
        nd.stop(ns)
    finally:
        if nd._pid_alive(pid):
            nd._terminate(pid)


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


# --- T7: the MCP server ------------------------------------------------------------------

def mcp_smoke():
    print("-- T7: the MCP server over stdio (tools/drive/mcp_smoke.py) --")
    p = subprocess.run([sys.executable, os.path.join(os.path.dirname(os.path.abspath(__file__)), "mcp_smoke.py")],
                       capture_output=True, timeout=300)
    out = p.stdout.decode("utf-8", "replace")
    for line in out.splitlines():
        if "FAIL" in line:
            print(line)
    check(p.returncode == 0, "mcp_smoke: %s" % (out.strip().splitlines() or ["no output"])[-1])


# --- main ----------------------------------------------------------------------------

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--exe", default=nd.DEFAULT_EXE)
    ap.add_argument("--only", default=None, help="t2 refuse t3 sinks clock stall busy second t4 mcp release")
    ap.add_argument("--release-exe", default=None)
    ap.add_argument("--visible", action="store_true", help="also run the one check that SHOWS a window (at 2560,32, never activated)")
    a = ap.parse_args()
    groups = {"t2": lambda: t2(a.exe), "refuse": lambda: refuse(a.exe), "t3": lambda: t3(a.exe, a.visible),
              "sinks": lambda: sinks(a.exe), "clock": lambda: clock(a.exe), "stall": lambda: stall(a.exe),
              "busy": busy_message, "second": lambda: second(a.exe),
              "t4": lambda: seamtest.t4(a.exe, check), "mcp": mcp_smoke}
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
    # THIS run's instances only: a namespace directory with "selftest" in it that
    # ends in -<our pid>. Matching any "selftest" path failed a run whenever another
    # selftest was running at the same time -- each saw the other's live instances.
    mine = "-%d" % os.getpid()
    ours = [p for p, x in left if any("selftest" in c and c.endswith(mine) for c in x.replace("/", "\\").split("\\"))]
    check(not ours, "no selftest instance of this run is left running")
    print("selftest: %s" % ("all ok" if BAD[0] == 0 else "FAIL -- %d failure(s)" % BAD[0]))
    return 1 if BAD[0] else 0


if __name__ == "__main__":
    sys.exit(main())
