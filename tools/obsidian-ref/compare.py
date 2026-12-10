"""Compare a Newtpad preview dump against an Obsidian reference dump (HANDOFF 6dr).

    python tools/obsidian-ref/compare.py <ref.json> <npad.json> [--json out.json]

Both files are refresh.mjs's shape: {"head": {...}, "nodes": [flat pre-order list,
each {d, tag, cls, r|lines, css?, font?, text?}]}. The comparison runs in three
passes, and a report lists them in this order because a structural difference
makes every geometry number below it meaningless:

  1. STRUCTURE  -- the sequence of leaf blocks, each keyed (tag, container path),
                   aligned with difflib (LCS); plus, per matched pair, the number of
                   line boxes, the first character of each, and the text.
  2. GEOMETRY   -- text indent, width, the gap to the previous matched block,
                   height, and the list marker's offset from the text.
  3. STYLE      -- resolved font, size, weight, line height, and the COLOUR ROLE
                   (theme-independent: Obsidian's colour mapped to the CSS variable
                   it equals, Newtpad's to the Color_Role it was drawn in).

Every mismatch is a dict with a stable `key` (fixture|kind|block|field) that the
ledger (known-diffs.json) names. Values are not part of the key, so a ledgered
difference that changes size is still the same known difference.
"""
import difflib
import json
import re
import sys

TOL_PX = 1.0          # x, width, gap, marker
TOL_H_PER_LINE = 1.0  # height, per line box
TOL_SIZE = 0.1
TOL_LH = 0.5

IGNORE_CLS = re.compile(r"(^|\s)(mod-header|inline-title|markdown-preview-pusher|mod-footer|collapse-indicator|"
                        r"heading-collapse-indicator|list-collapse-indicator|copy-code-button|frontmatter-container)(\s|$)")
BLOCK_LEAF = {"p", "h1", "h2", "h3", "h4", "h5", "h6", "pre", "table", "hr"}
CONTAINER = {"blockquote", "ul", "ol"}
INLINE = {"strong": "B", "b": "B", "em": "I", "i": "I", "code": "C", "a": "L", "del": "S", "s": "S", "mark": "M",
          "span": "", "sup": "^", "sub": "_", "u": "U", "kbd": "K"}

# Obsidian CSS variable -> the Newtpad roles that count as the same colour role.
ROLE_MAP = {
    "--text-normal": {"Text_Primary"},
    "--text-muted": {"Text_Dim", "Md_Quote"},
    "--text-faint": {"Text_Muted"},
    "--text-accent": {"Accent", "Link"},
    "--link-color": {"Link", "Accent"},
    "--link-external-color": {"Link", "Accent"},
    "--code-normal": {"Md_Code", "Text_Primary"},
    "--list-marker-color": {"Text_Muted"},
    "--checkbox-color": {"Accent"},
}


def load(path):
    """A dump, with the reference's shared style table expanded back onto its nodes.

    refresh.mjs writes each distinct computed style once (head.styles) and gives a
    node its index (`s`), which keeps the checked-in references small."""
    with open(path, encoding="utf-8") as f:
        dump = json.load(f)
    head = dump.get("head", {})
    styles = head.get("styles")
    if styles:
        base = head.get(head["styleBase"], {}) if head.get("styleBase") else {}
        full = [{**base, **st} for st in styles]
        for n in dump.get("nodes", []):
            if "s" in n:
                n["css"] = full[n.pop("s")]
    return dump


def px(v):
    if v is None:
        return None
    m = re.match(r"^\s*(-?[\d.]+)px", str(v))
    return float(m.group(1)) if m else None


class Node:
    __slots__ = ("d", "tag", "cls", "r", "css", "font", "text", "lines", "role", "kids", "parent")

    def __init__(self, raw):
        self.d = raw.get("d", 0)
        self.tag = raw.get("tag", "")
        self.cls = raw.get("cls", "") or ""
        self.r = raw.get("r")
        self.css = raw.get("css") or {}
        self.font = raw.get("font")
        self.text = raw.get("text")
        self.lines = raw.get("lines") or []
        self.role = raw.get("role")
        self.kids = []
        self.parent = None

    def has(self, c):
        return c in self.cls.split()


def build_tree(nodes):
    root = Node({"d": -1, "tag": "#root"})
    stack = [root]
    for raw in nodes:
        n = Node(raw)
        while len(stack) > 1 and stack[-1].d >= n.d:
            stack.pop()
        n.parent = stack[-1]
        stack[-1].kids.append(n)
        stack.append(n)
    return root


class Leaf:
    def __init__(self, tag, path, node):
        self.tag, self.path, self.node = tag, tuple(path), node
        self.runs = []      # [styles, text, css, font, role]
        self.rx = []        # per run: the x of its first line box (None: no box)
        self.lines = []     # [x, y, w, h, first]
        self.marker = None  # [x, y, w, h]
        self.extra = {}

    @property
    def key(self):
        return self.tag + "@" + "/".join(self.path)

    @property
    def text(self):
        return re.sub(r"\s+", " ", "".join(r[1] for r in self.runs)).strip()


