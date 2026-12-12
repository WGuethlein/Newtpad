"""High-contrast seam test (UI spec 17.2): what is DRAWN on a Highlight fill.

    python tools/drive/hcseamtest.py            # every surface, hidden
    python tools/drive/hcseamtest.py --dump DIR  # also write each failing crop as a PNG

The rule under test: with Windows' high contrast on, a hover / pressed / selected
fill is COLOR_HIGHLIGHT and the text and icons on it are COLOR_HIGHLIGHTTEXT.
WindowText on Highlight can be 1.9 : 1. The unit test (`newtpad hctest`) checks
the role table; it cannot see a draw site that passes Text_Primary on a hovered
row. This reads the PIXELS of the presented frame instead: for every widget the
`layout` command names, on every surface, the pointer goes to its centre and the
widget's rect is read back. Where that rect now holds a Highlight fill, no pixel
in it may be near WindowText. The selected editor text is checked the same way.

The driven instance uses the Night sky colours whatever the machine is set to.
Standard library only. Every instance is HIDDEN.
"""

import argparse
import os
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import newtpad_drive as nd  # noqa: E402

HIGHLIGHT = (0xD6, 0xB4, 0xFD)
WINDOW_TEXT = (0xFF, 0xFF, 0xFF)
# A pixel is "lit" when it is the Highlight fill, "wrong" when it is nearer to
# WindowText than a HighlightText glyph's edge on Highlight can ever be: an
# anti-aliased dark glyph only moves a pixel DOWN from (214,180,253).
LIT_TOL = 6
WRONG_G = 222
# A hover fill covers at least this share of its widget's rect.
LIT_SHARE = 0.15


class Frame:
    def __init__(self, ns):
        rep = nd.send(ns, "screenshot")
        self.w, self.h, self.px = nd.read_raw(rep["raw"])

    def at(self, x, y):
        i = (y * self.w + x) * 4
        return self.px[i + 2], self.px[i + 1], self.px[i]

    def census(self, x, y, w, h, inset=2):
        """(pixels, lit, wrong) in the rect, `inset` px in from each edge."""
        x0, y0 = max(0, x + inset), max(0, y + inset)
        x1, y1 = min(self.w, x + w - inset), min(self.h, y + h - inset)
        n = lit = wrong = 0
        for yy in range(y0, y1):
            row = self.px[(yy * self.w + x0) * 4:(yy * self.w + x1) * 4]
            for i in range(0, len(row), 4):
                b, g, r = row[i], row[i + 1], row[i + 2]
                n += 1
                if abs(r - HIGHLIGHT[0]) <= LIT_TOL and abs(g - HIGHLIGHT[1]) <= LIT_TOL and abs(b - HIGHLIGHT[2]) <= LIT_TOL:
                    lit += 1
                elif g >= WRONG_G and r >= WRONG_G and b >= WRONG_G:
                    wrong += 1
        return n, lit, wrong

    def lit_box(self, x, y, w, h):
        """The bounding box (x, y, w, h) of the Highlight pixels in the rect, or None."""
        x0, y0, x1, y1 = self.w, self.h, -1, -1
        for yy in range(max(0, y), min(self.h, y + h)):
            for xx in range(max(0, x), min(self.w, x + w)):
                r, g, b = self.at(xx, yy)
                if abs(r - HIGHLIGHT[0]) <= LIT_TOL and abs(g - HIGHLIGHT[1]) <= LIT_TOL and abs(b - HIGHLIGHT[2]) <= LIT_TOL:
                    x0, y0, x1, y1 = min(x0, xx), min(y0, yy), max(x1, xx), max(y1, yy)
        return None if x1 < 0 else (x0, y0, x1 - x0 + 1, y1 - y0 + 1)

    def save(self, path, x, y, w, h, zoom=4):
        nd.write_png(path, nd.bgra_to_rgb_rows(self.w, self.h, self.px, (max(0, x), max(0, y), w, h), zoom))


