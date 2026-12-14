"""Trusted servers through the REAL frame loop (HANDOFF 6ey). Every instance is
HIDDEN. Standard library only.

    python tools/drive/trustedtest.py

trusttest (the headless mode) proves the producer, the list and the question's
continuation in-process; this proves the main loop gives them a real Ctrl+click,
a real answer and a real Settings click:

  1. A Ctrl+click on a link to an allowed server reveals it (the driver records
     the shell launch as a `shell` event) and asks nothing.
  2. A Ctrl+click on a link to a server that is not allowed asks first, naming
     the server; Cancel opens nothing; "Always open from ..." opens it once and
     writes the server to settings.txt; the next click asks nothing.
  3. Settings > Advanced lists the server; the Remove drawn on its row is the
     control a click there reaches (the seam), and it empties the list.

A driven instance's zone map is the fake one (drive.odin: `*.intranet.test` is
Local intranet, anything else Internet), so Windows is never asked about a name,
and the shell launch is recorded, not made. Nothing leaves the process.
"""

import argparse
import os
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import newtpad_drive as nd  # noqa: E402

NOTE = (
    "Plans are on the intranet: \\\\files.intranet.test\\share\\plan.txt today.\n"
    "The draft is on \\\\evil.invalid\\share\\draft.txt maybe.\n"
)