def color_roles(rgb, vars_):
    """Every Obsidian variable the colour equals. Several often do (--text-normal and
    --code-normal are both rgb(218,218,218) in the dark theme), so the colour names a
    SET of candidate roles and Newtpad matches if its role is in any of them."""
    if not rgb or not vars_:
        return []
    return sorted(name for name in vars_ if vars_[name] == rgb)


def normalise(dump):
    """The leaf blocks of a dump, in document order."""
    root = build_tree(dump["nodes"])
    leaves = []

    def inline_runs(leaf, n, styles, css, font, role):
        for k in n.kids:
            if IGNORE_CLS.search(" " + k.cls + " "):
                continue
            if k.tag == "#text":
                kcss = k.css or css
                leaf.runs.append(["".join(sorted(styles)), k.text or "", kcss, k.font or font, k.role or role])
                leaf.rx.append(k.lines[0][0] if k.lines else None)
                leaf.lines.extend(k.lines)
            elif k.tag == "br":
                leaf.runs.append(["".join(sorted(styles)), "\n", css, font, role])
                leaf.rx.append(None)
            elif k.tag in ("span",) and k.has("list-bullet"):
                leaf.marker = k.r
            elif k.tag == "input":
                leaf.marker = k.r
            elif k.tag in BLOCK_LEAF or k.tag in CONTAINER or k.tag == "li" or k.tag == "div":
                continue  # nested blocks are their own leaves
            else:
                leaf.extra.setdefault("inline", []).append(k)
                st = set(styles)
                code = INLINE.get(k.tag, "")
                if k.tag == "a" and k.has("tag"):
                    code = "T"
                elif k.tag == "a" and k.has("internal-link"):
                    code = "W"
                if code:
                    st.add(code)
                inline_runs(leaf, k, st, k.css or css, k.font or font, k.role or role)

    def walk(n, path):
        for k in n.kids:
            if k.tag == "#text":
                continue
            if IGNORE_CLS.search(" " + k.cls + " "):
                continue
            tag = k.tag
            if tag in ("thead", "tbody"):
                walk(k, path)
                continue
            if tag == "div" and k.has("callout"):
                leaf = Leaf("div.callout-title", path + ["callout"], k)
                for t in k.kids:
                    if t.has("callout-title"):
                        inline_runs(leaf, t, set(), t.css, t.font, t.role)
                        # Obsidian wraps the title's text in div.callout-title-inner,
                        # which inline_runs skips as a block; its runs ARE the title.
                        for ti in t.kids:
                            if ti.has("callout-title-inner"):
                                inline_runs(leaf, ti, set(), ti.css or t.css, ti.font or t.font, ti.role or t.role)
                leaves.append(leaf)
                for t in k.kids:
                    if t.has("callout-content"):
                        walk(t, path + ["callout"])
                continue
            if tag == "div" and k.has("metadata-container"):
                if k.r and k.r[3] > 0:
                    leaves.append(Leaf("div.metadata-container", path, k))
                continue
            if tag in CONTAINER:
                walk(k, path + [tag])
                continue
            if tag == "li":
                leaf = Leaf("li", path, k)
                if k.has("task-list-item"):
                    leaf.extra["task"] = "checked" if k.has("is-checked") else "open"
                inline_runs(leaf, k, set(), k.css, k.font, k.role)
                # Obsidian's reading view draws a bullet or number as the li's ::marker,
                # which has no element and so no rect; a task's is its <input>. So the
                # marker is compared as a KIND, and its x only where both have a box.
                lst = (k.parent.css or {}).get("list-style-type") if k.parent else None
                if any(t.tag == "input" for t in k.kids):
                    leaf.extra["marker"] = "task"
                elif lst == "none":
                    leaf.extra["marker"] = "none"
                else:
                    leaf.extra["marker"] = {"ul": "bullet", "ol": "number"}.get(k.parent.tag if k.parent else "", "?")
                if leaf.runs or leaf.marker:
                    leaves.append(leaf)
                walk(k, path + ["li"])
                continue
            if tag == "table":
                leaf = Leaf("table", path, k)
                rows = []
                for tr in iter_rows(k):
                    cells = []
                    for c in tr.kids:
                        if c.tag in ("th", "td"):
                            cl = Leaf(c.tag, [], c)
                            inline_runs(cl, c, set(), c.css, c.font, c.role)
                            cells.append((c.tag, cl.text, cl))
                    rows.append(cells)
                leaf.extra["rows"] = rows
                if rows and rows[0]:
                    leaf.runs = rows[0][0][2].runs[:1]
                leaves.append(leaf)
                continue
            if tag in BLOCK_LEAF:
                leaf = Leaf(tag, path, k)
                inline_runs(leaf, k, set(), k.css, k.font, k.role)
                leaves.append(leaf)
                continue
            walk(k, path)  # an unknown wrapper (div, section, ...) is transparent

    def iter_rows(t):
        for k in t.kids:
            if k.tag == "tr":
                yield k
            elif k.tag in ("thead", "tbody"):
                yield from iter_rows(k)

    walk(root, [])
    return leaves


