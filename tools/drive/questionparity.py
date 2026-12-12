"""Old-vs-new proof for the in-app question dialog (Hearth batch 7, HANDOFF 6el).

    python tools\\drive\\questionparity.py --old build\\old\\newtpad.exe [--new build\\newtpad.exe]

Every question that was a Win32 message box at v0.123.0 is driven to the same end
state through both builds: the old one answers its message box through the
dialog oracle; the new one answers the in-app question -- through the same
oracle, AND through the keys a user presses (Enter on the default, Esc), which
must land where the message box's default and its Esc landed. Each row compares
the tabs (name, edited) and every file on disk afterwards. Then the cases only
the new build can be asked about: the window closed and the process killed while
a question is up (nothing lost on restart), and a second instance's file handed
over while a question is up (it waits, then opens).

Every instance is hidden and namespaced `hearth7-*`. `--old` is a debug build of
v0.123.0 under <repo>\\build (the driver runs nothing else).
"""
import argparse
import json
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import newtpad_drive as nd  # noqa: E402

FAILS = []


def check(ok, label):
    print("  %-4s %s" % ("ok" if ok else "FAIL", label))
    if not ok:
        FAILS.append(label)


def same(o, n):
    """old == new, printing every part that differs."""
    if o == n:
        return True
    for k in sorted(set(o) | set(n)):
        if o.get(k) == n.get(k):
            continue
        if isinstance(o.get(k), dict) and isinstance(n.get(k), dict):
            for kk in sorted(set(o[k]) | set(n[k])):
                if o[k].get(kk) != n[k].get(kk):
                    print("       %s/%s: old %r  new %r" % (k, kk, o[k].get(kk), n[k].get(kk)))
        else:
            print("       %s: old %r  new %r" % (k, o.get(k), n.get(k)))
    return False


def fixture_dir():
    d = os.path.join(os.environ.get("TEMP", "."), "newtpad-hearth7-fixtures")
    os.makedirs(d, exist_ok=True)
    return d


def write(name, data):
    p = os.path.join(fixture_dir(), name)
    with open(p, "wb") as f:
        f.write(data)
    return p


def buffers(ns):
    """Every tab's text, through the virtual clipboard (Ctrl+A, Ctrl+C on each)."""
    # "tabs" alone: v0.123.0 has no "question" section. Both builds go through the
    # same keys, so the selection they leave in the store is the same too.
    st = nd.send(ns, "state", sections=["tabs"])
    out = []
    for _ in st.get("tabs", []):
        nd.send(ns, "clipboard", op="set", text="")
        # Esc first: with the find card focused, Ctrl+A selects its field since
        # batch 7 (by decision), which is not what this reads.
        nd.send(ns, "key", chord="esc")
        nd.send(ns, "key", chord="ctrl+a")
        nd.send(ns, "key", chord="ctrl+c")
        out.append(nd.send(ns, "clipboard", op="get").get("text"))
        nd.send(ns, "key", chord="ctrl+tab")
    return out


def store(ns):
    """The session store after the hot-exit save: session.txt and closed.txt with the
    instance's own directory and the file times normalised away, and each backup."""
    import re
    sd = nd._load_state(ns)["session"]
    inst = nd._inst_dir(ns)
    out = {}
    for name in ("session.txt", "closed.txt"):
        p = os.path.join(sd, name)
        if os.path.exists(p):
            t = open(p, "rb").read().decode("utf-8", "replace").replace(inst, "<inst>")
            out[name] = re.sub(r"\b\d{12,}\b", "<t>", t)
    bd = os.path.join(sd, "backups")
    for n in sorted(os.listdir(bd)) if os.path.isdir(bd) else []:
        out["backups/" + n] = open(os.path.join(bd, n), "rb").read()
    return out


def end_state(ns):
    st = nd.send(ns, "state", sections=["tabs"])
    # A new tab is "Untitled" from v0.129.0 (UI spec 4.4) and "untitled" before:
    # the old build and the new one are compared on one spelling.
    tabs = [("untitled" if t.get("label") == "Untitled" else t.get("label"), bool(t.get("dirty"))) for t in st.get("tabs", [])]
    files = {}
    fd = os.path.join(nd._inst_dir(ns), "files")
    for n in sorted(os.listdir(fd)) if os.path.isdir(fd) else []:
        with open(os.path.join(fd, n), "rb") as f:
            files[n] = f.read()
    return {"tabs": tabs, "files": files, "text": buffers(ns)}


