"""T4 seam test for Newtpad's live driver: click the centre of every widget the
`layout` command names, through the real frame loop, and assert the effect the
layout says that click has. Standard library only. Every instance is HIDDEN.

    python tools/drive/seamtest.py                    # 360x240, 1280x720, 1920x1150
    python tools/drive/seamtest.py --sizes 1280,720   # one size

This is CLAUDE.md's "test the seam, not the unit": the layout is built from the
producers the frame hit-tests against, so a rect the dump reports and a rect the
product answers to can only disagree if a producer is fed the wrong input -- and
then the click below misses and the effect assertion fails. selftest.py runs this
as its `t4` group, with the gesture checks (Shift+click, Alt+drag, the wheel, a
preview drag, a drag released above the client area) alongside.
"""

import argparse
import math
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import newtpad_drive as nd  # noqa: E402

SIZES = [(360, 240), (1280, 720), (1920, 1150)]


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
            "md": st["doc"].get("md_mode"),
            "table": st["doc"].get("table"),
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


def _hops(rep):
    """The fake image hops a reply reports (events.network, html_fake_hop)."""
    ev = rep.get("events", {}) if isinstance(rep, dict) else {}
    return [e.get("target", "") for e in ev.get("network", []) if isinstance(e, dict) and "html_fake_hop" in str(e)]