def line_boxes(leaf):
    """Group a leaf's text line rects into visual lines: [x, top, right, bottom, first]."""
    out = []
    for x, y, w, h, ch in sorted(leaf.lines, key=lambda l: (l[1] + l[3] / 2, l[0])):
        cy = y + h / 2
        for l in out:
            if abs((l[1] + l[3]) / 2 - cy) < 3:
                if x < l[0]:
                    l[0], l[4] = x, ch
                l[1], l[2], l[3] = min(l[1], y), max(l[2], x + w), max(l[3], y + h)
                break
        else:
            out.append([x, y, x + w, y + h, ch])
    out.sort(key=lambda l: l[1])
    return out


def merged_runs(leaf):
    """(styles, text) with adjacent same-style runs merged and whitespace normalised."""
    out = []
    for st, t, *_ in leaf.runs:
        if out and out[-1][0] == st:
            out[-1][1] += t
        else:
            out.append([st, t])
    res = []
    for st, t in out:
        t = re.sub(r"[ \t]+", " ", t)
        if t.strip() == "" and st == "":
            continue
        res.append((st, t.strip()))
    return res


def block_id(leaf, seen):
    base = leaf.key + ":" + leaf.text[:24]
    n = seen.get(base, 0)
    seen[base] = n + 1
    return base + ("#%d" % n if n else "")


def first_style(leaf):
    """css, font, role of the leaf's first non-empty run, else the leaf's own."""
    for st, t, css, font, role in leaf.runs:
        if t.strip():
            return st, css or leaf.node.css, font or leaf.node.font, role
    return "", leaf.node.css, leaf.node.font, leaf.node.role


RGB = re.compile(r"rgba?\(\s*([\d.]+)\s*,\s*([\d.]+)\s*,\s*([\d.]+)\s*(?:,\s*([\d.]+)\s*)?\)")
TOL_RGB = 1  # per 8-bit channel: Newtpad's f32 roles round to the nearest step


def parse_rgb(s, page=None):
    """(r, g, b) of a CSS colour; a fully transparent one is the PAGE it shows
    (Obsidian's `transparent` header or zebra is the page colour on screen)."""
    m = RGB.match(str(s or ""))
    if not m:
        return None
    if m.group(4) is not None and float(m.group(4)) == 0:
        return parse_rgb(page) if page else None
    return tuple(round(float(m.group(i))) for i in (1, 2, 3))


def same_rgb(a, b):
    return a is not None and b is not None and all(abs(x - y) <= TOL_RGB for x, y in zip(a, b))


def ancestor(n, tag):
    p = n.parent
    while p is not None:
        if p.tag == tag:
            return p
        p = p.parent
    return None


def decorations(leaf, vars_):
    """The non-text colours a leaf is drawn with, as {name: (r,g,b)} -- each one
    an element's computed colour in the reference and the md_palette() field the
    preview painted it from in a Newtpad dump (6dt). Variables stand in where the
    reference has no element: a ::marker and a checkbox's tick are pseudo-content."""
    page = vars_.get("--background-primary")
    out = {}

    def put(name, css_val):
        c = parse_rgb(css_val, page)
        if c is not None:
            out[name] = c

    n = leaf.node
    css = n.css or {}
    if leaf.tag == "pre":
        put("bg", css.get("background-color"))
    if leaf.tag == "hr":
        put("border", css.get("border-left-color"))
    q = ancestor(n, "blockquote")
    if q is not None and leaf.tag != "div.callout-title" and "callout" not in leaf.path:
        put("quote-bar", (q.css or {}).get("border-left-color"))
    if leaf.tag == "table":
        for r, row in enumerate(leaf.extra.get("rows", [])):
            for tag, _, cl in row:
                cc = cl.node.css or {}
                put("cell-border", cc.get("border-left-color"))
                # The header fill, and the alternate-row fill on the second body
                # row (the first one Obsidian or Newtpad could band).
                if tag == "th":
                    put("head-bg", cc.get("background-color") or "rgba(0, 0, 0, 0)")
                elif r == 2:
                    put("zebra-bg", cc.get("background-color") or "rgba(0, 0, 0, 0)")
    for k in leaf.extra.get("inline", []) if leaf.tag != "pre" else []:
        if k.tag == "code" and "code-bg" not in out:
            put("code-bg", (k.css or {}).get("background-color"))
    if leaf.tag == "li":
        box = next((k for k in n.kids if k.tag == "input"), None)
        if box is not None:
            bc = box.css or {}
            put("box-border", bc.get("border-left-color"))
            put("box-fill", bc.get("background-color") or "rgba(0, 0, 0, 0)")
            if leaf.extra.get("task") == "checked":
                # The tick is a ::after mask in --checkbox-marker-color, which the
                # references' head.vars predate; it is --background-primary in both
                # stock themes (read over CDP from 1.12.7, HANDOFF 6dt).
                put("box-tick", bc.get("--tick") or vars_.get("--checkbox-marker-color") or page)
        elif leaf.extra.get("marker") in ("bullet", "number"):
            mk = next((k for k in n.kids if k.tag == "span" and k.has("list-bullet")), None)
            mc = (mk.css or {}).get("color") if mk is not None and mk.css else None
            put("marker", mc or vars_.get("--list-marker-color"))
    return out