def run(exe, ns, files, steps):
    """Start hidden, run `steps(ns)`, return the end state: the tabs, every file on
    disk, every tab's text, and (after the hot-exit save) the session store."""
    fd = os.path.join(nd._inst_dir(ns), "files")
    if os.path.isdir(fd):
        import shutil
        for _ in range(50):  # each run sees only its own files; a stopped process may still hold one briefly
            shutil.rmtree(fd, ignore_errors=True)
            if not os.path.isdir(fd):
                break
            time.sleep(0.1)
    nd.start(ns, files=files, hidden=True, size="1000,700", exe=exe, fresh=True)
    try:
        steps(ns)
        nd.send(ns, "wait", frames=3)
        e = end_state(ns)
    finally:
        nd.stop(ns)
    e["store"] = store(ns)
    return e


def q(ns, *entries):
    nd.send(ns, "dialog", clear=True, queue=[e for e in entries])


def dlg(kind, answer=None, path=None):
    e = {"kind": kind}
    if answer is not None:
        e["answer"] = answer
    if path is not None:
        e["path"] = path
    return e


def palette(ns, name):
    nd.send(ns, "key", chord="ctrl+p")
    nd.send(ns, "type", text=name)
    nd.send(ns, "key", chord="enter")


def edit_end(ns, text):
    nd.send(ns, "key", chord="ctrl+end")
    nd.send(ns, "type", text=text)


def new_by_keys(ns, kind, key):
    """The new build, answered by a key on the in-app question (held for it)."""
    st = nd.send(ns, "state", sections=["question"])
    qq = st.get("question")
    if not qq:
        return "no question shown"
    # The question's guard: no key is an answer until 250 ms after it appeared
    # (the driver's virtual clock) and every key down then has come up.
    nd.send(ns, "clock", advance_ms=300)
    nd.send(ns, "key", chord=key)
    return ""


# --- the cases ---------------------------------------------------------------------

def case_close(old, new):
    print("-- Close Tab (Ctrl+W) on an edited file: confirm_discard --")
    src = write("close.txt", b"line one\nline two\n")
    for ans, key in (("save", "enter"), ("discard", None), ("cancel", "esc")):
        def old_steps(ns, ans=ans):
            edit_end(ns, "EDIT")
            q(ns, dlg("confirm_discard", ans))
            nd.send(ns, "key", chord="ctrl+w")
        o = run(old, "hearth7-old", [src], old_steps)
        n = run(new, "hearth7-new", [src], old_steps)
        check(same(o, n), "oracle %-8s old == new: tabs %r, close.txt %r" % (ans, n["tabs"], n["files"].get("close.txt")))
        if key:
            def key_steps(ns, key=key):
                edit_end(ns, "EDIT")
                q(ns, dlg("confirm_discard", "hold"))
                nd.send(ns, "key", chord="ctrl+w")
                why = new_by_keys(ns, "Close_Tab", key)
                if why:
                    check(False, why)
            k = run(new, "hearth7-new", [src], key_steps)
            check(same(o, k), "new %-5s == old %-8s (the box's %s): tabs %r" % (key.capitalize(), ans, "default" if key == "enter" else "Esc", k["tabs"]))


def case_letters(old, new):
    print("-- Close Tab: the keys that must NOT answer, and the one that does --")
    src = write("letters.txt", b"line one\n")

    def old_steps(ans):
        def f(ns):
            edit_end(ns, "EDIT")
            q(ns, dlg("confirm_discard", ans))
            nd.send(ns, "key", chord="ctrl+w")
        return f
    o_cancel = run(old, "hearth7-old", [src], old_steps("cancel"))
    o_discard = run(old, "hearth7-old", [src], old_steps("discard"))
    # (keys, settle first, what it must equal)
    rows = (
        (["w"], True, "cancel", "a bare W (the Ctrl+W letter) after the guard"),
        (["alt+w"], True, "cancel", "Alt+W"),
        (["o"], True, "cancel", "a bare O (the discard's letter needs Alt)"),
        (["enter"], False, "cancel", "Enter at once (inside the 250 ms guard)"),
        (["alt+o"], False, "cancel", "Alt+O at once (inside the guard)"),
        (["alt+o"], True, "discard", "Alt+O after the guard: Close without saving"),
        (["tab", "enter"], True, "discard", "Tab, Enter after the guard: Close without saving"),
    )
    for keys, settle, want, what in rows:
        def ks(ns, keys=keys, settle=settle):
            edit_end(ns, "EDIT")
            q(ns, dlg("confirm_discard", "hold"))
            nd.send(ns, "key", chord="ctrl+w")
            if settle:
                nd.send(ns, "clock", advance_ms=300)
            for k in keys:
                nd.send(ns, "key", chord=k)
            # Whatever is still up is cancelled the safe way, as the old Cancel.
            if nd.send(ns, "state", sections=["question"]).get("question") is not None:
                nd.send(ns, "key", chord="esc")
        k = run(new, "hearth7-new", [src], ks)
        check(same(o_cancel if want == "cancel" else o_discard, k), "%-48s == old %-7s: tabs %r" % (what, want, k["tabs"]))


