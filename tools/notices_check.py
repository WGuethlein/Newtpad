"""Are the notices of everything that is linked into the exe in THIRD-PARTY-NOTICES.txt?

    python tools/notices_check.py [pdb] [--odin <root>]        default: build\\newtpad.pdb

Run it on a RELEASE build (build.bat release): the PDB then names exactly the source
files whose code is in the shipped exe. For each of those files that belongs to the
compiler's installation, every copyright line in it must name a holder that the notices
name too. A line inside a procedure counts only when that procedure is in the PDB: Odin's
math.odin, for example, holds Sun's arc functions, which Newtpad does not use. A new
compiler, or new code that uses another part of its library, fails here instead of
shipping without a notice that has to be there.

It reads files and prints; it changes nothing. Exit code 1 when a holder is missing.
"""
import os, re, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


# Files of the compiler that hold somebody's work and do not say whose. Found by
# reading; a file goes in here when its origin is known.
SILENT = {
    os.path.join("core", "slice", "sort_private.odin"): "Lynn Ochs",  # musl's qsort.c, translated
}


def linked_files(data, odin):
    root = os.path.normcase(os.path.normpath(odin)) + os.sep
    out = set()
    for m in re.findall(rb"[A-Za-z]:[\\/][^\0]{3,200}?\.odin", data):
        p = os.path.normcase(os.path.normpath(m.decode("utf-8", "replace")))
        if p.startswith(root) and os.path.isfile(p):
            out.add(p)
    return sorted(out)


def holders(path, data):
    """The names after "Copyright <years>" in a source file, for the code that is linked."""
    text = open(path, encoding="utf-8", errors="replace").read()
    names = set()
    inside = None  # the procedure this line stands in
    for line in text.split("\n"):
        start = re.match(r"(\w+)\s*::\s*(?:#force_\w+\s+)?proc\b", line)
        if start:
            inside = start.group(1)
        elif line.startswith("}"):
            inside = None
        if inside and data and inside.encode() + b"\0" not in data:
            continue
        m = re.search(r"copyright\s*(?:\(c\)|\u00a9)?\s*\d{4}(?:\s*[-,]\s*\d{4})*,?\s+(?:by\s+)?(.+)", line, re.I)
        if m:
            name = re.split(r"\s*(?:<|\(|All rights|\.\s*$|\.\s)", m.group(1))[0].strip(" .,*/")
            if name:
                names.add(name)
    return names


def main():
    args = sys.argv[1:]
    odin = None
    if "--odin" in args:
        i = args.index("--odin")
        odin = args[i + 1]
        del args[i:i + 2]
    if odin is None:
        odin = subprocess.run(["odin", "root"], capture_output=True, text=True, check=True).stdout.strip()
    pdb = args[0] if args else os.path.join(ROOT, "build", "newtpad.pdb")
    notices = open(os.path.join(ROOT, "THIRD-PARTY-NOTICES.txt"), encoding="utf-8").read()
    data = open(pdb, "rb").read()
    files = linked_files(data, odin)
    if len(files) < 50:
        sys.exit("%s names only %d files of the compiler at %s: not a usable PDB of this program" % (pdb, len(files), odin))
    by_holder = {}
    for f in files:
        for h in holders(f, data):
            by_holder.setdefault(h, []).append(os.path.relpath(f, odin))
        rel = os.path.relpath(f, odin)
        if rel in SILENT:
            by_holder.setdefault(SILENT[rel], []).append(rel)
    # The compiler's own license covers every other file that names nobody.
    for h in holders(os.path.join(odin, "LICENSE"), None):
        by_holder.setdefault(h, []).append("LICENSE")
    missing = 0
    for h in sorted(by_holder):
        ok = h.lower() in notices.lower()
        missing += not ok
        print("  %-7s %-40s %s" % ("ok" if ok else "MISSING", h, ", ".join(by_holder[h][:3]) + (" and %d more" % (len(by_holder[h]) - 3) if len(by_holder[h]) > 3 else "")))
    print("%d linked files of the compiler, %d copyright holders, %d missing" % (len(files), len(by_holder), missing))
    return 1 if missing else 0


if __name__ == "__main__":
    sys.exit(main())
