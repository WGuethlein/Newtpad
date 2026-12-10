"""T4 seam test for Newtpad's live driver: click the centre of every widget the
`layout` command names, through the real frame loop, and assert the effect the
layout says that click has. Standard library only. Every instance is HIDDEN.

    python tools/drive/seamtest.py                    # 318x240, 1280x720, 1920x1150
    python tools/drive/seamtest.py --sizes 1280,720   # one size

This is CLAUDE.md's "test the seam, not the unit": the layout is built from the
producers the frame hit-tests against, so a rect the dump reports and a rect the
product answers to can only disagree if a producer is fed the wrong input -- and
then the click below misses and the effect assertion fails. selftest.py runs this
as its `t4` group, with the gesture checks (Shift+click, Alt+drag, the wheel, a
preview drag, a drag released above the client area) alongside.
"""

import argparse
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import newtpad_drive as nd  # noqa: E402

SIZES = [(318, 240), (1280, 720), (1920, 1150)]


class Seam:
    def __init__(self, exe, check, size, tag):
        self.exe, self.check, self.size, self.tag = exe, check, size, tag
        self.ns = "selftest-t4-%s-%d" % (tag, os.getpid())
        self.pid = None
        self.files = []
        self.setup = None  # re-applied after every restart

    def begin(self, files, setup=None):
        self.stop()
        self.setup = setup
        self.start(files)
        if setup:
            setup()

    # -- instance ------------------------------------------------------------------

    def start(self, files):
        self.files = list(files)
        for attempt in range(20):
            try:
                hello = nd.start(self.ns, files=self.files, hidden=True, fresh=True, exe=self.exe,
                                 size="%d,%d" % self.size)
                break
            except PermissionError:
                # The previous instance's image and session files are released a
                # moment after the process is gone.
                if attempt == 19:
                    raise
                time.sleep(0.25)
        self.pid = hello["pid"]
        self.send("wait", until="idle", timeout_ms=10000)
        return hello

    def stop(self):
        if self.pid and nd._pid_alive(self.pid):
            try:
                nd.stop(self.ns)
            except nd.DriveError:
                pass
            if nd._pid_alive(self.pid):
                nd._terminate(self.pid)
        self.pid = None

    def restart(self):
        self.stop()
        self.start(self.files)
        if self.setup:
            self.setup()

    def alive(self):
        return self.pid is not None and nd._pid_alive(self.pid)

    def send(self, cmd, **kw):
        return nd.send(self.ns, cmd, **kw)

    def state(self, *secs):
        return self.send("state", **({"sections": list(secs)} if secs else {}))

    def layout(self):
        rep = self.send("layout")
        return rep["widgets"]

    def lmap(self):
        return {w["name"]: w for w in self.layout()}

    def click(self, name, **kw):
        return self.send("mouse", op="click", on=name, **kw)

    def key(self, chord):
        return self.send("key", chord=chord)

    # -- the drift guard -----------------------------------------------------------

    def snapshot(self):
        st = self.state("tabs", "doc", "overlay")
        return {
            "tabs": len(st["tabs"]),
            "dirty": [t["dirty"] for t in st["tabs"]],
            "eol": st["doc"]["eol"],
            "enc": st["doc"]["enc"],
            "active": st["doc"]["slot"],
            "kind": st["doc"]["kind"],
            "view": st["doc"]["view"],
            "menu": st["overlay"]["menu"]["active"],
            "palette": st["overlay"]["palette"]["active"],
            "find": st["overlay"].get("find", {}).get("active", False),
            "history": st["overlay"]["history"]["open"],
        }

    def settle(self, base):
        """Back to `base`: Esc out of transient UI, restart if that is not enough."""
        if not self.alive():
            self.restart()
            return
        for _ in range(2):
            snap = self.snapshot()
            if snap == base:
                return
            if base["find"] or base["palette"]:
                # Esc would close what the base state has open. If that surface is
                # all that differs, put it back the way the setup did.
                if self.setup and {k: v for k, v in snap.items() if k not in ("find", "palette", "menu")} == \
                        {k: v for k, v in base.items() if k not in ("find", "palette", "menu")}:
                    if snap["menu"] or snap["palette"] or snap["find"]:
                        self.key("esc")
                        self.key("esc")
                    self.setup()
                    continue
                break
            self.key("esc")
        if self.snapshot() != base:
            self.restart()
            if self.snapshot() != base:
                raise nd.DriveError("cannot return to the base state %r" % base)


