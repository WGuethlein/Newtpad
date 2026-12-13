"""The HTML reader's placeholder action through the REAL frame loop (spec §6.5,
T8). Every instance is HIDDEN. Standard library only.

    python tools/drive/htmlconsenttest.py

htmlplaceholdertest proves the action is hit where it is drawn and that
html_action_frame does the right thing with a press and a release; this proves
the main loop gives it them. The read-only swallow (frame_preview_select) eats
every press over the Read pane and zeroes the held button, so an action wired
after it is never reached -- a test of the proc alone cannot see that.

The reader ships (T9), so the .html opens in it as it does for the user. A
driven instance always replaces the one network hop with a fake (drive.odin)
that serves a fixture PNG for img.example.com and refuses every other host.
Nothing leaves the process.
"""

import argparse
import os
import sys
import tempfile
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import newtpad_drive as nd  # noqa: E402

PAGE = """<!doctype html><html><body>
<h1>Field notes</h1>
<p>Three pictures. The page names two sites for them.</p>
<img src="https://img.example.com/harbour.png" alt="The harbour at dawn">
<p>The second one is from the same site.</p>
<img src="https://img.example.com/market.png" alt="The market">
<p>The last one is on a site that does not answer.</p>
<img src="https://cdn.example.org/ridge.png" alt="The ridge path">
</body></html>
"""


class Run:
    def __init__(self, exe, check):
        self.exe, self.check = exe, check
        self.ns = "hc-%d" % os.getpid()
        self.events = []

    def send(self, cmd, **kw):
        rep = nd.send(self.ns, cmd, **kw)
        ev = rep.get("events", {}) if isinstance(rep, dict) else {}
        self.events += ev.get("network", [])
        self.events += [("shell", e) for e in ev.get("shell", [])]
        return rep

    def start(self, path, mode_keys):
        try:
            nd.stop(self.ns, kill=True)
        except nd.DriveError:
            pass
        nd.start(self.ns, files=[path], hidden=True, fresh=True, exe=self.exe, size="1000,700")
        self.events = []
        self.send("wait", until="idle", timeout_ms=10000)
        for _ in range(mode_keys):
            self.send("key", chord="ctrl+m")
            self.send("wait", frames=2)
        self.send("wait", frames=3)

    def actions(self):
        # Through self.send, not nd.layout: a reply carries the events since the
        # last one, and a hop recorded while the layout was asked for must count.
        rep = self.send("layout")
        if not rep.get("ok"):
            raise nd.DriveError("layout failed: %r" % rep.get("error"))
        return {w["name"]: w for w in rep["widgets"] if w["name"].startswith("preview.allow[")}

    def hops(self):
        return [e for e in self.events if isinstance(e, dict) and "html_fake_hop" in str(e)]

    def settle(self, want_effect, timeout_frames=60):
        for _ in range(timeout_frames):
            acts = self.actions()
            if acts and all(w["effect"] == want_effect for w in acts.values()):
                return acts
            self.send("wait", ms=50)
            self.send("wait", frames=2)
        return self.actions()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--exe", default=nd.DEFAULT_EXE)
    a = ap.parse_args()
    bad = [0]
    n = [0]

    def check(cond, label):
        n[0] += 1
        if not cond:
            bad[0] += 1
        print("  %-4s %s" % ("ok" if cond else "FAIL", label), flush=True)
        return cond

    tmp = tempfile.mkdtemp(prefix="htmlconsent-")
    path = os.path.join(tmp, "notes.html")
    with open(path, "w", newline="") as f:
        f.write(PAGE)
    R = Run(a.exe, check)
    try:
        for view, keys in (("Read", 1), ("Split", 2)):
            # A press on the action, held, then released on it.
            R.start(path, keys)
            acts = R.actions()
            n_act = len(acts)  # an action that wraps is one hit per line (Split is narrow)
            check(n_act >= 3 and all(w["effect"] == "html_allow" for w in acts.values()),
                  "%s: three placeholders, each with its action (%s)" % (view, sorted(w["effect"] for w in acts.values())))
            R.send("mouse", **nd.mouse_args("press", on="preview.allow[0]"))
            R.send("wait", frames=5)
            held = R.actions()
            check(len(held) == n_act and all(w["effect"] == "html_allow" for w in held.values()) and not R.hops(),
                  "%s: a press held on it for 5 frames does nothing yet, and nothing is fetched (%d hops)" % (view, len(R.hops())))
            R.send("mouse", **nd.mouse_args("release", on="preview.allow[0]"))
            after = R.settle("html_retry")
            hops = R.hops()
            check(len(after) == 1 and list(after.values())[0]["effect"] == "html_retry",
                  "%s: released on it, the tab loads: one placeholder is left, the failed one's Try again (%s)" % (
                      view, sorted(w["effect"] for w in after.values())))
            check(len(hops) == 3, "%s: three URLs, three hops through the fake (%d: %s)" % (view, len(hops), [e.get("target") for e in hops]))

            # Pressed on it, released somewhere else: nothing.
            R.start(path, keys)
            R.send("mouse", **nd.mouse_args("press", on="preview.allow[0]"))
            R.send("wait", frames=2)
            R.send("mouse", **nd.mouse_args("release", x=40, y=650))
            R.send("wait", frames=5)
            still = R.actions()
            check(len(still) == n_act and all(w["effect"] == "html_allow" for w in still.values()) and not R.hops(),
                  "%s: pressed on it and released off it: nothing (%d actions, %d hops)" % (view, len(still), len(R.hops())))

            # Ctrl+click: done at once, never followed as a link.
            R.start(path, keys)
            R.send("mouse", **nd.mouse_args("click", on="preview.allow[1]", mods=["ctrl"]))
            after = R.settle("html_retry")
            shell = [e for e in R.events if isinstance(e, tuple)]
            check(len(after) == 1 and not shell,
                  "%s: Ctrl+click on it loads the tab and opens nothing (%d left, %d shell launches)" % (view, len(after), len(shell)))
        try:
            nd.stop(R.ns, kill=True)
        except nd.DriveError:
            pass
    finally:
        # The instance's exit can trail stop() by a moment (and a scanner can hold
        # a new file briefly): retry, do not fail the run on the clean-up.
        for _ in range(50):
            try:
                os.remove(path)
                os.rmdir(tmp)
                break
            except FileNotFoundError:
                break
            except PermissionError:
                time.sleep(0.1)
    if bad[0]:
        print("htmlconsenttest: FAIL -- %d failure(s) in %d checks" % (bad[0], n[0]))
        sys.exit(1)
    print("htmlconsenttest: all ok -- %d checks" % n[0])


if __name__ == "__main__":
    main()