def code_chars(leaf):
    """A code block's characters as [(char, rgb, label, token)], whitespace dropped.

    `label` is the Prism class chain of the token the character is in (outermost
    first, `>`-joined, the `token` class itself dropped: "function",
    "template-string>interpolation>punctuation"), or "plain" for text outside every
    token. `token` numbers the #text node, so a token is one range however many
    characters it has. A Newtpad dump has no classes: every label is "plain".
    The colour is the nearest element's computed colour, as Chromium paints it."""
    out = []
    tok = [0]

    def walk(n, chain, col):
        for k in n.kids:
            if k.tag == "#text":
                c = (k.css or {}).get("color") or col
                tok[0] += 1
                lab = ">".join(chain) or "plain"
                for ch in k.text or "":
                    if not ch.isspace():
                        out.append((ch, c, lab, tok[0]))
                continue
            cls = [c for c in k.cls.split() if c not in ("token", "is-loaded") and not c.startswith("language-")]
            walk(k, chain + ([".".join(cls)] if cls and k.tag == "span" else []), (k.css or {}).get("color") or col)

    walk(leaf.node, [], (leaf.node.css or {}).get("color"))
    return out


def code_token_diffs(o, n, page):
    """Per Prism class: the reference's tokens whose colour Newtpad does not draw.

    Character by character over the non-whitespace text (difflib-aligned if the
    texts differ, which the text rule reports on its own); a token counts once
    however many of its characters differ. Returns {label: [count, [examples],
    {obs rgb}, {npad rgb}]}."""
    oc, nc = code_chars(o), code_chars(n)
    a, b = "".join(x[0] for x in oc), "".join(x[0] for x in nc)
    pairs = []
    if a == b:
        pairs = list(zip(range(len(oc)), range(len(nc))))
    else:
        sm = difflib.SequenceMatcher(a=a, b=b, autojunk=False)
        for blk in sm.get_matching_blocks():
            pairs.extend((blk.a + k, blk.b + k) for k in range(blk.size))
    bad = {}
    seen = set()
    for i, j in pairs:
        ch, ocol, lab, tid = oc[i]
        ncol = nc[j][1]
        orgb, nrgb = parse_rgb(ocol, page), parse_rgb(ncol, page)
        if orgb is None or same_rgb(orgb, nrgb):
            continue
        e = bad.setdefault(lab, [0, [], set(), set()])
        e[2].add("rgb%s" % (orgb,))
        e[3].add("rgb%s" % (nrgb,) if nrgb else str(ncol))
        if tid in seen:
            continue
        seen.add(tid)
        e[0] += 1
        text = "".join(x[0] for x in oc if x[3] == tid)
        if len(e[1]) < 4 and text not in e[1]:
            e[1].append(text[:16])
    return bad


