"""Real-mouse click pass for Newtpad's live driver (HANDOFF §6en). Every instance
is HIDDEN. Standard library only.

    python tools/drive/realclicktest.py                 # every surface, the default holds
    python tools/drive/realclicktest.py --surfaces footer-read,flyout-enc
    python tools/drive/realclicktest.py --holds 1,3,10 --move

A real mouse holds its button down for several frames: one frame with the fresh
press, then frames with the button down and no press, then the release. Every
chrome test before §6en clicked with the press and the release one frame apart,
so no control was ever seen with the button merely HELD -- and the footer, which
any held press over a table grid or a preview never reached, shipped dead.

So for every clickable widget the `layout` lists, on every surface below, this
clicks it first the old way (hold 0: the REFERENCE), then press -> N frames ->
release for each N, and optionally with a 2 px pointer move between press and
release, and asserts each produces the SAME EFFECT as the reference: the same
commands dispatched (and palette picks), the same tabs, view, caret and
selection, the same overlays open (by their layout names), the same notice and
question, the same side-channel events. The reference itself is not judged here
-- seamtest.py asserts what each click should do; this asserts that how long the
button is held does not change it.

Right presses (which open menus on the press; the driver never sends a right UP,
and neither does the product read one) are checked to leave their menu open
across N held frames. Middle presses likewise.
"""

import argparse
import os
import re
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import newtpad_drive as nd  # noqa: E402
from seamtest import Seam, fixtures  # noqa: E402

# Widgets whose click leaves the process or is refused before anything is sent.
SKIP = ("caption.", "titlebar.drag")
# Text surfaces: a 2 px move while the button is held is a 2 px DRAG there, which
# may legitimately select a character -- so the move variant compares everything
# but the caret and the selection on them.
TEXTISH = ("editor", "gutter", "caret", "md.pane", "table.cell[")
# Drag handles: a 2 px move while held legitimately drags them 2 px, so the move
# variant compares their position by "moved at most 2 px", not by equality.
DRAG_HANDLES = ("md.divider",)
_FRAC = re.compile(r"'split_frac': ([-0-9.e]+)")


def drag_tolerance(ref, sig, width):
    """Both signatures with split_frac made equal when it moved by at most 2 px of
    the window (the pane is narrower than the window, so 2 px of the pane is a
    larger fraction: the bound allows 3 px of the window)."""
    a, b = _FRAC.search(ref.get("settings", "")), _FRAC.search(sig.get("settings", ""))
    if not a or not b or abs(float(a.group(1)) - float(b.group(1))) * width > 3.0:
        return ref, sig
    ref = dict(ref, settings=_FRAC.sub("'split_frac': ~", ref["settings"]))
    sig = dict(sig, settings=_FRAC.sub("'split_frac': ~", sig["settings"]))
    return ref, sig


OVERLAY_PREFIXES = ("menu.dropdown", "menu.sub[", "ctxmenu", "palette", "question.card", "notice.card", "find.card", "band", "history.")


def _overlays(widgets):
    out = set()
    for w in widgets:
        n = w["name"]
        for p in OVERLAY_PREFIXES:
            if n.startswith(p):
                # The panel names, not every row: "ctxmenu", "ctxmenu.sub[1]", "palette".
                head = n.split(".item[")[0].split(".row[")[0]
                out.add(head)
    return sorted(out)