def case_long_path(new):
    # New build only. The command line cannot carry this name at all: neither
    # build opens a non-ASCII path given as an argument (os.args arrives through
    # the ANSI code page -- a pre-existing bug, HANDOFF §6el review round), so the
    # file is handed over the way a second instance hands it, which v0.123.0's
    # driver did not have.
    print("-- a >300-byte path: Close -> Save -> the lossy question (new build) --")
    name = "\u0436" * 118 + ".txt"  # 236 UTF-8 bytes of name; the instance dir makes it >300
    for ans, want in (("anyway", b"caf\xe9\na?b"), ("utf8", "caf\u00e9\na\u2192b".encode("utf-8"))):
        ns = "hearth7-new"
        nd.start(ns, hidden=True, size="1000,700", exe=new, fresh=True)
        try:
            path = nd.dialog_path(ns, name)
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path, "wb") as f:
                f.write(b"caf\xe9\n")  # Windows-1252
            before = set(os.listdir(os.path.dirname(path)))  # a fresh start keeps earlier rows' files
            nd.send(ns, "open", path=path)
            nd.send(ns, "wait", frames=3)
            edit_end(ns, "a\u2192b")
            q(ns, dlg("confirm_discard", "save"), dlg("confirm_lossy_encoding", ans))
            nd.send(ns, "key", chord="ctrl+w")
            nd.send(ns, "wait", frames=3)
            e = end_state(ns)
        finally:
            nd.stop(ns)
        e["files"] = {k: v for k, v in e["files"].items() if k == name or k not in before}
        check(len(path.encode("utf-8")) > 300 and sorted(e["files"]) == [name] and e["files"][name] == want and e["tabs"] == [("untitled", False)],
              "%-6s a %d-byte path: saved to the file itself %r, nothing else written (%d files), the tab closed %r" % (ans, len(path.encode("utf-8")), e["files"].get(name), len(e["files"]), e["tabs"]))


def case_untitled(old, new):
    print("-- Close Tab on an untitled tab: Save goes through the picker --")
    for ans in ("save", "discard", "cancel"):
        def steps(ns, ans=ans):
            nd.send(ns, "type", text="scratch text")
            ents = [dlg("confirm_discard", ans)]
            if ans == "save":
                ents.append(dlg("save_file", "ok", nd.dialog_path(ns, "picked.txt")))
            q(ns, *ents)
            nd.send(ns, "key", chord="ctrl+w")
        o = run(old, "hearth7-old", [], steps)
        n = run(new, "hearth7-new", [], steps)
        check(same(o, n), "oracle %-8s old == new: tabs %r, files %r" % (ans, n["tabs"], sorted(n["files"])))


def case_reload(old, new):
    print("-- Reload from Disk on an edited file: confirm_discard (only No reloaded) --")
    src = write("reload.txt", b"disk text\n")
    for ans in ("save", "discard", "cancel"):
        def steps(ns, ans=ans):
            edit_end(ns, "EDIT")
            q(ns, dlg("confirm_discard", ans))
            palette(ns, "Reload from Disk")
        o = run(old, "hearth7-old", [src], steps)
        n = run(new, "hearth7-new", [src], steps)
        check(same(o, n), "oracle %-8s old == new: tabs %r" % (ans, n["tabs"]))
    for key, ans in (("enter", "cancel"), ("esc", "cancel")):
        # The box's default was No (reload); the new question focuses Cancel, so
        # Enter keeps the edits. A deliberate change: Enter must not lose data.
        def ks(ns, key=key):
            edit_end(ns, "EDIT")
            q(ns, dlg("confirm_discard", "hold"))
            palette(ns, "Reload from Disk")
            why = new_by_keys(ns, "Reload", key)
            if why:
                check(False, why)
        k = run(new, "hearth7-new", [src], ks)
        check(k["tabs"] == [("reload.txt", True)], "new %-5s keeps the edits (Cancel is focused): tabs %r" % (key.capitalize(), k["tabs"]))