def assert_click(S, w, label):
    """Click widget `w` and check the effect the layout names. Returns False when
    the instance has to be considered disturbed (the caller settles it)."""
    check, name, eff = S.check, w["name"], w["effect"]
    if eff == "refused":
        rep = S.click(name)
        check(not rep.get("ok") and rep["error"]["code"] == "refused_nonclient",
              "%s %s: a press is refused before anything is sent (%r)" % (label, name, rep.get("error")))
        return True
    if eff == "close_window":
        pid = S.pid
        # A HELD click (the default since 6en): the window closes while the button
        # is still being driven, so the process can exit before it answers. A pipe
        # that closes under this one click IS the effect; the hit is then unknown.
        try:
            rep = S.click(name)
        except nd.DriveError:
            rep = {"hit": "close", "no_reply": True}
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
    if eff == "flyout":
        # A footer cell with a flyout (Hearth batch 5): the type list (the palette)
        # or a menu panel opens over the cell; Esc closes it again.
        opened = ov["palette"]["active"] or ov["menu"]["ctx"]
        S.send("key", chord="Esc")
        ov2 = S.state("overlay")["overlay"]
        check(opened and not ov2["palette"]["active"] and not ov2["menu"]["ctx"],
              "%s %s (%s): opens its flyout, and Esc closes it (opened %r)" % (label, name, w.get("label", ""), opened))
        return True
    if eff == "switch":
        # A segment of the footer's Write / Split / Read or Text / Table switch.
        # The Text / Table switch's CURRENT segment does nothing (footer_activate);
        # every other segment runs its command. `all` alone passed on a dead switch.
        lab = w.get("label", "")
        current = (lab == "Table" and before["doc"].get("table")) or (lab == "Text" and not before["doc"].get("table"))
        ok = all(d["cmd"] in ("Md_View_Set", "Toggle_Table") for d in disp) and (current or len(disp) >= 1)
        check(ok, "%s %s (%s): a switch segment runs the view command (%r)" % (label, name, lab, [d["cmd"] for d in disp]))
        return False
    if eff == "disabled":
        check(disp == [] and (ov["menu"]["open"] >= 0 or ov["menu"]["ctx"]),
              "%s %s (%s, disabled): dispatches nothing, the menu stays open (%r)" % (label, name, w.get("label", ""), disp))
        return False
    if eff == "palette_pick":
        # WHICH row was picked, not just that one was: a click on the neighbouring
        # row also dispatches Palette_Confirm.
        want = {k: w[k] for k in ("pick_cmd", "pick_slot") if k in w}
        got = {k: disp[0][k] for k in ("pick_cmd", "pick_slot") if disp and k in disp[0]}
        ok = len(disp) >= 1 and disp[0]["cmd"] == "Palette_Confirm" and want and got == want
        check(ok, "%s %s (%s): Palette_Confirm picks %r -- %r" % (label, name, w.get("label", ""), want, disp))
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
        # By THIS column: a click on the neighbouring header sorts too.
        cols = st["doc"].get("table_sort_cols", [])
        check(st["doc"]["table_sorted"] and cols[:1] == [w["slot"]],
              "%s %s: sorts the grid by column %d (sort columns %r)" % (label, name, w["slot"], cols))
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
    if eff == "answer":
        # A button of the in-app question dialog (Hearth batch 7): the click answers
        # the question shown -- it is gone (or the next one shows), and nothing else
        # was dispatched behind it.
        q = S.state("question")
        gone = q.get("questions", {}).get("answered", 0) > 0
        check(gone, "%s %s (%s): a click answers the question (%r)" % (label, name, w.get("label", ""), q.get("questions")))
        return False
    if eff == "eaten":
        # The find card or the band (Hearth batch 6): a press on it is the card's,
        # never the text's -- no command, the caret stays where it was.
        check(disp == [] and st["doc"]["caret"]["offset"] == before["doc"]["caret"]["offset"],
              "%s %s: the press is eaten -- no command, no caret move (%r, %d -> %d)" % (label, name, [d["cmd"] for d in disp], before["doc"]["caret"]["offset"], st["doc"]["caret"]["offset"]))
        return True
    if eff == "field":
        # A find-card field: focuses that field and leaves the text's caret alone.
        check(disp == [] and ov["find"]["field"] == w.get("slot", 0) and st["doc"]["caret"]["offset"] == before["doc"]["caret"]["offset"],
              "%s %s: focuses field %d, caret stays (field %r, %r)" % (label, name, w.get("slot", 0), ov["find"]["field"], [d["cmd"] for d in disp]))
        return True
    if eff == "preview":
        check(st["doc"]["caret"]["offset"] == before["doc"]["caret"]["offset"], "%s %s: a click on the preview takes no caret" % (label, name))
        return True
    if eff in ("html_allow", "html_retry"):
        # An HTML image placeholder's action (HTML reader T8/T9): the click is the
        # action's -- no command, no caret -- and the images are asked for, through
        # the driven instance's fake hop only. Allow: every Ask box is gone after it.
        # Try again: one more hop, for the one URL that failed.
        hops = _hops(rep) + _hops(st)  # the state reply after the click carries events too
        acts = []
        for _ in range(60):
            rep2 = S.send("layout")
            hops += _hops(rep2)
            acts = [x["effect"] for x in rep2["widgets"] if x["name"].startswith("preview.allow[")]
            if "html_allow" not in acts and (eff == "html_allow" or hops):
                break
            hops += _hops(S.send("wait", ms=50))
        hosts = sorted(set(h.split("/", 1)[0] for h in hops))
        ok = disp == [] and st["doc"]["caret"]["offset"] == before["doc"]["caret"]["offset"] and "html_allow" not in acts and len(hops) >= 1 \
            and all(h in ("img.example.com", "cdn.example.org") for h in hosts)
        if eff == "html_retry":
            ok = ok and len(hops) == 1
        check(ok, "%s %s (%s): the action loads, through the fake hop only -- no command, %d hop(s) to %r, actions left %r" % (
            label, name, eff, len(hops), hosts, acts))
        return False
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


def _containing(widgets, x, y, prefix):
    for w in widgets:
        if w["name"].startswith(prefix) and w["x"] <= x < w["x"] + w["w"] and w["y"] <= y < w["y"] + w["h"]:
            return w
    return None