class Run:
    def __init__(self, exe):
        self.exe = exe
        self.ns = "trusted-%d" % os.getpid()
        self.shell = []

    def send(self, cmd, **kw):
        rep = nd.send(self.ns, cmd, **kw)
        ev = rep.get("events", {}) if isinstance(rep, dict) else {}
        self.shell += ev.get("shell", [])
        return rep

    def layout(self):
        rep = self.send("layout")
        if not rep.get("ok"):
            raise nd.DriveError("layout failed: %r" % rep.get("error"))
        return {w["name"]: w for w in rep["widgets"]}

    def question(self):
        return self.send("state", sections=["question"]).get("question")

    def settings_txt(self):
        sess = nd._load_state(self.ns)["session"]
        for root, _, files in os.walk(sess):
            if "settings.txt" in files:
                with open(os.path.join(root, "settings.txt"), encoding="utf-8") as f:
                    return f.read()
        return ""

    def trusted(self):
        for line in self.settings_txt().splitlines():
            if line.startswith("trusted_servers"):
                return line[len("trusted_servers"):].strip()
        return None

    def links(self):
        return sorted((w for n, w in self.layout().items() if n.startswith("link[")), key=lambda w: (w["y"], w["x"]))

    def ctrl_click(self, w):
        x, y = w["x"] + w["w"] // 2, w["y"] + w["h"] // 2
        self.send("mouse", **nd.mouse_args("click", x=x, y=y, mods=("ctrl",)))
        self.send("wait", frames=3)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--exe", default=nd.DEFAULT_EXE)
    a = ap.parse_args()
    bad = [0]

    def check(cond, label):
        if not cond:
            bad[0] += 1
        print("  %-4s %s" % ("ok" if cond else "FAIL", label), flush=True)
        return cond

    tmp = tempfile.mkdtemp(prefix="trusted-")
    path = os.path.join(tmp, "servers.txt")
    with open(path, "w", newline="") as f:
        f.write(NOTE)
    R = Run(a.exe)
    try:
        nd.start(R.ns, files=[path], hidden=True, fresh=True, exe=a.exe, size="1000,700")
        R.send("wait", until="idle", timeout_ms=10000)
        R.send("wait", frames=3)

        print("-- both network links are decorated (by shape) --")
        ls = R.links()
        check(len(ls) == 2, "two links on the page (%d)" % len(ls))
        if len(ls) != 2:
            return 1
        good, evil = ls

        print("-- an allowed server: revealed, no question --")
        R.shell = []
        R.ctrl_click(good)
        check(R.question() is None, "no question")
        check(len(R.shell) == 1 and "files.intranet.test" in str(R.shell[0]),
              "one shell launch, for the intranet file (%r)" % R.shell)

        print("-- a server that is not allowed: the question --")
        R.shell = []
        R.send("dialog", clear=True, queue=[{"kind": "confirm_network", "answer": "hold"}])
        R.ctrl_click(evil)
        q = R.question()
        check(q is not None and q.get("oracle") == "confirm_network", "a question shows (%r)" % (q and q.get("oracle")))
        if q:
            check(q.get("title") == "Open a link to evil.invalid?", "its title names the server (%r)" % q.get("title"))
            check(q.get("buttons") == ["Open", "Always open from evil.invalid", "Cancel"], "its buttons (%r)" % q.get("buttons"))
            check(q.get("default") == 2, "Cancel is the default (%r)" % q.get("default"))
            check("Windows sends your sign-in to evil.invalid" in q.get("body", ""), "its body says what Windows sends (%r)" % q.get("body"))
            check("If you select Always open, pictures from it also show with no question." in q.get("body", ""),
                  "its body says Always also shows that computer's pictures (%r)" % q.get("body"))
        check(not R.shell, "nothing is opened while it shows (%r)" % R.shell)
        R.send("clock", advance_ms=300)
        R.send("key", chord="esc")
        R.send("wait", frames=3)
        check(R.question() is None and not R.shell and R.trusted() in (None, ""),
              "Esc: the question goes, nothing opens, the list is empty (%r)" % R.trusted())

        print("-- Always open, clicked on the button --")
        R.send("dialog", clear=True, queue=[{"kind": "confirm_network", "answer": "hold"}])
        R.ctrl_click(evil)
        R.send("clock", advance_ms=300)
        btn = R.layout().get("question.button[1]")
        check(btn is not None and btn.get("label") == "Always open from evil.invalid", "the Always button is drawn (%r)" % (btn and btn.get("label")))
        if btn:
            R.send("mouse", **nd.mouse_args("click", on="question.button[1]"))
            R.send("wait", frames=4)
        check(R.question() is None, "the question is answered")
        check(len(R.shell) == 1 and "evil.invalid" in str(R.shell[0]), "the link opened once (%r)" % R.shell)
        check(R.trusted() == "evil.invalid", "settings.txt: trusted_servers %r" % R.trusted())
        R.shell = []
        R.ctrl_click(evil)
        check(R.question() is None and len(R.shell) == 1, "the next Ctrl+click opens with no question (%r)" % R.shell)

        print("-- Settings > Advanced: the list, and Remove where it is drawn --")
        R.send("key", chord="ctrl+,")
        R.send("wait", frames=3)
        L = R.layout()
        nav = [w for n, w in L.items() if n.startswith("settings.nav[") and w.get("label") == "Advanced"]
        check(len(nav) == 1, "the Advanced section is in the nav")
        if nav:
            R.send("mouse", **nd.mouse_args("click", x=nav[0]["x"] + nav[0]["w"] // 2, y=nav[0]["y"] + nav[0]["h"] // 2))
            R.send("wait", frames=3)
        L = R.layout()
        rows = {w["label"]: (n, w) for n, w in L.items() if n.startswith("settings.row[")}
        check("Trusted computers" in rows and "evil.invalid" in rows, "the rows: Trusted computers, evil.invalid (%r)" % sorted(rows))
        rm = [(n, w) for n, w in L.items() if w.get("label") == "Trusted_Remove_0"]
        check(len(rm) == 1, "one Remove control (%r)" % [n for n, _ in rm])
        if rm and "evil.invalid" in rows:
            rn, rw = rm[0]
            _, row = rows["evil.invalid"]
            inside = row["y"] <= rw["y"] and rw["y"] + rw["h"] <= row["y"] + row["h"] + 1
            check(inside, "the Remove sits on the evil.invalid row (remove y %d..%d, row y %d..%d)" % (rw["y"], rw["y"] + rw["h"], row["y"], row["y"] + row["h"]))
            R.send("mouse", **nd.mouse_args("click", on=rn))
            R.send("wait", frames=3)
            check(R.trusted() == "", "Remove: settings.txt has an empty list (%r)" % R.trusted())
            L2 = R.layout()
            rows2 = {w["label"] for n, w in L2.items() if n.startswith("settings.row[")}
            check("evil.invalid" not in rows2 and "Trusted computers" in rows2, "the row is gone, the empty list's row stays")
        R.send("key", chord="esc")
        R.send("wait", frames=2)
        R.shell = []
        R.send("dialog", clear=True, queue=[{"kind": "confirm_network", "answer": "cancel"}])
        R.ctrl_click(evil)
        check(not R.shell, "removed: the next Ctrl+click asks again (oracle cancel: nothing opens)")
    finally:
        try:
            nd.stop(R.ns, kill=True)
        except nd.DriveError:
            pass
    print("trustedtest: %s" % ("all ok" if bad[0] == 0 else "FAIL -- %d failure(s)" % bad[0]))
    return 1 if bad[0] else 0


if __name__ == "__main__":
    sys.exit(main())