def case_reopen(old, new):
    print("-- Reopen as Windows-1252 on an edited file: confirm_reopen --")
    src = write("reopen.txt", "café\n".encode("utf-8"))
    for ans in ("yes", "no"):
        def steps(ns, ans=ans):
            edit_end(ns, "EDIT")
            q(ns, dlg("confirm_reopen", ans))
            palette(ns, "Reopen as Windows-1252")
        o = run(old, "hearth7-old", [src], steps)
        n = run(new, "hearth7-new", [src], steps)
        check(same(o, n), "oracle %-4s old == new: tabs %r" % (ans, n["tabs"]))


def case_lossy(old, new):
    print("-- Save a Windows-1252 file with an arrow in it: confirm_lossy_encoding --")
    src = write("lossy.txt", b"caf\xe9\n")  # not UTF-8: opens as Windows-1252
    for ans, key in (("utf8", "enter"), ("anyway", None), ("cancel", "esc")):
        def steps(ns, ans=ans):
            edit_end(ns, "a→b")
            q(ns, dlg("confirm_lossy_encoding", ans))
            nd.send(ns, "key", chord="ctrl+s")
        o = run(old, "hearth7-old", [src], steps)
        n = run(new, "hearth7-new", [src], steps)
        check(same(o, n), "oracle %-7s old == new: lossy.txt %r" % (ans, n["files"].get("lossy.txt")))
        if key:
            def ks(ns, key=key):
                edit_end(ns, "a→b")
                q(ns, dlg("confirm_lossy_encoding", "hold"))
                nd.send(ns, "key", chord="ctrl+s")
                why = new_by_keys(ns, "Lossy_Encoding", key)
                if why:
                    check(False, why)
            k = run(new, "hearth7-new", [src], ks)
            check(same(o, k), "new %-5s == old %-7s: lossy.txt %r" % (key.capitalize(), ans, k["files"].get("lossy.txt")))


def case_replace(old, new):
    print("-- Replace all in every tab: confirm_question --")
    a = write("ra.txt", b"ERROR one\n")
    b = write("rb.txt", b"ERROR two ERROR\n")

    def setup(ns):
        nd.send(ns, "key", chord="ctrl+h")
        nd.send(ns, "type", text="ERROR")
        nd.send(ns, "key", chord="alt+a")  # Find in All Tabs
        nd.send(ns, "key", chord="tab")
        nd.send(ns, "type", text="FAULT")
        nd.send(ns, "wait", until="idle", timeout_ms=3000)

    for ans in ("yes", "no"):
        def steps(ns, ans=ans):
            setup(ns)
            q(ns, dlg("confirm_question", ans))
            nd.send(ns, "key", chord="ctrl+alt+enter")
            nd.send(ns, "key", chord="ctrl+s")
            nd.send(ns, "key", chord="ctrl+tab")
            nd.send(ns, "key", chord="ctrl+s")
        o = run(old, "hearth7-old", [a, b], steps)
        n = run(new, "hearth7-new", [a, b], steps)
        check(same(o, n), "oracle %-3s old == new: tabs %r, files %r" % (ans, n["tabs"], n["files"]))


# --- new-only: the window, the process and the other instance during a question ---

def case_close_window(new):
    print("-- the window closed while a question shows: hot exit keeps the text --")
    src = write("wc.txt", b"base\n")
    ns = "hearth7-wc"
    nd.start(ns, files=[src], hidden=True, size="1000,700", exe=new, fresh=True)
    sess = nd._load_state(ns)["session"]
    edit_end(ns, "UNSAVED")
    q(ns, dlg("confirm_discard", "hold"))
    nd.send(ns, "key", chord="ctrl+w")
    up = nd.send(ns, "state", sections=["question"]).get("question") is not None
    r = nd.stop(ns)  # quit mode=close: WM_CLOSE
    nd.start(ns, hidden=True, size="1000,700", exe=new, session=sess)
    st = nd.send(ns, "state", sections=["tabs", "question"])
    nd.stop(ns)
    tabs = [(t.get("label"), bool(t.get("dirty"))) for t in st.get("tabs", [])]
    check(up and r["exited"] and not r["killed"] and ("wc.txt", True) in tabs and st.get("question") is None,
          "a question up, WM_CLOSE: the process exits (killed %r), the restart restores wc.txt edited %r, no question" % (r["killed"], tabs))