# --- assertions per effect ---------------------------------------------------------

def _drag_name(effect):
    return effect.split(":", 1)[1]


def assert_click(S, w, label):
    """Click widget `w` and check the effect the layout names. Returns False when
    the instance has to be considered disturbed (the caller settles it)."""
    check, name, eff = S.check, w["name"], w["effect"]
    if eff == "refused":
        rep = S.click(name)
        check(not rep.get("ok") and rep["error"]["code"] == "refused_nonclient",
              "%s %s: a press is refused before anything is sent (%r)" % (label, name, rep.get("error")))
        return True
    if eff == "minimize":
        rep = S.click(name)
        check(rep.get("ok") and rep.get("hit") == "min", "%s %s: lands on the window's min button (hit %r)" % (label, name, rep.get("hit")))
        return True
    if eff == "close_window":
        pid = S.pid
        rep = S.click(name)
        deadline = time.monotonic() + 10
        while nd._pid_alive(pid) and time.monotonic() < deadline:
            time.sleep(0.05)
        check(rep.get("hit") == "close" and not nd._pid_alive(pid), "%s %s: hit %r and the process exits" % (label, name, rep.get("hit")))
        S.pid = None
        return False
    if eff.startswith("drag:"):
        latch = _drag_name(eff)
        S.send("mouse", op="press", on=name)
        st = S.state("window")
        held = st["window"]["drags"].get(latch)
        S.send("mouse", op="release")
        st2 = S.state("window")
        check(held is True and st2["window"]["drags"].get(latch) is False and not st2["window"]["mouse_down"],
              "%s %s: a press latches drags.%s, the release clears it (held %r)" % (label, name, latch, held))
        return True
    before = S.state("tabs", "doc", "overlay")
    if eff == "link_ctrl_click":
        rep = S.click(name, mods=["ctrl"])
        sh = rep.get("events", {}).get("shell", [])
        check(rep.get("ok") and len(sh) >= 1, "%s %s: Ctrl+click follows the link (events.shell %r)" % (label, name, sh))
        return True
    rep = S.click(name)
    if not rep.get("ok"):
        check(False, "%s %s: click failed %r" % (label, name, rep.get("error")))
        return False
    disp = rep.get("dispatched", [])
    st = S.state("tabs", "doc", "overlay")
    ov = st["overlay"]
    if eff == "command":
        check(len(disp) >= 1 and disp[0]["cmd"] == w["cmd"],
              "%s %s (%s): dispatches %s -- got %r" % (label, name, w.get("label", ""), w["cmd"], [d["cmd"] for d in disp]))
        return False
    if eff == "disabled":
        check(disp == [] and (ov["menu"]["open"] >= 0 or ov["menu"]["ctx"]),
              "%s %s (%s, disabled): dispatches nothing, the menu stays open (%r)" % (label, name, w.get("label", ""), disp))
        return False
    if eff == "palette_pick":
        ok = len(disp) >= 1 and disp[0]["cmd"] == "Palette_Confirm" and ("pick_cmd" in disp[0] or "pick_slot" in disp[0])
        check(ok, "%s %s (%s): Palette_Confirm with a pick -- %r" % (label, name, w.get("label", ""), disp))
        return False
    if eff == "none":
        check(disp == [], "%s %s (%s): a cell with no command dispatches nothing (%r)" % (label, name, w.get("label", ""), disp))
        return True
    if eff in ("palette_stays_open",):
        check(ov["palette"]["active"], "%s %s: the palette stays open" % (label, name))
        return True
    if eff == "menu_stays_open":
        check(ov["menu"]["open"] >= 0 or ov["menu"]["ctx"], "%s %s: the dropdown stays open" % (label, name))
        return True
    if eff == "activate_tab":
        tab_drag = S.state("window")["window"]["drags"]["tab"]
        check(st["doc"]["slot"] == w["slot"] and not tab_drag,
              "%s %s: activates slot %d, and the release ends the tab drag (active %d, tab drag %r)" % (label, name, w["slot"], st["doc"]["slot"], tab_drag))
        return st["doc"]["slot"] == before["doc"]["slot"]
    if eff == "close_tab":
        check(len(st["tabs"]) == len(before["tabs"]) - 1 and all(t["slot"] != w["slot"] for t in st["tabs"]),
              "%s %s: closes slot %d (%d -> %d tabs)" % (label, name, w["slot"], len(before["tabs"]), len(st["tabs"])))
        return False
    if eff == "new_tab":
        check(len(st["tabs"]) == len(before["tabs"]) + 1, "%s %s: opens a tab (%d -> %d)" % (label, name, len(before["tabs"]), len(st["tabs"])))
        return False
    if eff == "palette_open":
        check(ov["palette"]["active"], "%s %s: opens the palette" % (label, name))
        return False
    if eff == "palette_commands":
        check(ov["palette"]["active"] and ov["palette"]["query"].startswith(">"), "%s %s: opens the palette in Commands mode (%r)" % (label, name, ov["palette"]["query"]))
        return False
    if eff == "menu_toggle":
        check(ov["menu"]["open"] == 0, "%s %s: opens the first menu (%d)" % (label, name, ov["menu"]["open"]))
        return False
    if eff == "menu_open":
        check(ov["menu"]["open"] == w["slot"], "%s %s: opens menu %d (open %d)" % (label, name, w["slot"], ov["menu"]["open"]))
        return False
    if eff == "caret":
        d0, d1 = before["doc"], st["doc"]
        sel = d1["selection"]
        if name == "caret":
            check(d1["caret"]["offset"] == d0["caret"]["offset"] and sel["start"] == sel["end"],
                  "%s caret: a click on the drawn caret leaves it where it is (%d -> %d)" % (label, d0["caret"]["offset"], d1["caret"]["offset"]))
        else:
            check(sel["start"] == sel["end"] and d1["caret"]["offset"] != d0["caret"]["offset"],
                  "%s %s: a click places the caret (%d -> %d)" % (label, name, d0["caret"]["offset"], d1["caret"]["offset"]))
        return True
    if eff == "sort":
        check(st["doc"]["table_sorted"], "%s %s: sorts the grid" % (label, name))
        return False
    if eff == "sort_clear":
        check(not st["doc"]["table_sorted"], "%s %s: clears the sort" % (label, name))
        return True
    if eff == "menu_ctx":
        check(ov["menu"]["ctx"], "%s %s: opens the column's menu" % (label, name))
        return False
    if eff == "edit_cell":
        want = [w["slot"] // 1000, w["slot"] % 1000]
        check(st["doc"].get("table_edit") == want, "%s %s: starts editing cell %r (got %r)" % (label, name, want, st["doc"].get("table_edit")))
        return False
    if eff == "md_column":
        check(st["doc"]["md_column"] == w["slot"], "%s %s: sets the column to %d (got %d)" % (label, name, w["slot"], st["doc"]["md_column"]))
        return True
    if eff == "preview":
        check(st["doc"]["caret"]["offset"] == before["doc"]["caret"]["offset"], "%s %s: a click on the preview takes no caret" % (label, name))
        return True
    check(False, "%s %s: no assertion for effect %r" % (label, name, eff))
    return True


def sweep_widgets(S, label, names=None, skip=()):
    """Click every widget in the current layout (or `names`), settling between."""
    base = S.snapshot()
    order = [w for w in S.layout() if (names is None or w["name"] in names) and w["name"] not in skip]
    # caption.close ends the process: last.
    order.sort(key=lambda w: (w["effect"] == "close_window", w["effect"] == "close_tab"))
    n = 0
    for w0 in order:
        cur = S.lmap().get(w0["name"])
        if cur is None:
            S.check(False, "%s %s: in the layout at the start of the sweep, gone after settling" % (label, w0["name"]))
            continue
        clean = assert_click(S, cur, label)
        n += 1
        if not clean or not S.alive():
            S.settle(base)
    return n


def menus(S, label):
    """Every row of every bar menu: open it by its title, click the row."""
    base = S.snapshot()
    titles = [w for w in S.layout() if w["name"].startswith("menubar.") and w["effect"] == "menu_open"]
    n = 0
    for t in titles:
        S.click(t["name"])
        rows = [w["name"] for w in S.layout() if w["name"].startswith("menu.item[")]
        S.settle(base)
        for r in rows:
            S.click(t["name"])
            w = S.lmap().get(r)
            if w is None:
                S.check(False, "%s %s/%s: the row is gone on reopening" % (label, t["name"], r))
                S.settle(base)
                continue
            assert_click(S, w, "%s %s" % (label, t["name"]))
            n += 1
            S.settle(base)
    return n


def to_split(S):
    """Ctrl+M cycles the .md view; press it until the view is Split."""
    for _ in range(3):
        if S.state("doc")["doc"]["md_mode"] == "split":
            return
        S.key("ctrl+m")


def run_size(exe, check, size, fx):
    W, H = size
    label = "%dx%d" % size
    S = Seam(exe, check, size, label.replace("x", "-"))
    total = 0
    try:
        # 1. A text file, a second tab: the chrome, the status bar, the editor.
        S.begin([fx["txt"], fx["other"]])
        total += sweep_widgets(S, label)
        S.restart()
        total += menus(S, label)

        def each(prefix, what):
            base = S.snapshot()
            names = [w["name"] for w in S.layout() if w["name"].startswith(prefix)]
            check(len(names) >= 1, "%s %s: %d widgets exposed" % (label, what, len(names)))
            n = 0
            for nm in names:
                S.settle(base)
                w = S.lmap().get(nm)
                if w is None:
                    check(False, "%s %s: %s is gone after settling" % (label, what, nm))
                    continue
                assert_click(S, w, label)
                n += 1
            S.settle(base)
            return n

        # 2. The find bar's control row and replace row.
        def find_bar():
            S.key("ctrl+h")
            S.send("type", text="line", burst=True)
        S.begin([fx["txt"]], find_bar)
        total += each("find.", "the find bar")

        # 3. The palette's rows (each pick runs a command: a restart between).
        def palette():
            S.key("ctrl+p")
            S.send("type", text=">", burst=True)
        S.begin([fx["txt"]], palette)
        total += each("palette.", "the palette")

        # 4. The grid.
        def grid():
            if not S.state("doc")["doc"]["table"]:
                S.key("ctrl+p")
                S.send("type", text=">table view", burst=True)
                S.key("enter")
        S.begin([fx["csv"]], grid)
        st = S.state("doc")
        check(st["doc"]["table"], "%s the CSV is in table view" % label)
        base = S.snapshot()
        grid = [w["name"] for w in S.layout() if w["name"].startswith("table.")]
        check(any(n.startswith("table.cell[") for n in grid), "%s the grid exposes cells (%d widgets)" % (label, len(grid)))
        for nm in grid:
            w = S.lmap().get(nm)
            if w is None:
                continue
            assert_click(S, w, label)
            total += 1
            S.key("esc")
            if S.state("doc")["doc"]["table_sorted"]:
                clr = S.lmap().get("table.summary.clear")
                if clr:
                    assert_click(S, clr, label)
                    total += 1
            S.settle(base)

        # 5. Markdown Split: the column control, the divider, the preview bar.
        S.begin([fx["md"]], lambda: to_split(S))
        st = S.state("doc")
        check(st["doc"]["md_mode"] == "split", "%s Ctrl+M reaches Split on the .md file (%r)" % (label, st["doc"]["md_mode"]))
        total += each("md.", "Markdown Split")
        total += each("vscroll.", "Markdown Split's scrollbars")

        # 6. Close last: a fresh instance, its caption close button.
        S.begin([fx["txt"]])
        w = S.lmap().get("caption.close")
        if check(w is not None, "%s caption.close is in the layout" % label):
            assert_click(S, w, label)
            total += 1
    finally:
        S.stop()
    check(total > 0, "%s clicked %d widgets" % (label, total))
    return total


def gestures(exe, check, fx):
    """The gesture checks, at 1280x720."""
    S = Seam(exe, check, (1280, 720), "gest")
    try:
        S.start([fx["txt"]])
        st = S.state("doc")
        if st["doc"]["wrap"]:
            S.key("alt+z")
        L = S.lmap()
        ed = L["editor"]
        lh = 20
        x0, y0 = int(ed["x"] + 12), int(ed["y"] + 3 * lh)  # inside "line", the first word
        x1, y1 = int(ed["x"] + 200), int(ed["y"] + 8 * lh)

        # Shift+click extends the selection from the caret.
        S.send("mouse", op="click", x=x0, y=y0)
        a = S.state("doc")["doc"]["caret"]["offset"]
        S.send("mouse", op="click", x=x1, y=y1, mods=["shift"])
        d = S.state("doc")["doc"]
        check(d["anchor"]["offset"] == a and d["selection"]["end"] - d["selection"]["start"] > 0 and d["caret"]["offset"] != a,
              "Shift+click extends the selection from the first click (anchor %d, selection %r)" % (a, (d["selection"]["start"], d["selection"]["end"])))

        # Double and triple click: word and line.
        S.send("mouse", op="click", x=x0, y=y0, clicks=2)
        d = S.state("doc", "window")
        sel = d["doc"]["selection"]
        check(sel["text"].strip() != "" and " " not in sel["text"].strip(), "a double click selects a word (%r)" % sel["text"])
        S.send("mouse", op="click", x=x0, y=y0, clicks=3)
        sel = S.state("doc")["doc"]["selection"]
        check(sel["text"].startswith("line ") and sel["text"].endswith("\n"), "a triple click selects the line (%r)" % sel["text"][:60])

        # Alt+drag builds a column block.
        rep = S.send("mouse", op="drag", x=x0, y=y0, to=[x1, y1], mods=["alt"], steps=6)
        d = S.state("doc", "window")
        check(rep.get("ok") and d["doc"]["block"] and d["doc"]["block_cells"][0] != d["doc"]["block_cells"][1],
              "Alt+drag makes a column block (block %r cells %r)" % (d["doc"]["block"], d["doc"].get("block_cells")))
        check(not d["window"]["mouse_down"] and not d["window"]["drags"]["select"], "...and the release ends the gesture")
        S.key("esc")

        # The wheel scrolls; back up again returns to the same top.
        S.key("ctrl+home")
        t0 = S.state("doc")["doc"]["top_offset"]
        S.send("mouse", op="wheel", x=x0, y=y0, dy=-3)
        t1 = S.state("doc")["doc"]["top_offset"]
        S.send("mouse", op="wheel", x=x0, y=y0, dy=3)
        t2 = S.state("doc")["doc"]["top_offset"]
        check(t1 > t0 and t2 == t0, "the wheel scrolls down 3 notches and back (top %d -> %d -> %d)" % (t0, t1, t2))
        # Shift+wheel is the product's horizontal scroll; a tilt reaches no handler.
        h0 = S.state("doc")["doc"]["h_scroll"]
        S.send("mouse", op="wheel", x=x0, y=y0, dy=-2, mods=["shift"])
        h1 = S.state("doc")["doc"]["h_scroll"]
        check(h1 > h0, "Shift+wheel scrolls horizontally (h_scroll %d -> %d)" % (h0, h1))
        rep = S.send("mouse", op="wheel", x=x0, y=y0, dx=2)
        check(rep.get("ok") and "note" in rep, "a horizontal tilt is delivered and reported as unhandled by the product")

        # A drag released ABOVE the client area leaves no latch.
        rep = S.send("mouse", op="drag", x=x0, y=y1, to=[x0, -30], steps=5)
        st = S.state("window")["window"]
        latched = [k for k, v in st["drags"].items() if v]
        check(rep.get("ok") and not st["mouse_down"] and not st["buttons"]["left"] and latched == [],
              "a drag released above the client area leaves no latch (mouse_down %r, buttons %r, drags %r)" % (st["mouse_down"], st["buttons"], latched))
        # Released on the caption buttons, too.
        rep = S.send("mouse", op="drag", x=x0, y=y1, to=[1280 - 10, 5], steps=5)
        st = S.state("window")["window"]
        check(rep.get("ok") and not st["mouse_down"] and S.alive(), "a drag released over the close button releases cleanly and does not close")

        # Right and middle presses go in and come out without a context menu modal.
        rep = S.send("mouse", op="click", x=x0, y=y0, button="right")
        rep2 = S.send("mouse", op="click", x=x0, y=y0, button="middle")
        st = S.state("window")["window"]
        check(rep.get("ok") and rep2.get("ok") and not any(st["buttons"].values()), "right and middle clicks release their buttons")
        rep = S.send("mouse", op="click", on="tab[0]", button="right")
        st = S.state("overlay")
        check(st["overlay"]["menu"]["ctx"], "a right click on a tab opens its context menu")
        S.key("esc")
        # Non-client refusals.
        rep = S.send("mouse", op="click", x=600, y=1)
        check(not rep.get("ok") and rep["error"]["code"] == "refused_nonclient", "a press on the resize border is refused (%r)" % rep.get("error"))
        rep = S.send("mouse", op="click", on="caption.max")
        check(not rep.get("ok") and rep["error"]["code"] == "refused_nonclient", "a press on maximize is refused")
        rep = S.send("mouse", op="click", at={"line": 1, "col": 1})
        check(not rep.get("ok") and rep["error"]["code"] == "not_exposed", "mouse at:{line,col} is declined: no producer (R8)")
        rep = S.send("mouse", op="click", on="no.such.widget")
        check(not rep.get("ok") and rep["error"]["code"] == "unknown_widget", "an unknown widget name is an error, not a guess")
        # Hover follows the virtual pointer.
        S.send("mouse", op="move", on="menubar.file")
        st = S.state("window")["window"]
        check(st["hover"] == "menubar.file", "state.window.hover names the widget under the pointer (%r)" % st["hover"])
        S.stop()

        # A multi-frame drag in the markdown preview selects text.
        S.start([fx["md"]])
        to_split(S)
        L = S.lmap()
        pane = L.get("md.pane")
        if check(pane is not None, "Split exposes md.pane"):
            px0, py0 = int(pane["x"] + 30), int(pane["y"] + 60)
            px1, py1 = int(pane["x"] + pane["w"] * 0.6), int(pane["y"] + 140)
            rep = S.send("mouse", op="drag", x=px0, y=py0, to=[px1, py1], steps=10)
            d = S.state("doc", "window")
            ms = d["doc"]["md_sel"]
            check(rep.get("ok") and ms["on"] and ms.get("text", "").strip() != "",
                  "a 10-frame drag across the preview selects text (on %r, text %r)" % (ms["on"], ms.get("text", "")[:40]))
            check(not d["window"]["drags"]["md_sel"] and not d["window"]["mouse_down"], "...and the release ends the preview drag")
        S.stop()
    finally:
        S.stop()


def fixtures():
    d = os.path.join(nd.SCRATCH_ROOT, "seam-fixtures-%d" % os.getpid())
    os.makedirs(d, exist_ok=True)
    fx = {}

    def w(name, text):
        p = os.path.join(d, name)
        with open(p, "w", encoding="utf-8", newline="\n") as f:
            f.write(text)
        return p

    lines = ["line %03d alpha beta gamma delta" % i for i in range(1, 301)]
    lines[4] = "line 005 see https://example.com/seam for details"
    lines[9] = "line 010 " + "wide " * 120
    fx["txt"] = w("notes.txt", "\n".join(lines) + "\n")
    fx["other"] = w("other.txt", "the other tab\n")
    fx["csv"] = w("data.csv", "name,qty,city\npear,3,Oslo\napple,10,Lima\nfig,7,Rome\nkiwi,1,Nara\n")
    para = "Some paragraph text that runs long enough to wrap across the preview pane. " * 3
    fx["md"] = w("doc.md", "# Heading\n\n" + para + "\n\n## Second\n\n" + para + "\n\n- one\n- two\n- three\n\n" + "\n\n".join(para for _ in range(10)) + "\n")
    return fx


def t4(exe, check, sizes=SIZES):
    print("-- T4: the layout seam (every widget clicked) and the mouse gestures --")
    fx = fixtures()
    for size in sizes:
        n = run_size(exe, check, size, fx)
        print("  --   %dx%d: %d widget clicks" % (size[0], size[1], n))
    gestures(exe, check, fx)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--exe", default=nd.DEFAULT_EXE)
    ap.add_argument("--sizes", default=None, help="e.g. 1280,720;318,240")
    ap.add_argument("--no-gestures", action="store_true")
    a = ap.parse_args()
    bad = [0]

    def check(cond, label):
        if not cond:
            bad[0] += 1
        print("  %-4s %s" % ("ok" if cond else "FAIL", label))
        return cond

    sizes = SIZES
    if a.sizes == "none":
        sizes = []
    elif a.sizes:
        sizes = [tuple(int(v) for v in s.split(",")) for s in a.sizes.split(";")]
    fx = fixtures()
    try:
        for size in sizes:
            n = run_size(a.exe, check, size, fx)
            print("  --   %dx%d: %d widget clicks" % (size[0], size[1], n))
        if not a.no_gestures:
            gestures(a.exe, check, fx)
    except Exception as e:
        import traceback
        traceback.print_exc()
        check(False, "seamtest raised %s: %s" % (type(e).__name__, e))
    print("seamtest: %s" % ("all ok" if bad[0] == 0 else "FAIL -- %d failure(s)" % bad[0]))
    return 1 if bad[0] else 0


if __name__ == "__main__":
    sys.exit(main())
