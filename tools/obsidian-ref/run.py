"""The preview parity suite: Newtpad against the checked-in Obsidian references.

    python tools/obsidian-ref/run.py [--only a,b] [--config dark-r700,light-r700] [--out DIR]
                                     [--write-ledger] [--dump-only] [--from-dumps DIR]

For every config (both by default) and every reference in
tools/obsidian-ref/ref/<config>/*.json: start a HIDDEN driven Newtpad (tools/drive,
namespace NEWTPAD_OBSREF_NS) on the fixture at the reference's viewport width, under
the config's Obsidian theme (THEMES), switch it to Preview with the readable column,
ask the `preview` command for its box tree (the real md_pass placement), compare
(compare.py, colours as exact values), and check the result against the ledger,
known-diffs.json:

  - a difference not in the ledger                 -> FAIL (new)
  - a ledger row that no longer reproduces         -> FAIL (fixed: delete the row)
  - otherwise                                       -> ok

So the ledger can only shrink honestly. No Obsidian is needed: the references are
checked in. `--write-ledger` rewrites known-diffs.json from this run, KEEPING the
class/task/note of rows that still match and marking new rows class "?" for a
human to classify. Exit code: 0 clean, 1 on any FAIL.
"""
import argparse
import json
import os
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, os.path.join(ROOT, "tools", "drive"))
sys.path.insert(0, HERE)
import compare  # noqa: E402

# The driver namespace. Two worktrees running the suite at once must not share
# one: they would answer each other's pipe with the other branch's build.
NS = os.environ.get("NEWTPAD_OBSREF_NS", "obsref")
LEDGER = os.path.join(HERE, "known-diffs.json")
WIN_H = 2400  # a hidden window may exceed the monitor; the longest fixture needs ~1.4k px


def write_dump(path, dump):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write('{"head":' + json.dumps(dump["head"], sort_keys=True) + ",\n\"nodes\":[\n")
        f.write(",\n".join(json.dumps(n, sort_keys=True, ensure_ascii=False) for n in dump["nodes"]))
        f.write("\n]}\n")


# The Obsidian theme each reference config is compared under (6dt). Structure,
# geometry and typography are theme-independent; colours are compared as VALUES,
# so they must be drawn by the theme that carries Obsidian's palette.
THEMES = {"dark-r700": "Obsidian Dark", "light-r700": "Obsidian Light"}
CONFIGS = ["dark-r700", "light-r700"]


def newtpad_dump(fixture_path, width, column_cell, theme):
    # A stopped instance can still hold its scratch session directory for a moment,
    # and wiping it then fails: WinError 32 on the next start. Retry that, only.
    for attempt in range(4):
        try:
            return newtpad_dump_once(fixture_path, width, column_cell, theme)
        except OSError as e:
            if getattr(e, "winerror", None) != 32 or attempt == 3:
                raise
            time.sleep(0.5 * (attempt + 1))


def newtpad_dump_once(fixture_path, width, column_cell, theme):
    import shutil
    import newtpad_drive as nd
    try:
        nd.stop(NS, kill=True)
    except Exception:
        pass
    # A fresh session holding only the theme: settings.txt is read at startup, so
    # the instance draws its first frame in the theme rather than switching to it.
    session = os.path.join(nd._inst_dir(NS), "session")
    if os.path.isdir(session):
        shutil.rmtree(session)
    os.makedirs(session)
    with open(os.path.join(session, "settings.txt"), "w", encoding="utf-8", newline="\n") as f:
        f.write("newtpad-settings 1\ntheme_name %s\n" % theme)
    # The driver copies only the fixture into its scratch `files` dir; the images
    # the image fixtures embed must sit beside that copy, as they do in the vault.
    # Copied BEFORE the start, so the first layout already finds them.
    files = os.path.join(nd._inst_dir(NS), "files")
    os.makedirs(files, exist_ok=True)
    fixdir = os.path.dirname(fixture_path)
    for f in os.listdir(fixdir):
        if f.lower().endswith((".png", ".jpg", ".jpeg", ".gif", ".bmp", ".webp")):
            shutil.copy2(os.path.join(fixdir, f), os.path.join(files, f))
    nd.start(NS, [fixture_path], hidden=True, size="%d,%d" % (width, WIN_H), session=session, idle_exit=120)
    try:
        r = nd.send(NS, "key", chord="ctrl+m")
        if not r.get("ok"):
            raise RuntimeError("ctrl+m: %s" % r)
        if column_cell is not None:
            r = nd.send(NS, "mouse", op="click", on="md.column[%d]" % column_cell)
            if not r.get("ok"):
                raise RuntimeError("column click: %s" % r)
        nd.send(NS, "wait", frames=2)
        r = nd.send(NS, "preview")
        # Images decode on a worker: re-ask until none is in flight (and one frame
        # more, so the relayout the landing triggered is what is dumped).
        for _ in range(50):
            if not r.get("ok") or not r.get("head", {}).get("images_pending"):
                break
            nd.send(NS, "wait", frames=2)
            r = nd.send(NS, "preview")
        if r.get("ok") and r.get("head", {}).get("images_pending") is False:
            nd.send(NS, "wait", frames=2)
            r = nd.send(NS, "preview")
        if not r.get("ok"):
            raise RuntimeError("preview: %s" % r.get("error"))
        return {"head": r["head"], "nodes": r["nodes"]}
    finally:
        try:
            nd.stop(NS)
        except Exception:
            nd.stop(NS, kill=True)


