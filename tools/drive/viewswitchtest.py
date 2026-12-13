"""The footer's view switches against their keybinds (HANDOFF §6en). Every
instance is HIDDEN. Standard library only.

    python tools/drive/viewswitchtest.py
    python tools/drive/viewswitchtest.py --quick      # 1280x720 at 96 DPI only

Wyatt: "the buttons on the bottom bar on an empty tab dont work, nor on a open
file, the keybind works still". The buttons are the footer's view switches --
Text | Table and Write | Split | Read -- and the keybinds are Ctrl+T
(Toggle_Table) and Ctrl+M (Toggle_Preview: Read -> Split -> Write).

So for each fixture (an empty untitled tab, an untitled tab with text, a .md,
a .csv, a .log), each window (1280x720, 1920x1080 maximized-size, 1280x720 at
150 %), each view the tab can be in (reached by the KEYBINDS), and each segment
the footer shows there: a real click (press, 3 frames held, release) on the
segment must leave the tab in the segment's view -- the same view the keybinds
reach -- and a click on the segment already lit must change nothing.
"""

import argparse
import os
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import newtpad_drive as nd  # noqa: E402

# A view: (md_mode, table). Write/Split/Read are md modes with the grid off;
# Text is the grid off; Table is the grid on (md off: the two exclude each other).
SEG = {"Write": ("off", False), "Split": ("split", False), "Read": ("preview", False),
       "Text": (None, False), "Table": ("off", True)}
# The switches each fixture's footer shows when it opens (owner decision D09).
WANT = {"empty untitled": [], "untitled with text": [], ".md": ["Read", "Split", "Write"],
        ".html": ["Read", "Split", "Write"], ".csv": ["Table", "Text"], ".log": []}


def fixtures(d):
    def w(name, body):
        p = os.path.join(d, name)
        with open(p, "w", newline="") as f:
            f.write(body)
        return p
    return [
        ("empty untitled", [], None),
        ("untitled with text", [], "alpha, beta\ngamma, delta\n"),
        (".md", [w("notes.md", "# Title\n\nSome *text*.\n\n- a\n- b\n")], None),
        # The HTML reader (T9): the same three views as Markdown, opening in Write.
        (".html", [w("page.html", "<!doctype html><title>T</title><h1>Title</h1><p>Some <em>text</em>.</p><ul><li>a<li>b</ul>\n")], None),
        (".csv", [w("data.csv", "a,b,c\n1,2,3\n4,5,6\n")], None),
        (".log", [w("server.log", "INFO start\nWARN slow\nERROR boom\n")], None),
    ]