def status_edges(S, label):
    """A status cell whose click does nothing (effect `none`: the line count, the
    size, `Saved`) cannot be checked by clicking its centre -- a miss that lands on
    another dead spot does nothing too, which is how a dump-only offset on these
    cells once passed. So each one is checked at its EDGES: the first and last
    pixel columns inside it must dispatch nothing, and the pixel just outside each
    edge must dispatch whatever the layout says is there -- the neighbour's
    command, or nothing. A rect reported anywhere but where status_cell_at hit-
    tests it moves one of those four points onto a neighbour and fails."""
    base = S.snapshot()
    L = S.layout()
    n = 0
    for w in [w for w in L if w["name"].startswith("status.cell[") and w["effect"] == "none"]:
        y = int(w["y"] + w["h"] / 2)
        x0, x1 = int(math.ceil(w["x"])), int(math.ceil(w["x"] + w["w"]))
        for px, where in ((x0, "first column inside"), (x1 - 1, "last column inside"),
                          (x0 - 1, "column left of it"), (x1, "column right of it")):
            exp = _containing(L, px, y, "status.")
            want = [exp["cmd"]] if exp and exp.get("cmd") else []
            rep = S.send("mouse", op="click", x=px, y=y)
            got = [d["cmd"] for d in rep.get("dispatched", [])]
            if not rep.get("ok") and rep.get("error", {}).get("code") == "refused_nonclient" and not want and not exp:
                # The cell reaches the window's resize border (a narrow window): the
                # point beyond it is not client, so nothing can be clicked there --
                # which is what the layout says (no widget).
                n += 1
                continue
            S.check(rep.get("ok") and got == want,
                    "%s %s (%s) %s, x=%d: dispatches %r as the layout says (%s) -- got %r"
                    % (label, w["name"], w.get("label", ""), where, px, want, exp["name"] if exp else "no widget", got))
            n += 1
            if got:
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