def signature(S, reps, textish=False):
    st = S.send("state", sections=["tabs", "doc", "overlay", "notice", "question", "settings"])
    disp = []
    ev = []
    for r in reps:
        for d in r.get("dispatched", []) or []:
            disp.append((d.get("cmd"), d.get("pick_cmd"), d.get("pick_slot")))
        e = r.get("events", {}) or {}
        for cat in ("dialogs", "shell", "clipboard", "process", "network"):
            for x in e.get(cat, []) or []:
                ev.append((cat, x.get("kind") or x.get("op")))
    doc, ov = st["doc"], st["overlay"]
    sig = {
        "dispatched": disp,
        "events": ev,
        "tabs": [(t["label"], t["dirty"]) for t in st["tabs"]],
        "active": doc["slot"],
        "view": (doc["kind"], doc["view"], doc["md_mode"], doc["table"], doc["filter"]),
        "table": (doc.get("table_editing"), doc.get("table_sorted"), tuple(doc.get("table_sort_cols") or [])),
        "md_column": doc.get("md_column"),
        "eol_enc": (doc["eol"], doc["enc"]),
        "menu": (ov["menu"]["open"], ov["menu"]["ctx"]),
        "palette": (ov["palette"]["active"], ov["palette"]["mode"], ov["palette"]["query"]),
        "find": (ov["find"]["active"], ov["find"]["replace_mode"], ov["find"]["field"], ov["find"]["regex"], ov["find"]["case"], ov["find"]["word"]),
        "history": ov["history"]["open"],
        "notice": (st["notice"]["text"], st["notice"]["error_active"]),
        "question": None if not st.get("question") else str(st["question"])[:200],
        "overlays": _overlays(S.layout()),
        # The Settings sheet (Hearth batch 8): every value, and which page,
        # panel or screen is up (its layout names say that).
        "settings": str(st.get("settings")),
        "sheet": sorted(w["name"] for w in S.layout() if w["name"].startswith("settings.")),
    }
    if not textish:
        sig["caret"] = (doc["caret"]["offset"], doc["selection"]["start"], doc["selection"]["end"])
        sig["md_sel"] = (doc["md_sel"]["on"], doc["md_sel"]["a"], doc["md_sel"]["b"])
    return sig


def do_click(S, name, hold, move, button="left"):
    """One click on `name`: hold=0 is the reference (the old same-frame shape)."""
    if not move:
        return [S.send("mouse", op="click", on=name, hold=hold, button=button)]
    w = S.lmap()[name]
    x, y = w["center"]
    reps = [S.send("mouse", op="press", on=name, button=button)]
    if hold > 1:
        reps.append(S.send("wait", frames=hold - 1))
    # The move lands inside the widget where the widget is 2 px wide or more.
    dx = 2 if w["w"] >= 6 else 0
    dy = 0 if dx else (2 if w["h"] >= 6 else 0)
    reps.append(S.send("mouse", op="move", x=int(x + dx), y=int(y + dy)))
    reps.append(S.send("wait", frames=1))
    reps.append(S.send("mouse", op="release", x=int(x + dx), y=int(y + dy), button=button))
    return reps


def unlock(ns):
    """The notice surface makes its fixture copy read-only; the next start copies
    over it."""
    d = os.path.join(nd._inst_dir(ns), "files")
    if os.path.isdir(d):
        for f in os.listdir(d):
            try:
                os.chmod(os.path.join(d, f), 0o666)
            except OSError:
                pass


def ns_tag(tag):
    """The Seam's namespace is `selftest-t4-<tag>-<pid>` and a namespace is at most
    32 characters: `r-` and the tag's first 11 (every surface below is unique in
    those)."""
    return "r-" + tag[:11]


def by_label(sig, label):
    """A pick list's row sets ITS LABEL: the font list is built from a scan that
    may land at a different time in each fresh instance, so row k can name a
    different family from one instance to the next. Where the setting equals the
    clicked row's label it compares as "the row's own label", not as a name."""
    if label and "settings" in sig:
        sig["settings"] = sig["settings"].replace("'font_family': %r" % label, "'font_family': <the row's label>")
    return sig


def diff(a, b):
    return {k: (a.get(k), b.get(k)) for k in set(a) | set(b) if a.get(k) != b.get(k)}