def compare(ref, npd, fixture="?", colours=True, exact=False):
    """`exact`: compare colours as VALUES (rgb within TOL_RGB) rather than roles --
    the mode for a Newtpad dump taken under the Obsidian theme matching the
    reference (6dt), where the preview must draw Obsidian's own colours. It also
    compares the decorations (code and table backgrounds, rules, the quote bar,
    list markers, the checkbox), which a role comparison cannot express."""
    obs = normalise(ref)
    new = normalise(npd)
    vars_ = (ref.get("head") or {}).get("vars") or {}
    out = []
    seen_o, seen_n = {}, {}
    oid = [block_id(l, seen_o) for l in obs]
    nid = [block_id(l, seen_n) for l in new]

    def add(kind, block, field, o, n, mag=0.0):
        out.append({"key": "|".join([fixture, kind, block, field]), "fixture": fixture, "kind": kind,
                    "block": block, "field": field, "obs": o, "npad": n, "mag": round(mag, 1)})

    sm = difflib.SequenceMatcher(a=[l.key for l in obs], b=[l.key for l in new], autojunk=False)
    pairs = []
    for op, i1, i2, j1, j2 in sm.get_opcodes():
        if op == "equal":
            pairs.extend(zip(range(i1, i2), range(j1, j2)))
            continue
        o_desc = ",".join(obs[i].key for i in range(i1, i2)) or "-"
        n_desc = ",".join(new[j].key for j in range(j1, j2)) or "-"
        anchor = oid[i1] if i1 < i2 else (nid[j1] if j1 < j2 else "?")
        add("structure", anchor, op, o_desc, n_desc, 1000)
        # A replace of equal length still lets the texts be compared pairwise.
    # --- per matched pair ---
    prev = None
    for i, j in pairs:
        o, n = obs[i], new[j]
        bid = oid[i]
        ol, nl = line_boxes(o), line_boxes(n)
        if o.tag not in ("table", "hr", "div.metadata-container"):
            if len(ol) != len(nl):
                add("lines", bid, "count", len(ol), len(nl), 500)
            else:
                ofc = "".join(l[4] or "" for l in ol)
                nfc = "".join(l[4] or "" for l in nl)
                if o.tag == "pre" and len(ofc) == len(nfc):
                    # A tab-indented code line's first box is the tab in Chromium
                    # and the first glyph in Newtpad (which draws no box for it):
                    # compare the lines that start with a visible character.
                    keep = [k for k, ch in enumerate(ofc) if not ch.isspace()]
                    ofc, nfc = "".join(ofc[k] for k in keep), "".join(nfc[k] for k in keep)
                if ofc != nfc:
                    add("lines", bid, "first-chars", ofc, nfc, 400)
            ot, nt = o.text, n.text
            if o.tag == "pre":
                # Code's line breaks are #text "\n" nodes in Obsidian and line boxes
                # in Newtpad, so "a\nb" and "a"+"b" must agree: compare code text
                # without its whitespace (the line rules above still see the lines).
                ot, nt = re.sub(r"\s+", "", ot), re.sub(r"\s+", "", nt)
            if ot != nt:
                add("text", bid, "text", ot[:60], nt[:60], 300)
            else:
                orr, nrr = merged_runs(o), merged_runs(n)
                if [r[0] for r in orr] != [r[0] for r in nrr]:
                    add("inline", bid, "runs", " ".join("%s:%s" % (s or "-", t[:12]) for s, t in orr)[:120],
                        " ".join("%s:%s" % (s or "-", t[:12]) for s, t in nrr)[:120], 200)
            if o.extra.get("task") != n.extra.get("task"):
                add("structure", bid, "task", o.extra.get("task"), n.extra.get("task"), 1000)
        if o.tag == "table":
            orows = [[c[0] for c in r] for r in o.extra.get("rows", [])]
            nrows = [[c[0] for c in r] for r in n.extra.get("rows", [])]
            if orows != nrows:
                add("structure", bid, "table-cells", str(orows)[:80], str(nrows)[:80], 1000)
        # --- geometry ---
        orr_, nrr_ = o.node.r, n.node.r
        if ol and nl:
            dx = nl[0][0] - ol[0][0]
            if abs(dx) > TOL_PX:
                add("geometry", bid, "text-x", ol[0][0], nl[0][0], abs(dx))
        elif orr_ and nrr_ and abs(nrr_[0] - orr_[0]) > TOL_PX:
            add("geometry", bid, "x", orr_[0], nrr_[0], abs(nrr_[0] - orr_[0]))
        if orr_ and nrr_ and o.tag not in ("li",) and abs(nrr_[2] - orr_[2]) > TOL_PX:
            add("geometry", bid, "width", orr_[2], nrr_[2], abs(nrr_[2] - orr_[2]))
        if orr_ and nrr_:
            tol = TOL_H_PER_LINE * max(1, len(ol))
            if abs(nrr_[3] - orr_[3]) > tol:
                add("geometry", bid, "height", orr_[3], nrr_[3], abs(nrr_[3] - orr_[3]))
        if prev is not None and orr_ and nrr_:
            pi, pj = prev
            po, pn = obs[pi].node.r, new[pj].node.r
            if po and pn and pi == i - 1 and pj == j - 1:
                og = round(orr_[1] - (po[1] + po[3]), 1)
                ng = round(nrr_[1] - (pn[1] + pn[3]), 1)
                if abs(og - ng) > TOL_PX:
                    add("geometry", bid, "gap-above", og, ng, abs(og - ng))
        if len(ol) >= 2 and len(nl) >= 2:
            op_, np_ = ol[1][1] - ol[0][1], nl[1][1] - nl[0][1]
            if abs(op_ - np_) > TOL_PX:
                add("geometry", bid, "line-pitch", round(op_, 1), round(np_, 1), abs(op_ - np_))
        if o.tag == "li" and o.extra.get("marker") != n.extra.get("marker"):
            add("structure", bid, "marker", o.extra.get("marker"), n.extra.get("marker"), 900)
        if o.marker and n.marker and ol and nl:
            om, nm = o.marker[0] - ol[0][0], n.marker[0] - nl[0][0]
            if abs(om - nm) > TOL_PX:
                add("geometry", bid, "marker-dx", round(om, 1), round(nm, 1), abs(om - nm))
        # Inline run positions (batch 4): where each run of a line STARTS. This is
        # what an inline box's padding moves -- an inline code span's 0.3 em each
        # side, the external-link icon's 0.9 em after a link -- and no other rule
        # sees it: the leaf's own x and the line count stay the same. Only where both
        # sides cut the text into the same runs; +-(1px + 0.5%) (spec 2.3).
        if o.tag not in ("pre", "table"):
            ox = [(r[0], x) for r, x in zip(o.runs, o.rx) if r[1].strip() and x is not None]
            nx = [(r[0], x) for r, x in zip(n.runs, n.rx) if r[1].strip() and x is not None]
            if len(ox) == len(nx) and [s for s, _ in ox] == [s for s, _ in nx]:
                for k, ((_, a), (_, b)) in enumerate(zip(ox, nx)):
                    if k and abs(a - b) > TOL_PX + 0.005 * abs(a):
                        add("geometry", bid, "run%d-x" % k, a, b, abs(a - b))
                        break  # the first run that moved; every later one moves with it
        prev = (i, j)
        # --- style ---
        ost, ocss, ofont, _ = first_style(o)
        nst, ncss, nfont, nrole = first_style(n)
        if colours and exact:
            # Decorations first: hr and table leaves have no text style to compare.
            page = vars_.get("--background-primary")
            od, nd = decorations(o, vars_), decorations(n, vars_)
            for name in sorted(od):
                if name not in nd:
                    add("style", bid, name, "rgb%s" % (od[name],), "none", 30)
                elif not same_rgb(od[name], nd[name]):
                    add("style", bid, name, "rgb%s" % (od[name],), "rgb%s" % (nd[name],), 30)
            for name in sorted(set(nd) - set(od)):
                # A decoration Newtpad paints that the reference does not have, unless
                # it is painted in the page colour (an invisible fill).
                if not same_rgb(nd[name], parse_rgb(page)):
                    add("style", bid, name, "none", "rgb%s" % (nd[name],), 30)
        if o.tag in ("hr", "table", "div.metadata-container"):
            continue
        if ofont and nfont and ofont != nfont:
            add("style", bid, "font", ofont, nfont, 50)
        osz, nsz = px(ocss.get("font-size")), px(ncss.get("font-size"))
        if osz is not None and nsz is not None and abs(osz - nsz) > TOL_SIZE:
            add("style", bid, "font-size", osz, nsz, abs(osz - nsz))
        ow, nw = ocss.get("font-weight"), ncss.get("font-weight")
        if ow and nw and str(ow) != str(nw):
            add("style", bid, "font-weight", ow, nw, 40)
        olh, nlh = px(ocss.get("line-height")), px(ncss.get("line-height"))
        if olh is not None and nlh is not None and abs(olh - nlh) > TOL_LH:
            add("style", bid, "line-height", olh, nlh, abs(olh - nlh))
        if colours and exact and o.tag == "pre":
            # A code block's colours are its TOKENS (6du): every Prism class's
            # ranges, character by character, instead of the first run and the
            # run-count-gated inline check below, which saw one token at most.
            page = vars_.get("--background-primary")
            for lab, (cnt, ex, ocs, ncs) in sorted(code_token_diffs(o, n, page).items()):
                add("token", bid, lab, "%d: %s %s" % (cnt, " ".join(repr(x) for x in ex), "/".join(sorted(ocs))),
                    "/".join(sorted(ncs)), 10 + cnt)
        elif colours and exact:
            page = vars_.get("--background-primary")
            oc, nc = parse_rgb(ocss.get("color"), page), parse_rgb(ncss.get("color"), page)
            if oc is not None and not same_rgb(oc, nc):
                add("style", bid, "color", "rgb%s" % (oc,), "rgb%s" % (nc,) if nc else ncss.get("color"), 30)
            # Inline runs: each text run's colour, where the run structure matches.
            orr3 = [r for r in o.runs if r[1].strip()]
            nrr3 = [r for r in n.runs if r[1].strip()]
            if len(orr3) == len(nrr3):
                for k, (a, b) in enumerate(zip(orr3, nrr3)):
                    if k == 0 or a[0] != b[0]:
                        continue
                    ac = parse_rgb((a[2] or {}).get("color"), page)
                    bc = parse_rgb((b[2] or {}).get("color"), page)
                    if ac is not None and bc is not None and not same_rgb(ac, bc):
                        add("style", bid, "run%d-color" % k, "rgb%s" % (ac,), "rgb%s" % (bc,), 20)
        elif colours:
            cands = [r for r in color_roles(ocss.get("color"), vars_) if r in ROLE_MAP]
            nroles = set(nrole.split("|")) if nrole else set()
            if cands and nroles and not any(nroles & ROLE_MAP[r] for r in cands):
                add("style", bid, "color-role", "|".join(cands), nrole, 30)
            elif cands and not nroles:
                # Both sides Obsidian-shaped (the selftest): compare variable sets.
                ncands = [r for r in color_roles(ncss.get("color"), vars_) if r in ROLE_MAP]
                if not set(cands) & set(ncands):
                    add("style", bid, "color-role", "|".join(cands), "|".join(ncands) or ncss.get("color"), 30)
        # Inline runs styled differently but textually equal: face per run.
        orr2 = [r for r in o.runs if r[1].strip()]
        nrr2 = [r for r in n.runs if r[1].strip()]
        if len(orr2) == len(nrr2):
            for k, (a, b) in enumerate(zip(orr2, nrr2)):
                if a[0] != b[0] or k == 0:
                    continue
                af, bf = a[3], b[3]
                if af and bf and af != bf:
                    add("style", bid, "run%d-font" % k, af, bf, 20)
                asz, bsz = px((a[2] or {}).get("font-size")), px((b[2] or {}).get("font-size"))
                if asz is not None and bsz is not None and abs(asz - bsz) > TOL_SIZE:
                    add("style", bid, "run%d-size" % k, asz, bsz, abs(asz - bsz))
    order = {"structure": 0, "lines": 1, "text": 2, "inline": 3, "geometry": 4, "style": 5, "token": 6}
    out.sort(key=lambda m: (order[m["kind"]], -m["mag"], m["key"]))
    return out