class Run:
    def __init__(self, exe, size, dpi, check):
        self.exe, self.size, self.dpi, self.check = exe, size, dpi, check
        self.ns = "vs-%d" % os.getpid()

    def send(self, cmd, **kw):
        return nd.send(self.ns, cmd, **kw)

    def start(self, files, text):
        try:
            nd.stop(self.ns, kill=True)
        except nd.DriveError:
            pass
        nd.start(self.ns, files=files, hidden=True, fresh=True, exe=self.exe,
                 size="%d,%d" % self.size, dpi=self.dpi)
        self.send("wait", until="idle", timeout_ms=10000)
        if text:
            self.send("type", text=text, burst=True)

    def view(self):
        d = self.send("state", sections=["doc"])["doc"]
        return (d["md_mode"], bool(d["table"]))

    def hover_footer(self):
        W, H = self.size
        self.send("mouse", op="move", x=W // 2, y=H - 3)
        self.send("wait", frames=2)

    def segments(self):
        """{label: widget name} for every view-switch segment on the footer now."""
        self.hover_footer()
        out = {}
        for name, w in nd.layout(self.ns).items():
            if name.startswith("status.cell[") and ".seg[" in name and w.get("label") in SEG:
                out[w["label"]] = name
        return out

    def reach(self, label):
        """Put the tab in `label`'s view by the KEYBINDS only. False if it cannot."""
        want = SEG[label]
        for _ in range(8):
            md, tb = self.view()
            if (want[0] is None or md == want[0]) and tb == want[1]:
                return True
            if tb != want[1]:
                self.send("key", chord="ctrl+t")
            else:
                self.send("key", chord="ctrl+m")
            self.send("wait", frames=1)
        return False


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--exe", default=nd.DEFAULT_EXE)
    ap.add_argument("--quick", action="store_true")
    a = ap.parse_args()
    bad = [0]
    n = [0]

    def check(cond, label):
        n[0] += 1
        if not cond:
            bad[0] += 1
        print("  %-4s %s" % ("ok" if cond else "FAIL", label), flush=True)
        return cond

    windows = [((1280, 720), None)] if a.quick else [((1280, 720), None), ((1920, 1080), None), ((1280, 720), 144)]
    tmp = tempfile.mkdtemp(prefix="viewswitch-")
    try:
        for size, dpi in windows:
            R = Run(a.exe, size, dpi, check)
            win = "%dx%d%s" % (size[0], size[1], " @%d dpi" % dpi if dpi else "")
            for fname, files, text in fixtures(tmp):
                R.start(files, text)
                shown = sorted(R.segments())
                print("  --   %s, %s: the footer shows %s" % (win, fname, " | ".join(shown) or "no view switches"), flush=True)
                if fname in (".md", ".html"):
                    check(shown == ["Read", "Split", "Write"] and R.view() == ("off", False),
                          "%s, %s: opens in Write, and the footer offers Write | Split | Read (%r, %r)" % (win, fname, shown, R.view()))
                # Owner decision D09 (2026-12-13): a switch only on a type that has
                # the views -- Write | Split | Read on .md and .html, Text | Table on
                # .csv, neither on an untitled tab or a .log.
                check(shown == WANT[fname], "%s, %s: D09, the footer shows %r (want %r)" % (win, fname, shown, WANT[fname]))
                if not files:
                    # ...but the KEYS still reach both views on an untitled tab, and
                    # a tab in a view shows the switch that leads back out.
                    for chord, want_view, want_segs in (("ctrl+m", ("preview", False), ["Read", "Split", "Write"]),
                                                        ("ctrl+t", ("off", True), ["Table", "Text"])):
                        R.start(files, text)
                        R.send("key", chord=chord)
                        R.send("wait", frames=1)
                        got, segs = R.view(), sorted(R.segments())
                        check(got == want_view and segs == want_segs,
                              "%s, %s: %s still reaches %r (got %r), and the footer then shows %r (want %r)" % (
                                  win, fname, chord, want_view, got, segs, want_segs))
                # Every view the keybinds reach on this tab, and from it every segment.
                froms = [lab for lab in ("Write", "Split", "Read", "Text", "Table") if lab in shown]
                for frm in froms:
                    for seg in froms:
                        R.start(files, text)
                        if not R.reach(frm):
                            check(False, "%s, %s: the keybinds reach %s" % (win, fname, frm))
                            continue
                        before = R.view()
                        segs = R.segments()
                        if seg not in segs:
                            # A switch that hides in some view (Write|Split|Read on a grid).
                            print("  --   %s, %s, from %s: no %s segment here" % (win, fname, frm, seg), flush=True)
                            continue
                        rep = R.send("mouse", op="click", on=segs[seg], hold=3)
                        R.send("wait", frames=2)
                        got = R.view()
                        # What the keybinds give for the same target, from the same start.
                        R.start(files, text)
                        R.reach(frm)
                        R.reach(seg)
                        keyed = R.view()
                        cmds = [d.get("cmd") for d in rep.get("dispatched", [])]
                        check(got == keyed,
                              "%s, %s: from %s, a click on %s gives %r, the keybinds %r (before %r, dispatched %r)" % (
                                  win, fname, frm, seg, got, keyed, before, cmds))
            try:
                nd.stop(R.ns, kill=True)
            except nd.DriveError:
                pass
    finally:
        for f in os.listdir(tmp):
            os.remove(os.path.join(tmp, f))
        os.rmdir(tmp)
    if bad[0]:
        print("viewswitchtest: FAIL -- %d failure(s) in %d checks" % (bad[0], n[0]))
        sys.exit(1)
    print("viewswitchtest: all ok -- %d checks" % n[0])


if __name__ == "__main__":
    main()