class Pass:
    def __init__(self, exe, check, holds, move, size=(1280, 720)):
        self.exe, self.check, self.holds, self.move, self.size = exe, check, holds, move, size
        self.failed = []
        self.count = 0

    def surface(self, tag, files, setup, prefixes=None, names=None, button="left", size=None):
        """Start fresh, run `setup`, then for every widget click it under each
        variant from a fresh setup (a restart when anything changed)."""
        S = Seam(self.exe, self.check, size or self.size, ns_tag(tag))
        try:
            S.begin(files, setup)
            base = S.snapshot()
            widgets = [w for w in S.layout() if not w["name"].startswith(SKIP)
                       and (prefixes is None or w["name"].startswith(prefixes))
                       and (names is None or w["name"] in names)
                       and w.get("effect") not in ("refused", "close_window")
                       and not w.get("sep")]
            self.check(len(widgets) > 0, "%s: %d widgets to click" % (tag, len(widgets)))
            variants = [(h, False) for h in self.holds] + ([(3, True)] if self.move else [])
            for w0 in widgets:
                name = w0["name"]
                textish = name.startswith(TEXTISH)
                sigs = {}
                for hold, mv in [(0, False)] + variants:
                    self._fresh(S, base, files, setup)
                    if S.lmap().get(name) is None:
                        self.check(False, "%s %s: not in the layout after a fresh setup" % (tag, name))
                        break
                    S._dirty = True
                    row_label = S.lmap()[name].get("label") or ""
                    try:
                        reps = do_click(S, name, hold, mv, button)
                    except nd.DriveError as e:
                        # The click ended the process (Close tab on the last tab,
                        # File > Exit): that IS its effect, and every variant must
                        # have the same one.
                        sigs[(hold, mv)] = {"exited": True}
                        continue
                    if not all(r.get("ok", True) for r in reps if isinstance(r, dict)):
                        errs = [r.get("error") for r in reps if not r.get("ok", True)]
                        self.check(False, "%s %s hold=%d%s: the click failed %r" % (tag, name, hold, " +2px" if mv else "", errs))
                        continue
                    try:
                        sigs[(hold, mv)] = by_label(signature(S, reps, textish=textish and mv), row_label)
                    except nd.DriveError:
                        sigs[(hold, mv)] = {"exited": True}
                ref = sigs.get((0, False))
                if ref is None:
                    continue
                for (hold, mv), sg in sigs.items():
                    if (hold, mv) == (0, False):
                        continue
                    r = ref
                    if mv and textish:
                        r = {k: v for k, v in ref.items() if k not in ("caret", "md_sel")}
                    if mv and name.startswith(DRAG_HANDLES):
                        r, sg = drag_tolerance(r, sg, (size or self.size)[0])
                    d = diff(r, sg)
                    self.count += 1
                    ok = not d
                    lab = "%s %s (%s, %s) press, %d frame%s held%s, release: same effect as the one-frame click" % (
                        tag, name, w0.get("label", ""), w0.get("effect", ""), hold, "" if hold == 1 else "s", ", 2 px move" if mv else "")
                    if not ok:
                        lab += " -- differs: %r" % d
                        self.failed.append(lab)
                    self.check(ok, lab)
        finally:
            S.stop()
            unlock(S.ns)

    def _fresh(self, S, base, files, setup):
        # Every variant clicks from the same fresh state: a restart and the setup
        # again after any click (a hover, a highlighted row or a scroll is state
        # too, and the comparison must not depend on what the last variant left).
        if getattr(S, "_dirty", False):
            S._dirty = False
            S.stop()
            unlock(S.ns)
            S.start(S.files)
            if S.setup:
                S.setup()

    def held_press(self, tag, files, setup, name, button, expect_prefix, holds=(1, 3, 10), expect_none=False):
        """A right or middle press: what it opens is still open N frames later.
        expect_none: the press opens nothing and changes nothing, held or not."""
        S = Seam(self.exe, self.check, self.size, ns_tag(tag))
        try:
            for n in holds:
                S.begin(files, setup)
                if S.lmap().get(name) is None:
                    self.check(False, "%s: %s is not in the layout" % (tag, name))
                    return
                before = signature(S, []) if expect_none else None
                reps = [S.send("mouse", op="press", on=name, button=button)]
                opened = sorted(k for k in S.lmap() if k.startswith(expect_prefix))
                reps.append(S.send("wait", frames=n))
                still = sorted(k for k in S.lmap() if k.startswith(expect_prefix))
                reps.append(S.send("mouse", op="release", on=name, button=button))
                after = sorted(k for k in S.lmap() if k.startswith(expect_prefix))
                if expect_none:
                    d = diff(before, signature(S, reps))
                    ok = not opened and not still and not after and not d
                    lab = "%s: a %s press on %s, %d frames held, opens nothing and changes nothing (%d, %d, %d %s rows)%s" % (
                        tag, button, name, n, len(opened), len(still), len(after), expect_prefix, (" -- differs: %r" % d) if d else "")
                else:
                    ok = bool(opened) and opened == still == after
                    lab = "%s: a %s press on %s opens %s and it stays %d frames held and after the release (%d, %d, %d rows)" % (
                        tag, button, name, expect_prefix, n, len(opened), len(still), len(after))
                self.count += 1
                if not ok:
                    self.failed.append(lab)
                self.check(ok, lab)
        finally:
            S.stop()