def construct(block):
    """The markdown construct a ledger row is about, from its block id."""
    tag, _, rest = block.partition("@")
    path = rest.split(":")[0]
    if "callout" in tag or "callout" in path:
        return "callout"
    if "blockquote" in path and tag != "li":
        return "quote"
    if tag in ("h1", "h2", "h3", "h4", "h5", "h6"):
        return "heading"
    if tag == "li" or "/li" in path or path.startswith("ul") or path.startswith("ol"):
        return "list"
    return {"pre": "code block", "table": "table", "hr": "rule", "p": "paragraph"}.get(tag, tag or "?")


def summary():
    rows = json.load(open(LEDGER, encoding="utf-8"))
    for title, keyf in (("config", lambda r: r["config"]), ("kind", lambda r: r["kind"]),
                        ("construct", lambda r: construct(r["block"])),
                        ("class", lambda r: r["class"]), ("task", lambda r: r["task"])):
        c = {}
        for r in rows:
            c[keyf(r)] = c.get(keyf(r), 0) + 1
        print("%-9s %s" % (title, "  ".join("%s=%d" % kv for kv in sorted(c.items(), key=lambda kv: -kv[1]))))
    print("total     %d rows" % len(rows))
    return 0


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--only", default="")
    ap.add_argument("--config", default=",".join(CONFIGS), help="comma list; each runs under THEMES[config]")
    ap.add_argument("--out", default=os.path.join(os.environ.get("TEMP", "."), "newtpad-" + NS))
    ap.add_argument("--write-ledger", action="store_true")
    ap.add_argument("--from-dumps", default="", help="compare saved Newtpad dumps in DIR instead of driving")
    ap.add_argument("--dump-only", action="store_true")
    ap.add_argument("--summary", action="store_true", help="print the ledger's counts and exit")
    ap.add_argument("--tokens", action="store_true", help="also print the code-token mismatches per fixture and class")
    a = ap.parse_args(argv)
    if a.summary:
        return summary()
    rc = 0
    for cfg in a.config.split(","):
        # The comparer's own sabotage suite first: a comparer that cannot fail would
        # pass every fixture below.
        if compare.selftest(os.path.join(HERE, "ref", cfg, "structure.json")):
            print("FAIL compare.py selftest (%s)" % cfg)
            return 1
        rc |= run_config(a, cfg)
    return rc