def report(diffs):
    lines = []
    for kind in ("structure", "lines", "text", "inline", "geometry", "style", "token"):
        ds = [d for d in diffs if d["kind"] == kind]
        if not ds:
            continue
        lines.append(kind.upper())
        for d in ds:
            lines.append("  %-40s %-14s obs=%s  npad=%s" % (d["block"][:40], d["field"], d["obs"], d["npad"]))
    return "\n".join(lines) if lines else "no differences"


def selftest(ref_path):
    """Sabotage every rule: compare a reference with itself (must be clean), then
    with copies each broken in ONE way, and require exactly the rule meant to catch
    that break to fire. A comparer that has never failed proves nothing."""
    import copy
    base = load(ref_path)
    bad = 0

    def check(label, mutate, kind, field, exact=False):
        nonlocal bad
        d = copy.deepcopy(base)
        if mutate:
            mutate(d)
        ds = compare(base, d, "selftest", exact=exact)
        hit = [x for x in ds if x["kind"] == kind and (field is None or x["field"] == field)]
        ok = bool(hit) if mutate else not ds
        print("  %-4s %s -> %s" % ("ok" if ok else "FAIL", label,
                                   "; ".join("%s/%s" % (x["kind"], x["field"]) for x in ds[:4]) or "no differences"))
        if not ok:
            bad += 1

    nodes = lambda d: d["nodes"]
    def first(d, tag):
        return next(i for i, n in enumerate(nodes(d)) if n["tag"] == tag)

    def subtree_end(d, i):
        j = i + 1
        while j < len(nodes(d)) and nodes(d)[j]["d"] > nodes(d)[i]["d"]:
            j += 1
        return j

    def shift_text(d, tag, dx):
        i = first(d, tag)
        for n in nodes(d)[i:subtree_end(d, i)]:
            for ln in n.get("lines") or []:
                ln[0] += dx
            if n.get("r") and n is nodes(d)[i]:
                n["r"][0] += dx

    def drop(d, tag):
        i = first(d, tag)
        del nodes(d)[i:subtree_end(d, i)]

    def recolour(d, tag):
        v = d["head"]["vars"]
        other = next(c for k, c in v.items() if k in ROLE_MAP and c != v.get("--text-normal"))
        i = first(d, tag)
        for n in nodes(d)[i:subtree_end(d, i)]:
            if n.get("css"):
                n["css"] = dict(n["css"], color=other)

    def resize(d, tag):
        i = first(d, tag)
        for n in nodes(d)[i:subtree_end(d, i)]:
            if n.get("css"):
                n["css"] = dict(n["css"], **{"font-size": "17px"})

    def retext(d, tag):
        i = first(d, tag)
        t = next(n for n in nodes(d)[i:subtree_end(d, i)] if n["tag"] == "#text")
        t["text"] = t["text"] + " extra"

    def regap(d, tag):
        i = first(d, tag)
        for n in nodes(d)[i:]:
            if n.get("r"):
                n["r"][1] += 3
            for ln in n.get("lines") or []:
                ln[1] += 3

    def unbreak(d, tag):
        # The first `tag` whose text sits on two or more visual lines, flattened to one.
        for i, n in enumerate(nodes(d)):
            if n["tag"] != tag:
                continue
            ls = [ln for k in nodes(d)[i:subtree_end(d, i)] for ln in (k.get("lines") or [])]
            if len({round(ln[1]) for ln in ls}) >= 2:
                for ln in ls:
                    ln[1] = ls[0][1]
                return
        raise RuntimeError("no two-line %s to merge" % tag)

    def untask(d, tag):
        i = next(i for i, n in enumerate(nodes(d)) if n["tag"] == "li" and "is-checked" in (n.get("cls") or ""))
        nodes(d)[i]["cls"] = nodes(d)[i]["cls"].replace("is-checked", "")

    print("compare.py selftest on %s" % ref_path)
    check("identical", None, None, None)
    check("p text indent +2px", lambda d: shift_text(d, "p", 2), "geometry", "text-x")
    def shift_run(d, dx):
        # The second text run of the first block that has two, moved right with all
        # its line boxes: an inline box's padding the other side did not lay out.
        for i, n in enumerate(nodes(d)):
            if n["tag"] not in ("p", "li", "h1", "h2", "h3"):
                continue
            ts = [k for k in nodes(d)[i + 1:subtree_end(d, i)] if k["tag"] == "#text" and (k.get("text") or "").strip()]
            if len(ts) >= 2:
                for k in ts[1:]:
                    for ln in k.get("lines") or []:
                        ln[0] += dx
                return
        raise RuntimeError("no block with two text runs")
    check("a p's second run +3px", lambda d: shift_run(d, 3), "geometry", "run1-x")
    check("drop the first table", lambda d: drop(d, "table"), "structure", None)
    check("swap the first p's colour", lambda d: recolour(d, "p"), "style", "color-role")
    check("h2 font-size 17px", lambda d: resize(d, "h2"), "style", "font-size")
    check("p text +' extra'", lambda d: retext(d, "p"), "text", "text")
    check("everything from the first pre down 3px", lambda d: regap(d, "pre"), "geometry", "gap-above")
    check("first two-line p made one line", lambda d: unbreak(d, "p"), "lines", "count")
    check("a done task un-checked", lambda d: untask(d, "li"), "structure", "task")

    # Exact colours (6dt): one channel off by 2 on one element's property.
    def nudge(d, tag, prop):
        i = first(d, tag)
        n = nodes(d)[i]
        c = parse_rgb(n["css"][prop])
        n["css"] = dict(n["css"], **{prop: "rgb(%d, %d, %d)" % (c[0], c[1], min(255, c[2] + 2) if c[2] < 254 else c[2] - 2)})
        for k in nodes(d)[i + 1:subtree_end(d, i)]:
            if k["tag"] == "#text" and prop == "color" and k.get("css"):
                k["css"] = dict(k["css"], color=n["css"]["color"])
    check("exact: identical", None, None, None, exact=True)
    check("exact: the first p's text colour +2 blue", lambda d: nudge(d, "p", "color"), "style", "color", exact=True)
    check("exact: the first pre's background +2 blue", lambda d: nudge(d, "pre", "background-color"), "style", "bg", exact=True)
    check("exact: the first blockquote's bar +2 blue", lambda d: nudge(d, "blockquote", "border-left-color"), "style",
          "quote-bar", exact=True)

    # Code tokens (6du): recolour ONE token inside the first pre -- the first
    # keyword span -- and require the token rule to name its Prism class.
    def retoken(d, tag):
        i = first(d, "pre")
        for k in nodes(d)[i:subtree_end(d, i)]:
            if k["tag"] == "span" and "keyword" in (k.get("cls") or "").split() and k.get("css"):
                c = parse_rgb(k["css"]["color"])
                k["css"] = dict(k["css"], color="rgb(%d, %d, %d)" % (c[0], max(0, c[1] - 9), c[2]))
                return
        raise RuntimeError("no keyword token in the first pre")
    check("exact: one keyword token in the first pre recoloured", lambda d: retoken(d, "pre"), "token", "keyword",
          exact=True)
    return bad


if __name__ == "__main__":
    args = sys.argv[1:]
    if args[:1] == ["--selftest"]:
        sys.exit(1 if selftest(args[1]) else 0)
    jout = None
    if "--json" in args:
        k = args.index("--json")
        jout = args[k + 1]
        del args[k:k + 2]
    if len(args) != 2:
        print(__doc__)
        sys.exit(2)
    ds = compare(load(args[0]), load(args[1]))
    print(report(ds))
    if jout:
        with open(jout, "w", encoding="utf-8") as f:
            json.dump(ds, f, indent=1)
    sys.exit(1 if ds else 0)