class Run:
    def __init__(self, exe, check, dump):
        self.exe, self.check, self.dump = exe, check, dump
        self.ns = "hcseam-%d" % os.getpid()
        self.lit_seen = {}

    def send(self, cmd, **kw):
        return nd.send(self.ns, cmd, **kw)

    def start(self, files, size=(1280, 720)):
        self.stop()
        nd.start(self.ns, files=files, hidden=True, fresh=True, exe=self.exe, size="%d,%d" % size,
                 high_contrast=True)
        self.send("wait", until="idle", timeout_ms=10000)

    def stop(self):
        try:
            nd.stop(self.ns, kill=True)
        except nd.DriveError:
            pass

    def key(self, chord):
        return self.send("key", chord=chord)

    def settle(self):
        self.send("wait", ms=150)
        self.send("wait", frames=2)

    def hover_all(self, surface, want_lit=(), only=None, skip=(), inset=2):
        """Hover every widget of the layout; a Highlight fill holds no WindowText.

        `want_lit` names widgets that MUST show a Highlight fill when hovered: a
        test that finds no fill anywhere passes for the wrong reason."""
        every = list(nd.layout(self.ns))
        # A container (a segmented control, a stepper) is read through its parts:
        # its own rect also holds the parts that are NOT hovered.
        names = [n for n in every if (only is None or any(n.startswith(p) for p in only))
                 and not any(n.startswith(p) for p in skip)
                 and not any(o.startswith(n + ".seg[") or o.startswith(n + ".minus") or o.startswith(n + ".item[") for o in every)]
        lit_names = []
        for name in names:
            w = nd.layout(self.ns).get(name)
            if w is None:
                continue
            rep = self.send("mouse", op="move", x=w["centre"][0], y=w["centre"][1])
            if not rep.get("ok"):
                continue
            self.settle()
            w = nd.layout(self.ns).get(name)
            if w is None:
                continue
            f = Frame(self.ns)
            n, lit, wrong = f.census(w["x"], w["y"], w["w"], w["h"], inset)
            if n == 0 or lit < n * LIT_SHARE:
                continue
            lit_names.append(name)
            ok = self.check(wrong == 0, "%s: %s hovered, a Highlight fill (%d%% of it) holds no WindowText pixel (%d found)" % (
                surface, name, 100 * lit // n, wrong))
            if not ok and self.dump:
                f.save(os.path.join(self.dump, "%s-%s.png" % (surface, name.replace("[", "_").replace("]", "").replace(".", "_"))),
                       w["x"] - 4, w["y"] - 4, w["w"] + 8, w["h"] + 8)
        for p in want_lit:
            self.check(any(n.startswith(p) for n in lit_names), "%s: a hovered %s shows a Highlight fill at all" % (surface, p))
        # Park the pointer where nothing hovers.
        self.send("mouse", op="move", x=640, y=300)
        return lit_names


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--exe", default=nd.DEFAULT_EXE)
    ap.add_argument("--dump", default=None)
    ap.add_argument("--only", default=None, help="comma-separated surfaces")
    a = ap.parse_args()
    bad, n = [0], [0]

    def check(cond, label):
        n[0] += 1
        if not cond:
            bad[0] += 1
        print("  %-4s %s" % ("ok" if cond else "FAIL", label), flush=True)
        return cond

    if a.dump:
        os.makedirs(a.dump, exist_ok=True)
    only = set(a.only.split(",")) if a.only else None

    def on(s):
        return only is None or s in only

    tmp = tempfile.mkdtemp(prefix="hcseam-")
    txt = os.path.join(tmp, "a.txt")
    md = os.path.join(tmp, "b.md")
    with open(txt, "w", newline="\n") as f:
        f.write("hello world foo\nsecond line foo\nthird ERROR line\n")
    with open(md, "w", newline="\n") as f:
        f.write("# Title\n\ntext **bold**\n\nA second paragraph with `code` in it and more words after.\n\n```\nfenced code\n```\n\n- one\n- two\n")
    csv = os.path.join(tmp, "c.csv")
    with open(csv, "w", newline="\n") as f:
        f.write("name,count,city\nalpha,3,Oslo\nbeta,12,Rome\ngamma,7,Lima\n")
    R = Run(a.exe, check, a.dump)
    print("hcseamtest:")
    try:
        if on("editor"):
            # Selected text: the selection is Highlight, its text HighlightText.
            R.start([txt])
            R.key("ctrl+a")
            R.settle()
            ed = nd.layout(R.ns)["editor"]
            f = Frame(R.ns)
            cnt, lit, wrong = f.census(ed["x"], ed["y"], 200, 72, inset=0)
            check(lit > cnt * 0.2, "editor: Select All paints a Highlight selection (%d of %d px)" % (lit, cnt))
            ok = check(wrong == 0, "editor: the selected text holds no WindowText pixel (%d found)" % wrong)
            if not ok and a.dump:
                f.save(os.path.join(a.dump, "editor-selection.png"), ed["x"], ed["y"], 200, 72)
            # And unselected text is still WindowText (the fix did not recolour everything).
            R.key("left")
            R.settle()
            f = Frame(R.ns)
            cnt, lit, wrong = f.census(ed["x"], ed["y"], 200, 72, inset=0)
            check(lit < 100 and wrong > 0, "editor: with no selection the text is WindowText again (%d px)" % wrong)

        if on("block"):
            # The column (block) selection: Alt+Shift+arrows. Its rects are
            # Highlight; the text inside them is HighlightText, the text beside
            # them stays WindowText.
            R.start([txt])
            if nd.send(R.ns, "state", sections=["doc"])["doc"].get("wrap"):
                R.key("alt+z")
            for chord in ("alt+shift+down", "alt+shift+down") + ("alt+shift+right",) * 9:
                R.key(chord)
            R.settle()
            ed = nd.layout(R.ns)["editor"]
            f = Frame(R.ns)
            box = f.lit_box(ed["x"], ed["y"], 300, 90)
            check(box is not None and box[2] >= 40 and box[3] >= 40, "block: Alt+Shift+arrows paint a Highlight rectangle (%r)" % (box,))
            if box:
                cnt, lit, wrong = f.census(box[0], box[1], box[2], box[3], inset=0)
                ok = check(wrong == 0 and lit < cnt, "block: the text in the rectangle holds no WindowText pixel (%d found; %d of %d px are fill)" % (wrong, lit, cnt))
                if not ok and a.dump:
                    f.save(os.path.join(a.dump, "block.png"), box[0], box[1], box[2], box[3])
                cnt, lit, wrong = f.census(box[0] + box[2] + 2, box[1], 120, box[3], inset=0)
                check(lit == 0 and wrong > 0, "block: the text beside the rectangle is still WindowText (%d px)" % wrong)

        if on("preview"):
            # The preview's selection (Read view): a drag across the page.
            R.start([md])
            for _ in range(3):
                if "md.pane" in nd.layout(R.ns) and "editor" not in nd.layout(R.ns):
                    break
                R.key("ctrl+m")
                R.settle()
            pane = nd.layout(R.ns).get("md.pane")
            check(pane is not None and "editor" not in nd.layout(R.ns), "preview: the Read view is up")
            if pane:
                # The page without its top-right corner: the column control shows
                # there while the pointer is in the pane, and it is not the page.
                pw = pane["w"] - 200
                R.send("mouse", op="drag", x=pane["x"] + 8, y=pane["y"] + 8, to=[pane["x"] + pane["w"] - 8, pane["y"] + min(pane["h"] - 8, 260)], steps=6)
                R.settle()
                f = Frame(R.ns)
                box = f.lit_box(pane["x"], pane["y"], pw, min(pane["h"], 300))
                check(box is not None and box[2] >= 60, "preview: a drag paints a Highlight selection (%r)" % (box,))
                if box:
                    cnt, lit, wrong = f.census(box[0], box[1], box[2], box[3], inset=0)
                    # Count only pixels that sit ON a band: a row of the box with no
                    # Highlight pixel is the gap between two blocks.
                    wrong_on = 0
                    for yy in range(box[1], box[1] + box[3]):
                        row = [f.at(xx, yy) for xx in range(box[0], box[0] + box[2])]
                        lit_row = [abs(r - HIGHLIGHT[0]) <= LIT_TOL and abs(g - HIGHLIGHT[1]) <= LIT_TOL and abs(b - HIGHLIGHT[2]) <= LIT_TOL for r, g, b in row]
                        if True not in lit_row:
                            continue
                        lo, hi = lit_row.index(True), len(lit_row) - 1 - lit_row[::-1].index(True)
                        wrong_on += sum(1 for r, g, b in row[lo:hi + 1] if r >= WRONG_G and g >= WRONG_G and b >= WRONG_G)
                    ok = check(wrong_on == 0 and lit > 200, "preview: the selected text holds no WindowText pixel (%d found; %d px of fill)" % (wrong_on, lit))
                    if not ok and a.dump:
                        f.save(os.path.join(a.dump, "preview.png"), box[0], box[1], box[2], box[3])
                R.send("mouse", op="click", x=pane["x"] + pane["w"] - 30, y=pane["y"] + pane["h"] - 20)
                R.settle()
                f = Frame(R.ns)
                cnt, lit, wrong = f.census(pane["x"], pane["y"], pw, min(pane["h"], 300), inset=0)
                check(lit == 0 and wrong > 0, "preview: with no selection the text is WindowText again (%d px)" % wrong)

        if on("grid"):
            # The table grid: a hovered header is a Highlight fill; its label, its
            # sort arrow and its chevron are HighlightText.
            R.start([csv])
            if not any(n_.startswith("table.header") for n_ in nd.layout(R.ns)):
                R.key("ctrl+t")
                R.settle()
            R.send("mouse", op="click", on="table.header[0]")  # sorted: the arrow is drawn
            R.settle()
            R.hover_all("grid", want_lit=("table.header[0]", "table.header[1]"), only=("table.header",), skip=("table.header[0].chevron", "table.header[1].chevron", "table.header[2].chevron"))

        if on("title"):
            R.start([txt, md])
            R.send("type", text="x")  # tab 0 dirty: its close slot shows the dot, then the x
            R.hover_all("title", want_lit=("tab[", "menubar.", "tabs.plus", "titlebar.search", "caption.close"),
                        only=("tab", "menubar", "titlebar.search", "caption"))

        if on("footer"):
            R.start([txt, md])
            R.send("mouse", op="move", x=640, y=716)
            R.settle()
            R.hover_all("footer", want_lit=("status.cell",), only=("status.",))
            R.key("ctrl+tab")  # the Markdown tab: Write | Split | Read
            R.send("mouse", op="move", x=640, y=716)
            R.settle()
            R.hover_all("footer-md", want_lit=("status.cell",), only=("status.",))

        if on("flyout"):
            R.start([txt])
            R.send("mouse", op="click", on="status.cell[0]")
            R.settle()
            R.hover_all("flyout", want_lit=("palette.",), only=("palette.", "pick.", "flyout."))

        if on("find"):
            R.start([txt])
            R.key("ctrl+h")
            R.send("type", text="foo")
            R.settle()
            R.hover_all("find", want_lit=("find.",), only=("find.",))
            R.key("ctrl+l")  # the filter band
            R.settle()
            R.hover_all("filter", only=("find.", "filter.", "band."))

        if on("menu"):
            R.start([txt])
            R.send("mouse", op="click", on="menubar.edit")
            R.settle()
            # inset 8: a submenu's own 2 px border lies over the right end of its parent row.
            R.hover_all("menu", want_lit=("menu.",), only=("menu.",), inset=8)

        if on("palette"):
            R.start([txt, md])
            R.key("ctrl+p")
            R.settle()
            R.hover_all("palette", want_lit=("palette.",), only=("palette.",))

        if on("sheethover"):
            R.start([txt])
            R.key("ctrl+,")
            R.settle()
            navs = [k for k in nd.layout(R.ns) if k.startswith("settings.nav")]
            # A key, then the pointer moves: the hover shows with no press. A key
            # hides the hover; until Hearth 9c only a PRESS brought it back, so the
            # sheet looked dead after Ctrl+, and one more key.
            R.key("tab")
            w = nd.layout(R.ns)[navs[1]]
            R.send("mouse", op="move", x=w["centre"][0], y=w["centre"][1])
            R.settle()
            cnt, lit, wrong = Frame(R.ns).census(w["x"], w["y"], w["w"], w["h"])
            check(lit > cnt * LIT_SHARE and wrong == 0, "sheet: after a key, the pointer on %s shows the hover with no press (%d of %d px lit)" % (navs[1], lit, cnt))
            R.key("tab")
            R.settle()
            cnt, lit, wrong = Frame(R.ns).census(w["x"], w["y"], w["w"], w["h"])
            check(lit < cnt * LIT_SHARE, "sheet: ...and the next key hides it again while the pointer rests (%d of %d px lit)" % (lit, cnt))

        if on("sheet"):
            R.start([txt])
            R.key("ctrl+,")
            R.settle()
            navs = [k for k in nd.layout(R.ns) if k.startswith("settings.nav")]
            check(len(navs) >= 5, "sheet: the Settings sheet is open (%d nav rows)" % len(navs))
            for k, nav in enumerate(navs):
                if nav not in nd.layout(R.ns):
                    R.key("ctrl+,")
                    R.settle()
                R.send("mouse", op="click", on=nav)
                R.settle()
                # General has segmented controls, Editor a stepper, Advanced buttons.
                want = {0: ("settings.ctl[2].seg[1]",), 2: ("settings.ctl[0]",), 3: ("settings.ctl[0]",)}.get(k, ())
                R.hover_all("sheet-%d" % k, want_lit=("settings.nav[%d]" % ((k + 1) % len(navs)),) + want, only=("settings.",),
                            skip=("settings.row", "settings.sheet", "settings.scrim"))
                # Every select on this group: its box while open, and its list.
                for sel in [n_ for n_, w_ in nd.layout(R.ns).items() if w_.get("effect") == "settings_select"]:
                    R.send("mouse", op="click", on=sel)
                    R.settle()
                    R.hover_all("sheet-%d-list" % k, want_lit=("ctxmenu.item",), only=("ctxmenu.item", sel), inset=8)
                    R.key("esc")
                    R.settle()
                # The Font screen: its list's selected row is a Highlight fill.
                for btn in [n_ for n_, w_ in nd.layout(R.ns).items() if w_.get("label") == "Font_Options"]:
                    R.send("mouse", op="click", on=btn)
                    R.settle()
                    R.hover_all("sheet-font", want_lit=("settings.",), only=("settings.",),
                                skip=("settings.row", "settings.sheet", "settings.scrim"))
                    f = Frame(R.ns)
                    worst = -1
                    for n_, w_ in nd.layout(R.ns).items():
                        if not n_.startswith("settings.ctl") or ".item[" not in n_:
                            continue
                        cnt, lit, wrong = f.census(w_["x"], w_["y"], w_["w"], w_["h"])
                        if lit > cnt * LIT_SHARE:
                            worst = max(worst, wrong)
                    check(worst == 0, "sheet-font: the selected font's row (a Highlight fill) holds no WindowText pixel (%d found; -1 = no such row)" % worst)

        if on("question"):
            R.start([txt])
            R.send("type", text="x")
            R.send("dialog", queue=[{"kind": "confirm_discard", "answer": "hold"}])
            R.send("ask")
            R.settle()
            R.hover_all("question", want_lit=("question.button[0]", "question.button[1]", "question.button[2]"), only=("question.",))
    finally:
        R.stop()
        for f in os.listdir(tmp):
            os.remove(os.path.join(tmp, f))
        os.rmdir(tmp)
    if bad[0]:
        print("hcseamtest: FAIL -- %d failure(s) in %d checks" % (bad[0], n[0]))
        sys.exit(1)
    print("hcseamtest: all ok -- %d checks" % n[0])


if __name__ == "__main__":
    main()