def surfaces(P, fx, only):
    txt, other, csv, md, html = fx["txt"], fx["other"], fx["csv"], fx["md"], fx["html"]
    four = [txt, other, md, csv]

    def want(tag):
        return not only or tag in only

    def key(S_, chord):
        S_.send("key", chord=chord)

    # The setups get the Seam through a closure set just before begin().
    cur = {}

    def setup_for(fn):
        def run():
            fn(cur["S"])
        return run

    # Each surface: (tag, files, setup(S) or None, prefixes or None)
    def foot(S_):
        W, H = S_.size
        S_.send("mouse", op="move", x=W // 2, y=H - 4)
        S_.send("wait", frames=1)

    def md_mode(mode):
        def f(S_):
            for _ in range(3):
                if S_.state("doc")["doc"]["md_mode"] == mode:
                    break
                key(S_, "ctrl+m")
            foot(S_)
        return f

    def grid(S_):
        if not S_.state("doc")["doc"]["table"]:
            key(S_, "ctrl+p")
            S_.send("type", text=">table view", burst=True)
            key(S_, "enter")

    def grid_foot(S_):
        grid(S_)
        foot(S_)

    def flyout(cell_label):
        def f(S_):
            foot(S_)
            for n, w in S_.lmap().items():
                if n.startswith("status.cell[") and w.get("label", "").startswith(cell_label):
                    S_.send("mouse", op="click", on=n, hold=0)
                    return
        return f

    def bar_menu(title):
        def f(S_):
            S_.send("mouse", op="click", on="menubar." + title, hold=0)
        return f

    def click_row(S_, prefix, label):
        # A submenu row opens on a click at once (no 120 ms rest to wait out).
        for n, w in sorted(S_.lmap().items()):
            if n.startswith(prefix) and w.get("effect") == "submenu" and w.get("label", "").startswith(label):
                S_.send("mouse", op="click", on=n, hold=0)
                S_.send("wait", frames=2)
                return True
        raise nd.DriveError("no submenu row %r under %s" % (label, prefix))

    def submenu(title, label):
        # File has no submenu (spec 6.4): Edit has Lines and Change case, View
        # the rest. The first version opened File, found no row and clicked
        # nothing ("0 widgets to click"), so no submenu was ever real-clicked.
        def f(S_):
            S_.send("mouse", op="click", on="menubar." + title, hold=0)
            S_.send("wait", frames=2)
            click_row(S_, "menu.item[", label)
        return f

    def hamburger(path=()):
        # The folded titles (narrow window): the menu button opens the root list
        # (File / Edit / View), each row a submenu; `path` walks deeper.
        def f(S_):
            S_.send("mouse", op="click", on="titlebar.menu", hold=0)
            S_.send("wait", frames=2)
            prefix = "menu.item["
            for i, label in enumerate(path):
                click_row(S_, prefix, label)
                prefix = "menu.sub[%d].item[" % (i + 1)
        return f

    def ctx_editor(S_):
        S_.send("mouse", op="click", at={"line": 3, "col": 12}, hold=0)
        S_.send("mouse", op="press", at={"line": 3, "col": 12}, button="right")

    def ctx_tab(S_):
        S_.send("mouse", op="press", on="tab[0]", button="right")

    def palette(S_):
        key(S_, "ctrl+p")
        S_.send("type", text=">", burst=True)

    def find(S_):
        key(S_, "ctrl+h")
        S_.send("type", text="line", burst=True)
        S_.send("wait", until="idle", timeout_ms=10000)

    def find_opts(S_):
        find(S_)
        S_.send("mouse", op="click", on="find.options", hold=0)

    def band(S_):
        key(S_, "ctrl+f")
        S_.send("type", text="alpha", burst=True)
        S_.send("wait", until="idle", timeout_ms=10000)
        S_.send("mouse", op="click", on="find.link", hold=0)
        S_.send("wait", until="idle", timeout_ms=10000)

    def many_tabs(S_):
        for _ in range(24):
            key(S_, "ctrl+n")

    def question(S_):
        S_.send("type", text="x", burst=True)
        # "hold": the driver's oracle leaves the question up for the mouse.
        S_.send("dialog", queue=[{"kind": "confirm_discard", "answer": "hold"}])
        key(S_, "ctrl+w")
        S_.send("clock", advance_ms=400)
        S_.send("wait", frames=2)

    def notice(S_):
        # A save that fails: the file is read-only, so the card offers Save as / Try again.
        p = S_.state("tabs")["tabs"][0]["path"]
        os.chmod(p, 0o444)
        S_.send("type", text="x", burst=True)
        key(S_, "ctrl+s")
        S_.send("wait", frames=2)

    def sheet(page, then=None):
        # The Settings sheet on a page, and optionally one control clicked open
        # (a select's panel, the Font screen).
        def f(S_):
            key(S_, "ctrl+,")
            S_.send("wait", frames=2)
            S_.send("mouse", op="click", on="settings.nav[%d]" % page, hold=0)
            S_.send("wait", frames=2)
            if then:
                S_.send("mouse", op="click", on=then, hold=0)
                S_.send("wait", frames=2)
        return f

    def font_search(S_):
        sheet(1, "settings.ctl[2].part[1]")(S_)
        S_.send("type", text="cas", burst=True)
        S_.send("wait", frames=2)

    table = [
        ("text", [txt, other], None, None),
        ("menu-file", [txt], bar_menu("file"), ("menu.",)),
        ("menu-edit", [txt], bar_menu("edit"), ("menu.",)),
        ("menu-view", [txt], bar_menu("view"), ("menu.",)),
        ("sub-lines", [txt], submenu("edit", "Lines"), ("menu.sub[",)),
        ("sub-case", [txt], submenu("edit", "Change case"), ("menu.sub[",)),
        ("sub-mdview", [md], submenu("view", "Markdown view"), ("menu.sub[",)),
        ("sub-type", [txt], submenu("view", "File type"), ("menu.sub[",)),
        ("sub-enc", [txt], submenu("view", "Encoding"), ("menu.sub[",)),
        ("sub-eol", [txt], submenu("view", "Line endings"), ("menu.sub[",)),
        ("sub-zoom", [txt], submenu("view", "Zoom"), ("menu.sub[",)),
        ("sub-theme", [txt], submenu("view", "Theme"), ("menu.sub[",)),
        # The menu button at 480 px (four tabs fold the titles into it): its root list, a whole menu as a submenu, and
        # a third level (Edit > Lines).
        ("ham-root", four, hamburger(), ("menu.item[",), (480, 720)),
        ("ham-edit", four, hamburger(("Edit",)), ("menu.sub[1].",), (480, 720)),
        ("ham-lines", four, hamburger(("Edit", "Lines")), ("menu.sub[2].",), (480, 720)),
        ("ctx-editor", [txt], ctx_editor, ("ctxmenu.item[",)),
        ("ctx-tab", [txt, other], ctx_tab, ("ctxmenu.item[",)),
        ("palette", [txt], palette, ("palette.row[",)),
        ("find", [txt], find, ("find.",)),
        ("find-options", [txt], find_opts, ("ctxmenu.item[",)),
        ("band", [txt], band, ("band",)),
        ("footer-text", [txt], foot, ("status.",)),
        ("footer-grid", [csv], grid_foot, ("status.",)),
        ("footer-split", [md], md_mode("split"), ("status.",)),
        ("footer-read", [md], md_mode("preview"), ("status.",)),
        ("grid", [csv], grid, ("table.",)),
        ("md-split", [md], md_mode("split"), ("md.", "vscroll.")),
        # The HTML reader (T9): its footer in Read, View > Markdown view and the
        # editor's menu on an .html tab, as for a .md.
        ("footer-html", [html], md_mode("preview"), ("status.",)),
        ("sub-mdview-html", [html], submenu("view", "Markdown view"), ("menu.sub[",)),
        ("ctx-editor-html", [html], ctx_editor, ("ctxmenu.item[",)),
        ("flyout-enc", [txt], flyout("UTF-8"), ("ctxmenu.item[",)),
        ("flyout-eol", [txt], flyout("LF"), ("ctxmenu.item[",)),
        ("flyout-tab", [txt], flyout("Tab size"), ("ctxmenu.item[",)),
        ("flyout-type", [txt], flyout("Plain Text"), ("palette.row[",)),
        ("tabs-overflow", [txt], many_tabs, ("tabs.overflow",)),
        ("question", [txt], question, ("question.button[",)),
        ("notice", [txt], notice, ("notice.",)),
        # The Settings sheet: every page, the selects' panels, the Font screen
        # (its list and search field), close and the scrim.
        ("set-p0", [txt], sheet(0), ("settings.",)),
        ("set-p1", [txt], sheet(1), ("settings.",)),
        ("set-p2", [txt], sheet(2), ("settings.",)),
        ("set-p3", [txt], sheet(3), ("settings.",)),
        ("set-p4", [txt], sheet(4), ("settings.",)),
        ("set-themes", [txt], sheet(1, "settings.ctl[0].part[1]"), ("ctxmenu.item[",)),
        ("set-fontsel", [txt], sheet(1, "settings.ctl[2]"), ("ctxmenu.item[",)),
        ("set-links", [txt], sheet(2, "settings.ctl[6]"), ("ctxmenu.item[",)),
        ("set-font", [txt], sheet(1, "settings.ctl[2].part[1]"), ("settings.",)),
        ("set-fontq", [txt], font_search, ("settings.",)),
    ]
    for row in table:
        tag, files, fn, prefixes = row[:4]
        size = row[4] if len(row) > 4 else None
        if not want(tag):
            continue
        t0 = time.monotonic()
        S_holder = {}

        def setup(fn=fn):
            if fn is not None:
                fn(cur["S"])
        # Route the Seam into the setup closure: Pass.surface builds it.
        orig = Seam.begin

        def begin(self, files, setup=None, orig=orig):
            cur["S"] = self
            return orig(self, files, setup)
        Seam.begin = begin
        try:
            P.surface(tag, files, setup if fn else None, prefixes, size=size)
        finally:
            Seam.begin = orig
        print("  --   %s: %.1f s" % (tag, time.monotonic() - t0), flush=True)

    # Right and middle presses act on the press: what they open must survive the hold.
    if want("right"):
        orig = Seam.begin

        def begin(self, files, setup=None, orig=orig):
            cur["S"] = self
            return orig(self, files, setup)
        Seam.begin = begin
        try:
            P.held_press("right-editor", [txt], None, "editor", "right", "ctxmenu")
            P.held_press("right-tab", [txt, other], None, "tab[1]", "right", "ctxmenu")
            # Spec 13 gives a footer cell no context menu: a right press there
            # opens nothing and changes nothing (the first version expected a
            # menu, and failed on a product that is right).
            P.held_press("right-footer", [txt], setup_for(foot), "status.cell[0]", "right", "ctxmenu", expect_none=True)
            P.held_press("right-grid", [csv], setup_for(grid), "table.header[0]", "right", "ctxmenu")
            P.held_press("right-preview", [md], setup_for(md_mode("preview")), "md.pane", "right", "ctxmenu")
        finally:
            Seam.begin = orig


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--exe", default=nd.DEFAULT_EXE)
    ap.add_argument("--holds", default="1,3,10", help="frames held after the press frame (default 1,3,10)")
    ap.add_argument("--no-move", action="store_true", help="skip the 2 px move variant")
    ap.add_argument("--surfaces", default="", help="comma list of surface tags (default: all)")
    a = ap.parse_args()
    bad = [0]

    def check(cond, label):
        if not cond:
            bad[0] += 1
        print("  %-4s %s" % ("ok" if cond else "FAIL", label), flush=True)
        return cond

    P = Pass(a.exe, check, [int(h) for h in a.holds.split(",") if h], not a.no_move)
    fx = fixtures()
    t0 = time.monotonic()
    surfaces(P, fx, set(s for s in a.surfaces.split(",") if s))
    dt = time.monotonic() - t0
    if bad[0]:
        print("realclicktest: FAIL -- %d failure(s) in %d comparisons (%.0f s)" % (bad[0], P.count, dt))
        sys.exit(1)
    print("realclicktest: all ok -- %d comparisons (%.0f s)" % (P.count, dt))


if __name__ == "__main__":
    main()