def column_card(S, label):
    """The preview's column control (UI spec 9.5), drawn against clickable: the
    card and the track are where the cells' layout puts them, and the segment
    drawn as selected is the cell a click selected. Pixels of the presented frame
    against the `layout` rects a click uses."""
    check = S.check
    L = S.lmap()
    cells = [L.get("md.column[%d]" % i) for i in range(4)]
    pane = L.get("md.pane")
    if not check(all(cells) and pane is not None, "%s the column control's four cells are in the layout" % label):
        return
    scale = float(S.state("window")["window"].get("scale", 1.0))

    def frame():
        # The pointer in the pane and on no cell: the control shows, nothing hovers.
        S.send("mouse", op="move", x=pane["x"] + 20, y=pane["y"] + pane["h"] - 20)
        S.send("wait", frames=3)
        w, h, px = nd.read_raw(S.send("screenshot")["raw"])

        def at(x, y):
            i = (y * w + x) * 4
            return px[i + 2], px[i + 1], px[i]
        return at

    def near(a, b, tol=2):
        return all(abs(a[k] - b[k]) <= tol for k in range(3))

    at = frame()
    c0, c3 = cells[0], cells[3]
    my = c0["y"] + c0["h"] // 2
    page = at(c0["x"] - int(16 * scale), c0["y"] - int(11 * scale))
    track = at(c0["x"] - 1, my)
    card = at(c0["x"] - int(4 * scale), my)
    check(not near(track, card) and not near(card, page) and not near(track, page),
          "%s the control is a track on a card on the page: three surfaces (%r, %r, %r)" % (label, track, card, page))
    # The track starts 2 px left of the first cell and the card 6 px: walk left.
    x = c0["x"] - 1
    while x > c0["x"] - 40 and near(at(x, my), track):
        x -= 1
    track_pad = c0["x"] - 1 - x
    while x > c0["x"] - 40 and near(at(x, my), card):
        x -= 1
    card_pad = c0["x"] - 1 - x
    check(abs(track_pad - 2 * scale) <= 1 and abs(card_pad - (6 * scale - 1)) <= 1.5,
          "%s the track is 2 px and the card 6 px (with its 1 px border) outside the cells (%d, %d at scale %.2f)" % (label, track_pad, card_pad, scale))
    # ...and the same on the right: the card is symmetric about the cells.
    x = c3["x"] + c3["w"]
    while x < c3["x"] + c3["w"] + 40 and near(at(x, my), track):
        x += 1
    check(abs((x - (c3["x"] + c3["w"])) - track_pad) <= 1, "%s ...and the same on the right (%d)" % (label, x - (c3["x"] + c3["w"])))
    # The segment DRAWN as selected is the cell a click selected.
    bad = []
    for k in (2, 0, 3, 1):
        S.click("md.column[%d]" % k)
        S.send("wait", frames=2)
        at = frame()
        fills = [at(c["x"] + 3, c["y"] + c["h"] // 2) for c in cells]
        sel = [i for i, c in enumerate(fills) if not near(c, track)]
        if sel != [k] or S.state("doc")["doc"]["md_column"] != k:
            bad.append((k, sel))
    check(not bad, "%s the segment drawn as selected is the cell that was clicked (wrong: %r)" % (label, bad))


def to_md(S, mode):
    """Ctrl+M cycles the .md view; press it until the view is `mode`."""
    for _ in range(3):
        if S.state("doc")["doc"]["md_mode"] == mode:
            return
        S.key("ctrl+m")


def to_split(S):
    to_md(S, "split")


ALL_PARTS = ("text", "edges", "menus", "find", "palette", "grid", "md", "html", "close")
# The default for selftest (and so for tools\sweep.ps1): one size, and every part
# except the menus -- every row of every menu runs a real command and most need a
# restart after, so that part alone costs minutes. `seamtest.py --full` runs
# everything at all three sizes (360x240 is where the producers' rects first run
# past the window edge, and 1920x1150 where the menu bar shows every title).
FAST_PARTS = ("text", "edges", "find", "palette", "grid", "md", "html", "close")
FAST_SIZES = [(1280, 720)]


def run_size(exe, check, size, fx, parts=ALL_PARTS):
    W, H = size
    label = "%dx%d" % size
    S = Seam(exe, check, size, label.replace("x", "-"))
    total = 0
    clock = [time.monotonic()]

    def lap(what):
        now = time.monotonic()
        print("  --   %s %s: %.1f s" % (label, what, now - clock[0]))
        clock[0] = now

    try:
        # 1. A text file, a second tab: the chrome, the status bar, the editor.
        if "text" in parts or "edges" in parts or "menus" in parts:
            S.begin([fx["txt"], fx["other"]])
        if "text" in parts:
            total += sweep_widgets(S, label)
            lap("text surface")
        if "edges" in parts:
            S.restart()
            total += status_edges(S, label)
            lap("status edges")
        if "menus" in parts:
            S.restart()
            total += menus(S, label)
            lap("menus")

        def footer_hover():
            # The footer's cells are numbered as laid out, and the pointer over the
            # bar reveals the hover cells: rest it there so every lookup sees the
            # same (revealed) layout, whatever the last click left behind.
            S.send("mouse", op="move", x=W // 2, y=H - 4)
            S.send("wait", frames=1)

        def each(prefix, what):
            base = S.snapshot()
            prep = footer_hover if prefix == "status." else (lambda: None)
            prep()
            names = [w["name"] for w in S.layout() if w["name"].startswith(prefix)]
            check(len(names) >= 1, "%s %s: %d widgets exposed" % (label, what, len(names)))
            n = 0
            for nm in names:
                S.settle(base)
                prep()
                w = S.lmap().get(nm)
                if w is None:
                    check(False, "%s %s: %s is gone after settling" % (label, what, nm))
                    continue
                assert_click(S, w, label)
                n += 1
            S.settle(base)
            return n

        # 2. The find bar's control row and replace row.
        if "find" in parts:
            def find_bar():
                S.key("ctrl+h")
                S.send("type", text="line", burst=True)
            S.begin([fx["txt"]], find_bar)
            total += each("find.", "the find bar")
            lap("find bar")

        # 3. The palette's rows (each pick runs a command: a restart between).
        if "palette" in parts:
            def palette():
                S.key("ctrl+p")
                S.send("type", text=">", burst=True)
            S.begin([fx["txt"]], palette)
            total += each("palette.", "the palette")
            lap("palette")

        # 4. The grid.
        if "grid" in parts:
            def grid():
                if not S.state("doc")["doc"]["table"]:
                    S.key("ctrl+p")
                    S.send("type", text=">table view", burst=True)
                    S.key("enter")
            S.begin([fx["csv"]], grid)
            st = S.state("doc")
            check(st["doc"]["table"], "%s the CSV is in table view" % label)
            base = S.snapshot()
            gnames = [w["name"] for w in S.layout() if w["name"].startswith("table.")]
            check(any(n.startswith("table.cell[") for n in gnames), "%s the grid exposes cells (%d widgets)" % (label, len(gnames)))
            for nm in gnames:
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
            # The footer OVER the grid: the grid's read-only swallow had no bottom
            # bound and ate every footer press, the Text segment included (§6en).
            total += each("status.", "the footer over the grid")
            lap("grid")

        # 5. Markdown Split: the column control, the divider, the preview bar.
        if "md" in parts:
            S.begin([fx["md"]], lambda: to_split(S))
            st = S.state("doc")
            check(st["doc"]["md_mode"] == "split", "%s Ctrl+M reaches Split on the .md file (%r)" % (label, st["doc"]["md_mode"]))
            total += each("md.", "Markdown Split")
            column_card(S, label)
            total += each("vscroll.", "Markdown Split's scrollbars")
            # The footer in Split and in Read (full Preview): §6en.
            total += each("status.", "the footer in Split")
            S.begin([fx["md"]], lambda: to_md(S, "preview"))
            check(S.state("doc")["doc"]["md_mode"] == "preview", "%s Ctrl+M reaches Read on the .md file" % label)
            total += each("status.", "the footer in Read")
            lap("markdown split")

        # 5b. An HTML page (HTML reader T9): in Read, each image placeholder's action
        # from a fresh instance (still Ask), then Try again on the one that fails,
        # then the footer's Write / Split / Read on the .html tab in Read and Split.
        if "html" in parts:
            S.begin([fx["html"]], lambda: to_md(S, "preview"))
            check(S.state("doc")["doc"]["md_mode"] == "preview", "%s Ctrl+M reaches Read on the .html file" % label)
            pv = [w for w in S.layout() if w["name"].startswith("preview.")]
            check(sum(1 for w in pv if w["effect"] == "html_allow") == 3,
                  "%s the .html page in Read: 3 placeholders with the Ask action (%r)" % (label, [(w["name"], w["effect"]) for w in pv]))
            for w0 in pv:
                S.restart()
                w = S.lmap().get(w0["name"])
                if not check(w is not None, "%s %s: in the layout after a restart" % (label, w0["name"])):
                    continue
                assert_click(S, w, label)
                total += 1
            retry = [w for w in S.layout() if w["effect"] == "html_retry"]
            if check(len(retry) == 1, "%s after Show images: one Try again, for the host that refuses (%d)" % (label, len(retry))):
                assert_click(S, retry[0], label)
                total += 1
            S.restart()
            total += each("status.", "the footer on an .html tab in Read")
            S.begin([fx["html"]], lambda: to_split(S))
            check(S.state("doc")["doc"]["md_mode"] == "split", "%s Ctrl+M reaches Split on the .html file" % label)
            total += each("status.", "the footer on an .html tab in Split")
            lap("html read")

        # 6. Close last: a fresh instance, its caption close button.
        if "close" in parts:
            S.begin([fx["txt"]])
            w = S.lmap().get("caption.close")
            if check(w is not None, "%s caption.close is in the layout" % label):
                assert_click(S, w, label)
                total += 1
            lap("caption close")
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
        # The keyboard's context menu: Apps and Shift+F10 each open the editor's menu
        # once, at the caret, with no menu-bar loop; and `layout` reports every row
        # inside `ctxmenu` -- separators too, as `sep` (spec §6: k indexes the item
        # slice). The last row of an unscrolled menu that exactly fills its box was
        # once left out (the box started 1 px above the rows).
        for chord in ("apps", "shift+f10"):
            rep = S.key(chord)
            disp = [d.get("cmd") for d in rep.get("dispatched", [])]
            ov = S.state("overlay")["overlay"]["menu"]
            check(rep.get("ok") and disp.count("Context_Menu") == 1 and ov["ctx"] and not ov["mode"],
                  "%s opens the context menu exactly once, no menu-bar mode (%r, %r)" % (chord, disp, rep.get("error")))
            L = S.lmap()
            box = L.get("ctxmenu")
            rows = sorted(int(n[len("ctxmenu.item["):-1]) for n in L if n.startswith("ctxmenu.item["))
            seps = sorted(int(n[len("ctxmenu.item["):-1]) for n in L if n.startswith("ctxmenu.item[") and L[n].get("sep"))
            check(box is not None and rows == [0, 1, 2, 3, 4, 5, 6] and seps == [4],
                  "%s: layout reports every row of the editor menu, the rule as sep (%r, sep %r)" % (chord, rows, seps))
            check(not any(n.startswith("menu.item[") or n == "menu.dropdown" for n in L),
                  "%s: a context menu is reported under ctxmenu.*, not the bar's menu.* names" % chord)
            if box is not None:
                inside = all(box["y"] <= L[n]["y"] and L[n]["y"] + L[n]["h"] <= box["y"] + box["h"] + 0.01
                             for n in L if n.startswith("ctxmenu.item["))
                check(inside, "%s: every row lies inside ctxmenu" % chord)
                c = L.get("caret")
                check(c is not None and abs(box["x"] - c["x"]) < 1 and abs(box["y"] - (c["y"] + c["h"])) < 2,
                      "%s: the menu opens at the caret (box %r,%r; caret %r)" % (chord, box["x"], box["y"], c and (c["x"], c["y"], c["h"])))
            S.key("esc")
        ctx_menus(S, check, fx, x0, y0)
        S.stop()
        S.start([fx["txt"]])
        if S.state("doc")["doc"]["wrap"]:
            S.key("alt+z")
        # Non-client refusals.
        rep = S.send("mouse", op="click", x=600, y=1)
        check(not rep.get("ok") and rep["error"]["code"] == "refused_nonclient", "a press on the resize border is refused (%r)" % rep.get("error"))
        rep = S.send("mouse", op="click", on="caption.max")
        check(not rep.get("ok") and rep["error"]["code"] == "refused_nonclient", "a press on maximize is refused")
        rep = S.send("mouse", op="click", on="caption.min")
        check(not rep.get("ok") and rep["error"]["code"] == "refused_nonclient", "a press on minimize is refused")
        check(S.state("window")["window"]["visible"] is False, "...and the hidden window stays hidden")

        # Text positions. `at` is resolved through doc_pos_at, the predicate the
        # press itself asks, so the caret must land exactly where it was aimed --
        # read back through the state dump's own line/col.
        S.key("ctrl+home")
        for ln, col in ((5, 10), (2, 1), (12, 31), (1, 32)):
            rep = S.send("mouse", op="click", at={"line": ln, "col": col})
            c = S.state("doc")["doc"]["caret"]
            check(rep.get("ok") and (c["line"], c["col"]) == (ln, col),
                  "mouse at:{line %d, col %d} puts the caret there (got line %r col %r, %r)" % (ln, col, c["line"], c["col"], rep.get("error")))
        for off in (0, 123, 200):
            rep = S.send("mouse", op="click", at={"offset": off})
            got = S.state("doc")["doc"]["caret"]["offset"]
            check(rep.get("ok") and got == off, "mouse at:{offset %d} puts the caret there (got %r)" % (off, got))
        S.send("mouse", op="click", at={"line": 3, "col": 6})
        a36 = S.state("doc")["doc"]["caret"]["offset"]
        rep = S.send("mouse", op="drag", at={"line": 3, "col": 6}, to_at={"line": 4, "col": 15}, steps=4)
        d = S.state("doc")["doc"]
        check(rep.get("ok") and d["anchor"]["offset"] == a36 and (d["caret"]["line"], d["caret"]["col"]) == (4, 15),
              "a drag from at:{3,6} to to_at:{4,15} selects exactly that span (anchor %r, want offset %d; caret %r)" % (d["anchor"], a36, d["caret"]))
        rep = S.send("mouse", op="click", at={"line": 280, "col": 1})
        check(not rep.get("ok") and rep["error"]["code"] == "not_visible", "at: a line on no drawn row is not_visible, not a guess (%r)" % rep.get("error"))
        S.key("ctrl+home")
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


def _ctx_pick(S, check, what, k, want_cmd):
    """The open context menu's row k: reported with the spec §6 shape, inside the
    `ctxmenu` box, naming `want_cmd`, and CLICKED BY NAME -- the driver aims at the
    centre of the rect the layout reports, so a report that is not the drawn row
    misses and the effect check after this fails."""
    L = S.lmap()
    box, row = L.get("ctxmenu"), L.get("ctxmenu.item[%d]" % k)
    tg = S.send("layout").get("ctxmenu.target")
    if not check(box is not None and row is not None and tg is not None,
                 "%s: the right press opened a context menu with ctxmenu.item[%d] and ctxmenu.target (%r)" % (what, k, tg)):
        return False
    keys = {"x", "y", "w", "h", "cmd", "enabled", "hover", "kbd"}
    check(keys <= set(row) and row["cmd"] == want_cmd and row["enabled"],
          "%s: ctxmenu.item[%d] is a live %s row with %s (%r)" % (what, k, want_cmd, sorted(keys), {n: row.get(n) for n in keys}))
    rep = S.click("ctxmenu.item[%d]" % k)
    check(rep.get("ok") and not S.state("overlay")["overlay"]["menu"]["ctx"],
          "%s: clicking ctxmenu.item[%d] by name picks it and closes the menu (%r)" % (what, k, rep.get("error")))
    return True


def ctx_menus(S, check, fx, x0, y0):
    """Spec §6's driver names, end to end: a real right press on each surface opens
    its menu, and a click on `ctxmenu.item[1]` BY NAME does what the row says."""
    # The editor: a word selected, a right press inside it, Copy (row 1).
    # By text position (the gestures above scrolled sideways): "alpha" on line 3.
    S.key("ctrl+home")
    S.send("mouse", op="click", at={"line": 3, "col": 12}, clicks=2)
    word = S.state("doc")["doc"]["selection"]["text"]
    S.send("clipboard", op="set", text="sentinel")
    S.send("mouse", op="click", at={"line": 3, "col": 13}, button="right")
    tg = S.send("layout").get("ctxmenu.target") or {}
    check(tg.get("surface") == "Editor", "editor: ctxmenu.target names the Editor surface (%r)" % tg)
    if _ctx_pick(S, check, "editor", 1, "Copy"):
        clip = S.send("clipboard", op="get").get("text")
        check(word.strip() != "" and clip == word, "editor: ctxmenu.item[1] copied the selection (%r, want %r)" % (clip, word))
    # A URL under the press adds Open Link, last (row 7, after a rule at 4).
    S.key("ctrl+home")
    rep = S.send("mouse", op="click", at={"line": 5, "col": 20}, button="right")
    L = S.lmap()
    last = max((int(n[len("ctxmenu.item["):-1]) for n in L if n.startswith("ctxmenu.item[")), default=-1)
    check(rep.get("ok") and last >= 0 and L["ctxmenu.item[%d]" % last].get("cmd") == "Open_Link_At",
          "editor: a press on a URL ends the menu with Open Link (%r)" % (L.get("ctxmenu.item[%d]" % last),))
    S.key("esc")

    # The filter view: rows matching "alpha", a selection, Copy.
    S.key("ctrl+p")
    S.send("type", text=">filter to matching lines", burst=True)
    S.key("enter")
    S.send("type", text="005", burst=True)
    S.send("wait", until="idle", timeout_ms=10000)
    ed = S.lmap().get("editor")
    st = S.state("doc")["doc"]
    if check(ed is not None and st.get("filter"), "filter: Filter Lines is on (%r)" % st.get("view")):
        fy = int(ed["y"] + 10)
        # A click gives the list the keys (a double click would jump out); Ctrl+A
        # then selects every row, and the right press inside keeps it.
        S.send("mouse", op="click", x=int(ed["x"] + 6), y=fy)
        S.key("ctrl+a")
        S.send("clipboard", op="set", text="sentinel")
        S.send("mouse", op="click", x=int(ed["x"] + 30), y=fy, button="right")
        tg = S.send("layout").get("ctxmenu.target") or {}
        check(tg.get("surface") == "Filter", "filter: ctxmenu.target names the Filter surface (%r)" % tg)
        if _ctx_pick(S, check, "filter", 0, "Copy"):
            clip = S.send("clipboard", op="get").get("text") or ""
            check(clip.startswith("line 005"), "filter: ctxmenu.item[0] copied the filter selection (%r)" % clip[:40])
    S.stop()

    # The grid: a right press on a cell, Copy Row (row 1), then Filter to This Value.
    S.start([fx["csv"]])
    if not S.state("doc")["doc"]["table"]:
        S.key("ctrl+p")
        S.send("type", text=">table view", burst=True)
        S.key("enter")
    cells = [n for n in S.lmap() if n.startswith("table.cell[")]
    if check(len(cells) > 0, "grid: the grid exposes cells"):
        cell = sorted(cells)[0]
        S.send("clipboard", op="set", text="sentinel")
        S.click(cell, button="right")
        tg = S.send("layout").get("ctxmenu.target") or {}
        check(tg.get("surface") == "Table_Cell", "grid: ctxmenu.target names the Table_Cell surface (%r on %s)" % (tg, cell))
        if _ctx_pick(S, check, "grid", 1, "Copy_Row"):
            clip = S.send("clipboard", op="get").get("text") or ""
            check(clip in ("pear,3,Oslo", "apple,10,Lima", "fig,7,Rome", "kiwi,1,Nara"),
                  "grid: ctxmenu.item[1] copied the cell's row (%r from %s)" % (clip, cell))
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
    # Images on the driven fake hop's two hosts: img.example.com answers, every
    # other host (cdn.example.org) is refused. Nothing leaves the process.
    fx["html"] = w("page.html", "<!doctype html><title>Seam</title><h1>Seam page</h1>\n<p>" + para + "</p>"
                   + '<img src="https://img.example.com/a.png" alt="first">\n<p>between</p>\n'
                   + '<img src="https://img.example.com/b.png" alt="second">\n<p>' + para + "</p>\n"
                   + '<img src="https://cdn.example.org/c.png" alt="third"><p>end</p>\n')
    return fx


def t4(exe, check, sizes=FAST_SIZES, parts=FAST_PARTS):
    print("-- T4: the layout seam (%s at %s; seamtest.py --full for everything) and the mouse gestures --"
          % (",".join(parts), ";".join("%dx%d" % s for s in sizes)))
    fx = fixtures()
    for size in sizes:
        n = run_size(exe, check, size, fx, parts)
        print("  --   %dx%d: %d widget clicks" % (size[0], size[1], n))
    gestures(exe, check, fx)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--exe", default=nd.DEFAULT_EXE)
    ap.add_argument("--full", action="store_true", help="every part at 360x240, 1280x720 and 1920x1150 (slow)")
    ap.add_argument("--sizes", default=None, help="e.g. 1280,720;360,240 (default: 1280,720, or all three with --full)")
    ap.add_argument("--parts", default=None, help="comma list of %s (default: %s, or all with --full)" % (",".join(ALL_PARTS), ",".join(FAST_PARTS)))
    ap.add_argument("--no-gestures", action="store_true")
    a = ap.parse_args()
    bad = [0]

    def check(cond, label):
        if not cond:
            bad[0] += 1
        print("  %-4s %s" % ("ok" if cond else "FAIL", label), flush=True)
        return cond

    sizes = SIZES if a.full else FAST_SIZES
    if a.sizes == "none":
        sizes = []
    elif a.sizes:
        sizes = [tuple(int(v) for v in s.split(",")) for s in a.sizes.split(";")]
    parts = ALL_PARTS if a.full else FAST_PARTS
    if a.parts:
        parts = tuple(p for p in a.parts.split(",") if p)
        unknown = [p for p in parts if p not in ALL_PARTS]
        if unknown:
            ap.error("unknown part(s) %s" % unknown)
    fx = fixtures()
    t0 = time.monotonic()
    try:
        for size in sizes:
            n = run_size(a.exe, check, size, fx, parts)
            print("  --   %dx%d: %d widget clicks" % (size[0], size[1], n), flush=True)
        if not a.no_gestures:
            gestures(a.exe, check, fx)
    except Exception as e:
        import traceback
        traceback.print_exc()
        check(False, "seamtest raised %s: %s" % (type(e).__name__, e))
    print("seamtest: %s (%.0f s)" % ("all ok" if bad[0] == 0 else "FAIL -- %d failure(s)" % bad[0], time.monotonic() - t0))
    return 1 if bad[0] else 0


if __name__ == "__main__":
    sys.exit(main())