def case_close_same_frame(new):
    print("-- Close without saving recorded in the SAME frame as WM_CLOSE: it does not run --")
    for role in ("other", "primary"):
        src = write("sf.txt", b"base\n")
        ns = "hearth7-sf"
        nd.start(ns, files=[src], hidden=True, size="1000,700", exe=new, fresh=True)
        sess = nd._load_state(ns)["session"]
        edit_end(ns, "UNSAVED")
        q(ns, dlg("confirm_discard", "hold"))
        nd.send(ns, "key", chord="ctrl+w")
        nd.send(ns, "clock", advance_ms=300)
        try:
            nd.send(ns, "answer", role=role, then_close=True)
        except Exception:
            pass  # the window may be gone before the reply
        r = nd.stop(ns)
        nd.start(ns, hidden=True, size="1000,700", exe=new, session=sess)
        st = nd.send(ns, "state", sections=["tabs", "question"])
        nd.stop(ns)
        tabs = [(t.get("label"), bool(t.get("dirty"))) for t in st.get("tabs", [])]
        disk = open(os.path.join(nd._inst_dir(ns), "files", "sf.txt"), "rb").read() if os.path.exists(os.path.join(nd._inst_dir(ns), "files", "sf.txt")) else None
        check(("sf.txt", True) in tabs and disk == b"base\n" and st.get("question") is None,
              "answer %-7s + WM_CLOSE in one frame: nothing runs; the restart restores sf.txt edited %r, disk %r" % (role, tabs, disk))


def restart_doc(ns, new, sess):
    nd.start(ns, hidden=True, size="1000,700", exe=new, session=sess)
    st = nd.send(ns, "state", sections=["tabs", "doc", "question"])
    nd.stop(ns)
    return st


def case_end_session(new):
    print("-- logoff: WM_QUERYENDSESSION / WM_ENDSESSION write the snapshot at once --")
    src = write("es.txt", b"base\n")
    ns = "hearth7-es"
    # (a) the query alone, typed a moment before (well inside the 2 s debounce),
    # with a question up; then the process is ended.
    nd.start(ns, files=[src], hidden=True, size="1000,700", exe=new, fresh=True)
    sess = nd._load_state(ns)["session"]
    edit_end(ns, "QUERY")
    q(ns, dlg("confirm_discard", "hold"))
    nd.send(ns, "key", chord="ctrl+w")
    rep = nd.send(ns, "endsession", phase="query")
    up = nd.send(ns, "state", sections=["question"]).get("question") is not None
    nd.stop(ns, kill=True)
    st = restart_doc(ns, new, sess)
    tabs = [(t.get("label"), bool(t.get("dirty"))) for t in st.get("tabs", [])]
    check(rep.get("answered") is True and up and ("es.txt", True) in tabs and st["doc"].get("bytes") == len("base\nQUERY"),
          "query answered yes (%r) with a question up (%r); killed at once, the restart has es.txt edited %r, %r bytes" % (rep.get("answered"), up, tabs, st["doc"].get("bytes")))
    # (b) typing between the query and the end: WM_ENDSESSION flushes it too.
    nd.start(ns, files=[src], hidden=True, size="1000,700", exe=new, fresh=True)
    sess = nd._load_state(ns)["session"]
    edit_end(ns, "ONE")
    nd.send(ns, "endsession", phase="query")
    nd.send(ns, "type", text="TWO")
    nd.send(ns, "endsession", phase="end")
    nd.stop(ns, kill=True)
    st = restart_doc(ns, new, sess)
    check(st["doc"].get("bytes") == len("base\nONETWO"),
          "typed after the query, flushed by WM_ENDSESSION: the restart has %r bytes (want %d)" % (st["doc"].get("bytes"), len("base\nONETWO")))


def case_continuous(new):
    print("-- typing that never pauses 2 s still snapshots (at most every 10 s) --")
    src = write("ct.txt", b"base\n")
    ns = "hearth7-ct"
    nd.start(ns, files=[src], hidden=True, size="1000,700", exe=new, fresh=True)
    sess = nd._load_state(ns)["session"]
    nd.send(ns, "key", chord="ctrl+end")
    for _ in range(14):  # 14 x 0.9 s of virtual time, never 2 s idle
        nd.send(ns, "type", text="x")
        nd.send(ns, "clock", advance_ms=900)
        nd.send(ns, "wait", frames=1)
    nd.stop(ns, kill=True)
    st = restart_doc(ns, new, sess)
    tabs = [(t.get("label"), bool(t.get("dirty"))) for t in st.get("tabs", [])]
    b = st["doc"].get("bytes") or 0
    check(("ct.txt", True) in tabs and b >= len("base\n") + 10,
          "12.6 s of typing, killed: the restart has ct.txt edited %r with %d bytes (>= %d)" % (tabs, b, len("base\n") + 10))