def run_config(a, config):
    theme = THEMES[config]
    refdir = os.path.join(HERE, "ref", config)
    fixdir = os.path.join(HERE, "fixtures")
    names = sorted(f[:-5] for f in os.listdir(refdir) if f.endswith(".json"))
    if a.only:
        want = set(a.only.split(","))
        names = [n for n in names if n in want]
    os.makedirs(a.out, exist_ok=True)
    ledger = json.load(open(LEDGER, encoding="utf-8")) if os.path.isfile(LEDGER) else []
    lkeys = {(r["config"], r["key"]): r for r in ledger}

    all_diffs = []
    errors = []
    for name in names:
        ref = compare.load(os.path.join(refdir, name + ".json"))
        dpath = os.path.join(a.from_dumps or a.out, "npad", config, name + ".json")
        if a.from_dumps:
            npd = compare.load(dpath)
        else:
            width = ref["head"]["viewport"][0]
            column = 2 if config.endswith("r700") else 0
            try:
                npd = newtpad_dump(os.path.join(fixdir, name + ".md"), width, column, theme)
            except Exception as e:  # noqa: BLE001
                errors.append("%s: %s" % (name, e))
                print("ERROR %s: %s" % (name, e))
                continue
            write_dump(dpath, npd)
        # Proof the theme was really in effect: a dump drawn under any other theme
        # would compare every colour against the wrong palette (and a light config
        # silently run in Dark is how "light is exercised" stops being true).
        page = compare.parse_rgb(npd["head"].get("page"))
        want = compare.parse_rgb(ref["head"]["vars"].get("--background-primary"))
        if not compare.same_rgb(page, want):
            errors.append("%s: page %s is not %s's --background-primary %s -- is %r applied?"
                          % (name, npd["head"].get("page"), config, want, theme))
            print("ERROR " + errors[-1])
            continue
        if a.dump_only:
            continue
        ds = compare.compare(ref, npd, fixture=name, exact=True)
        for d in ds:
            d["config"] = config
        all_diffs.extend(ds)
        with open(os.path.join(a.out, "%s.%s.txt" % (config, name)), "w", encoding="utf-8") as f:
            f.write(compare.report(ds) + "\n")

    if a.dump_only:
        return 1 if errors else 0
    ran = set(names)
    seen = {(d["config"], d["key"]) for d in all_diffs}
    new = [d for d in all_diffs if (d["config"], d["key"]) not in lkeys]
    gone = [r for k, r in lkeys.items() if k[0] == config and r["fixture"] in ran and k not in seen]

    if a.write_ledger:
        keep = [r for k, r in lkeys.items() if not (k[0] == config and r["fixture"] in ran)]
        # A difference new to this config but already classified under another (the
        # light config repeats the dark one's theme-independent rows) keeps that
        # classification rather than coming in as "?".
        by_key = {}
        for (c, k), r in lkeys.items():
            by_key.setdefault(k, r)
        rows = []
        for d in all_diffs:
            old = lkeys.get((d["config"], d["key"])) or by_key.get(d["key"])
            rows.append({"config": d["config"], "key": d["key"], "fixture": d["fixture"], "kind": d["kind"],
                         "block": d["block"], "field": d["field"],
                         "class": old["class"] if old else "?", "task": old["task"] if old else "?",
                         "note": old["note"] if old else "",
                         "obs": str(d["obs"])[:100], "npad": str(d["npad"])[:100]})
        rows = keep + rows
        rows.sort(key=lambda r: (r["config"], r["fixture"], r["kind"], r["key"]))
        with open(LEDGER, "w", encoding="utf-8", newline="\n") as f:
            f.write("[\n" + ",\n".join(json.dumps(r, sort_keys=True, ensure_ascii=False) for r in rows) + "\n]\n")
        print("ledger: %d rows written (%d new, %d dropped as fixed)" % (len(rows), len(new), len(gone)))
        new, gone = [], []

    by_kind = {}
    for d in all_diffs:
        by_kind[d["kind"]] = by_kind.get(d["kind"], 0) + 1
    print("parity %s (%s): %d fixtures, %d differences %s, %d new, %d fixed-but-ledgered, %d errors"
          % (config, theme, len(names), len(all_diffs), json.dumps(by_kind, sort_keys=True), len(new), len(gone),
             len(errors)))
    if a.tokens:
        # Per fixture: the reference's code tokens Newtpad colours differently,
        # grouped by Prism class (6du). A token is one range however long.
        per = {}
        for d in all_diffs:
            if d["kind"] != "token":
                continue
            cnt = int(str(d["obs"]).split(":", 1)[0])
            f = per.setdefault(d["fixture"], {})
            f[d["field"]] = f.get(d["field"], 0) + cnt
        print("tokens %s: %d mismatched ranges" % (config, sum(sum(v.values()) for v in per.values())))
        for fx in sorted(per):
            cl = sorted(per[fx].items(), key=lambda kv: -kv[1])
            print("  %-18s %4d  %s" % (fx, sum(per[fx].values()), "  ".join("%s=%d" % kv for kv in cl)))
    for d in new:
        print("FAIL new: %s %s  obs=%s npad=%s" % (config, d["key"], d["obs"], d["npad"]))
    for r in gone:
        print("FAIL fixed, remove from ledger: %s %s" % (config, r["key"]))
    for e in errors:
        print("FAIL error: %s" % e)
    return 1 if (new or gone or errors) else 0


if __name__ == "__main__":
    sys.exit(main())