def case_kill(new):
    print("-- killed while a question shows: the autosave kept running --")
    src = write("kill.txt", b"base\n")
    ns = "hearth7-kill"
    nd.start(ns, files=[src], hidden=True, size="1000,700", exe=new, fresh=True)
    sess = nd._load_state(ns)["session"]
    q(ns, dlg("confirm_discard", "hold"))
    edit_end(ns, "X")
    nd.send(ns, "key", chord="ctrl+w")
    # Typed while the question is up: must NOT reach the text.
    nd.send(ns, "type", text="behind")
    st0 = nd.send(ns, "state", sections=["doc", "question"])
    nd.send(ns, "clock", advance_ms=3000)  # past the autosave's 2 s
    nd.send(ns, "wait", frames=5)
    r = nd.stop(ns, kill=True)
    nd.start(ns, hidden=True, size="1000,700", exe=new, session=sess)
    st = nd.send(ns, "state", sections=["tabs"])
    nd.stop(ns)
    tabs = [(t.get("label"), bool(t.get("dirty"))) for t in st.get("tabs", [])]
    check(st0.get("question") is not None and st0["doc"].get("bytes") == len("base\nX"),
          "typing while the question shows changes nothing (%r bytes)" % st0["doc"].get("bytes"))
    check(r["killed"] and ("kill.txt", True) in tabs,
          "killed with the question up; the restart restores kill.txt edited (%r)" % tabs)


def case_second_instance(new):
    print("-- a file handed over by a second instance while a question shows: it waits --")
    src = write("si.txt", b"base\n")
    ns = "hearth7-si"
    nd.start(ns, files=[src], hidden=True, size="1000,700", exe=new, fresh=True)
    try:
        # A second file in the instance's scratch, not open: the hand-over opens it.
        with open(os.path.join(nd._inst_dir(ns), "files", "si-other.txt"), "wb") as f:
            f.write(b"other\n")
        edit_end(ns, "E")
        q(ns, dlg("confirm_discard", "hold"))
        nd.send(ns, "key", chord="ctrl+w")
        rep = nd.send(ns, "open", path=nd.dialog_path(ns, "si-other.txt"))
        nd.send(ns, "wait", frames=5)
        st = nd.send(ns, "state", sections=["tabs", "question"])
        waiting = [t.get("label") for t in st.get("tabs", [])]
        nd.send(ns, "key", chord="esc")
        nd.send(ns, "wait", frames=5)
        st2 = nd.send(ns, "state", sections=["tabs", "question"])
        after = [t.get("label") for t in st2.get("tabs", [])]
        check(rep.get("ok") and st.get("question") is not None and "si-other.txt" not in waiting,
              "while the question shows the hand-over waits (tabs %r)" % waiting)
        check(st2.get("question") is None and "si-other.txt" in after and "si.txt" in after,
              "answered (Esc): the hand-over opens, the asked-about tab stays (tabs %r)" % after)
    finally:
        nd.stop(ns)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--old", required=True)
    ap.add_argument("--new", default=nd.DEFAULT_EXE)
    ap.add_argument("--only", default="")
    a = ap.parse_args()
    old, new = os.path.abspath(a.old), os.path.abspath(a.new)
    cases = [
        ("close", lambda: case_close(old, new)),
        ("letters", lambda: case_letters(old, new)),
        ("longpath", lambda: case_long_path(new)),
        ("untitled", lambda: case_untitled(old, new)),
        ("reload", lambda: case_reload(old, new)),
        ("reopen", lambda: case_reopen(old, new)),
        ("lossy", lambda: case_lossy(old, new)),
        ("replace", lambda: case_replace(old, new)),
        ("closewindow", lambda: case_close_window(new)),
        ("sameframe", lambda: case_close_same_frame(new)),
        ("endsession", lambda: case_end_session(new)),
        ("continuous", lambda: case_continuous(new)),
        ("kill", lambda: case_kill(new)),
        ("secondinstance", lambda: case_second_instance(new)),
    ]
    for name, f in cases:
        if a.only and name not in a.only.split(","):
            continue
        f()
    print("questionparity: %s" % ("all ok" if not FAILS else "FAIL -- %d failure(s)" % len(FAILS)))
    return 1 if FAILS else 0


if __name__ == "__main__":
    sys.exit(main())
