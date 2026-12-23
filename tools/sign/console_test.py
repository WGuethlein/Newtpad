"""The passphrase prompt of newtpad-sign on a real console that nobody sees.

    python tools/sign/console_test.py <newtpad-sign.exe> <sign-release.ps1> <temp folder>

tools\\sign\\test.ps1 runs it. Every case starts a worker with CREATE_NO_WINDOW: Windows
gives it a console with no window. The worker starts the command in that console, waits
for the question on the console's screen, types into the console's input, and reads the
screen back. So the echo, the prompt and Ctrl+C are the real ones, and no window opens.
All keys are throwaway ones in the temp folder.
"""
import ctypes, json, os, re, subprocess, sys, time
from ctypes import wintypes

k32 = ctypes.WinDLL("kernel32", use_last_error=True)
NO_WINDOW = 0x08000000
PASS = "six words that nobody uses here"
ECHO = 0x4


# --- the worker: one command in a console of its own ------------------------------------

class KEY(ctypes.Structure):
    _fields_ = [("down", wintypes.BOOL), ("repeat", wintypes.WORD), ("vk", wintypes.WORD), ("scan", wintypes.WORD), ("ch", wintypes.WCHAR), ("state", wintypes.DWORD)]


class RECORD(ctypes.Structure):
    _fields_ = [("kind", wintypes.WORD), ("key", KEY)]


class INFO(ctypes.Structure):
    _fields_ = [("size", wintypes._COORD), ("cursor", wintypes._COORD), ("attr", wintypes.WORD), ("window", wintypes.SMALL_RECT), ("max", wintypes._COORD)]


def con(name):
    k32.CreateFileW.restype = wintypes.HANDLE
    h = k32.CreateFileW(name, 0xC0000000, 3, None, 3, 0, None)
    assert h not in (None, ctypes.c_void_p(-1).value), name
    return wintypes.HANDLE(h)


def screen():
    h = con("CONOUT$")
    info = INFO()
    k32.GetConsoleScreenBufferInfo(h, ctypes.byref(info))
    n = info.size.X * (info.cursor.Y + 1)
    buf, got = ctypes.create_unicode_buffer(n + 1), wintypes.DWORD()
    k32.ReadConsoleOutputCharacterW(h, buf, n, wintypes._COORD(0, 0), ctypes.byref(got))
    k32.CloseHandle(h)
    return "\n".join(buf[i:i + info.size.X].rstrip() for i in range(0, n, info.size.X))


def questions():
    t = re.sub(r"\s", "", screen())   # a long path folds the line anywhere
    return t.count("(youdonotseeit):") + t.count("Thesameagain:")


def type_line(text):
    h = con("CONIN$")
    for ch in text + "\r":
        for down in (True, False):
            r = RECORD(1, KEY(down, 1, 0x0D if ch == "\r" else 0, 0, ch, 0))
            done = wintypes.DWORD()
            assert k32.WriteConsoleInputW(h, ctypes.byref(r), 1, ctypes.byref(done))
    k32.CloseHandle(h)


def mode():
    h, m = con("CONIN$"), wintypes.DWORD()
    k32.GetConsoleMode(h, ctypes.byref(m))
    k32.CloseHandle(h)
    return m.value


def worker(spec_path):
    spec = json.load(open(spec_path, encoding="utf-8"))
    out = open(spec["out"], "wb")
    before = mode()
    p = subprocess.Popen(spec["cmd"], stdout=out, stderr=out, cwd=spec["cwd"])
    asked, end = 0, time.time() + 90
    for line in spec["type"]:
        while time.time() < end and p.poll() is None and questions() <= asked:
            time.sleep(0.05)
        if p.poll() is not None:
            break
        asked += 1
        time.sleep(0.1)
        if line == "^C":
            k32.SetConsoleCtrlHandler(None, True)   # not this process
            k32.GenerateConsoleCtrlEvent(0, 0)
        else:
            type_line(line)
    # "auto": what to type at every question that still comes.
    while spec.get("auto") is not None and time.time() < end and p.poll() is None:
        if questions() > asked:
            asked += 1
            time.sleep(0.1)
            type_line(spec["auto"])
        time.sleep(0.03)
    try:
        code = p.wait(timeout=max(1, end - time.time()))
    except subprocess.TimeoutExpired:
        p.kill()
        code = "still running"
    res = {"code": code, "screen": screen(), "asked": asked, "echo_before": bool(before & ECHO), "echo_after": bool(mode() & ECHO)}
    json.dump(res, open(spec["res"], "w", encoding="utf-8"))


# --- the cases ----------------------------------------------------------------------------

bad = 0


def chk(ok, label, detail=""):
    global bad
    if not ok:
        bad += 1
    print("  %-4s %s%s" % ("ok" if ok else "FAIL", label, "" if ok else " (%s)" % re.sub(r"\s+", " ", str(detail))[:600]))


def on_console(cmd, typed, cwd, tmp, auto=None, env=None):
    spec = {"cmd": cmd, "type": typed, "auto": auto, "cwd": cwd, "out": os.path.join(tmp, "con-out.txt"), "res": os.path.join(tmp, "con-res.json")}
    sp = os.path.join(tmp, "con-spec.json")
    json.dump(spec, open(sp, "w", encoding="utf-8"))
    if os.path.exists(spec["res"]):
        os.remove(spec["res"])
    subprocess.Popen([sys.executable, os.path.abspath(__file__), "--worker", sp], creationflags=NO_WINDOW, env=env).wait(120)
    r = json.load(open(spec["res"], encoding="utf-8"))
    r["out"] = open(spec["out"], encoding="utf-8", errors="replace").read()
    os.remove(sp)   # it holds what was typed
    return r


def main():
    signer, gate, tmp = [os.path.abspath(a) for a in sys.argv[1:4]]
    # No command below may reach a real key: test_guard in the tool refuses without these.
    for name in ("NEWTPAD_SIGN_TEST", "NEWTPAD_RELEASE_KEY", "NEWTPAD_LICENSE_KEY", "USERPROFILE"):
        if not os.environ.get(name):
            sys.exit("console_test: %s is not set. Run tools\\sign\\test.ps1." % name)
    d = os.path.join(tmp, "console")
    prog = os.path.join(d, "src", "program")
    os.makedirs(prog)
    key, prot = os.path.join(d, "c.key"), os.path.join(d, "c.protected.key")
    pub = os.path.join(prog, "release_pubkey.txt")
    exe = os.path.join(d, "newtpad.exe")
    open(pub, "w").write("none\n")
    open(os.path.join(prog, "version.odin"), "w").write('NEWTPAD_VERSION :: "0.138.0"\n')
    open(exe, "wb").write(b"MZ" + bytes(range(1, 201)))
    os.environ["NEWTPAD_RELEASE_KEY"] = key

    # With no console for its input, as an agent or a scheduled task starts it.
    def quiet(*a, piped="", env=None):
        return subprocess.run([signer, *a], cwd=d, capture_output=True, text=True, input=piped, env=env, creationflags=NO_WINDOW, timeout=60)

    def ask(a, typed):
        r = on_console([signer, *a], typed, d, d)
        shown = r["screen"] + r["out"]
        for w in typed:
            if len(w) > 3 and w in shown:
                chk(False, "%s: what was typed is on the screen" % a[0], shown)
        return r

    assert quiet("keygen", "--allow-temp").returncode == 0

    r = ask(["protect", "--passphrase"], ["tiny-one"])
    chk(r["code"] == 1 and "too short" in r["out"] and not os.path.exists(prot), "a short passphrase: refused, no file", r)
    r = ask(["protect", "--passphrase"], [PASS, PASS + "x"])
    chk(r["code"] == 1 and "not the same" in r["out"] and not os.path.exists(prot), "two different ones: refused, no file", r)
    r = ask(["protect", "--passphrase"], ["six words with an \u00e9 in them"])
    chk(r["code"] == 1 and "US keyboard" in r["out"] and not os.path.exists(prot), "a letter that can be stored in two ways: refused", r)
    r = ask(["protect", "--passphrase"], ["a" * 16])
    chk(r["code"] == 1 and "different characters" in r["out"] and not os.path.exists(prot), "sixteen times the same letter: refused", r)
    p = quiet("protect", "--passphrase", piped=(PASS + "\n") * 2)
    chk(p.returncode == 1 and "nobody can type" in p.stderr and not os.path.exists(prot), "a passphrase through a pipe: not read", p)
    r = ask(["protect", "--passphrase"], [PASS, PASS])
    chk(r["code"] == 0 and r["asked"] == 2 and os.path.exists(prot) and os.path.exists(key), "typed twice: the protected file is made, the plain one stays", r)
    chk("New passphrase" in r["screen"] and PASS not in r["screen"] + r["out"], "the question is on the screen, the passphrase is not", r)
    chk(r["echo_before"] and r["echo_after"], "the echo is back for the shell", r)
    text = open(prot).read() if os.path.exists(prot) else ""
    chk("kind passphrase" in text and open(key).read().strip() not in text and PASS not in text, "the file holds neither the key nor the passphrase")

    r = ask(["check", prot], [PASS])
    chk(r["code"] == 0 and "delete the plain file" in r["out"] and os.path.exists(key), "check opens it, says what to delete, deletes nothing", r)
    r = ask(["check", prot], ["six words that nobody uses there"] * 3)
    chk(r["code"] == 1 and r["asked"] == 3 and "is wrong, or the file is damaged" in r["out"], "a wrong passphrase, three times: refused", r)
    r = ask(["check", prot], ["six words that nobody uses there", PASS])
    chk(r["code"] == 0 and r["asked"] == 2, "wrong once, then right: opens", r)
    r = ask(["backup-check", prot], [PASS])
    chk(r["code"] == 0 and "the release key" in r["out"], "backup-check on it", r)
    r = ask(["check", prot], ["^C"])
    chk(r["code"] not in (0, "still running") and r["echo_after"], "Ctrl+C at the question: it ends, and the echo is back", r)
    r = ask(["check", prot], [])
    chk(r["code"] == 1 and "nobody typed it" in r["out"] and r["echo_after"], "a hidden console where nobody types: it ends by itself", r)

    # From here a new passphrase file costs little (places.odin, in_fast_test).
    os.environ["NEWTPAD_SIGN_TEST"] = "fast"
    # The same again, over a file that opens and over one whose passphrase is forgotten.
    r = ask(["protect", "--passphrase"], [PASS])
    chk(r["code"] == 0 and r["asked"] == 1 and "Nothing was changed" in r["out"] and open(prot).read() == text, "protect again: it opens, nothing changed", r)
    r = ask(["protect", "--passphrase"], ["six words that nobody uses there"] * 3 + [PASS + "!", PASS + "!"])
    old1 = os.path.join(d, "c.protected.old-1.key")
    chk(r["code"] == 0 and r["asked"] == 5 and os.path.exists(old1) and open(old1).read() == text and open(prot).read() != text, "protect over a forgotten passphrase: the old file is kept under another name", r)
    if os.path.exists(old1):
        os.replace(old1, prot)

    # From a passphrase to Windows: a backup or a spare takes over, and releases ask nothing.
    stick, win = os.path.join(d, "backup-stick"), os.path.join(d, "w.protected.key")
    os.makedirs(stick)
    back = os.path.join(stick, "backup.key")
    r = ask(["protect", "--passphrase", "--to", back], [PASS, PASS])
    chk(r["code"] == 0 and "kind passphrase" in open(back).read() and "backup-check" in r["out"], "protect --passphrase --to: a backup, protected from the start", r)
    r = ask(["backup-check", back], [PASS])
    chk(r["code"] == 0, "and it passes backup-check", r)
    was = open(back).read()
    r = ask(["protect", "--windows", back, "--to", win], [PASS])
    chk(r["code"] == 0 and r["asked"] == 1 and "kind windows" in open(win).read() and open(back).read() == was, "protect --windows from a file with a passphrase: one question", r)
    keep = os.environ["NEWTPAD_RELEASE_KEY"]
    os.environ["NEWTPAD_RELEASE_KEY"] = os.path.join(d, "w.key")
    p = quiet("sign", exe)
    chk(p.returncode == 0, "...and it signs with nobody there", p)
    os.environ["NEWTPAD_RELEASE_KEY"] = keep
    here = os.path.join(d, "h.protected.key")
    open(here, "w").write(was)
    r = ask(["protect", "--windows", here], [PASS])
    old1 = os.path.join(d, "h.protected.old-1.key")
    chk(r["code"] == 0 and "kind windows" in open(here).read() and os.path.exists(old1) and open(old1).read() == was, "protect --windows over the file with the passphrase itself: that one is kept under another name", r)
    p = quiet("protect", "--windows", back, "--to", os.path.join(d, "n.protected.key"))
    chk(p.returncode == 1 and "nobody can type" in p.stderr and not os.path.exists(os.path.join(d, "n.protected.key")), "...with nobody there: a sentence, no file", p)

    os.remove(key)   # as the person does it, after the check
    r = ask(["sign", exe], [PASS])
    chk(r["code"] == 0 and r["asked"] == 1 and quiet("verify", exe, exe + ".sig").returncode == 0, "sign with it: one question, a good .sig", r)
    p = quiet("sign", exe, env=dict(os.environ, NEWTPAD_PASSPHRASE=PASS, NEWTPAD_RELEASE_PASSPHRASE=PASS))
    chk(p.returncode == 1 and "nobody can type" in p.stderr, "sign with no console input: refused, whatever the variables say", p)
    p = quiet("check", "--no-ask")
    chk(p.returncode == 1 and "nobody can type" in p.stderr and "PowerShell" in p.stderr, "check --no-ask with no console input: says what to do", p)
    r = ask(["check", "--no-ask"], [])
    chk(r["code"] == 0 and r["asked"] == 0 and "asked for" in r["out"], "check --no-ask on a console: no question", r)

    ps = ["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", gate, "-Exe", exe, "-Signer", signer]
    os.remove(exe + ".sig")
    r = on_console(ps, [PASS], d, d)
    chk(r["code"] == 0 and r["asked"] == 1 and os.path.exists(exe + ".sig") and PASS not in r["screen"] + r["out"], "sign-release.ps1: one question, signed", r)
    r = on_console(ps + ["-CheckOnly"], [], d, d)
    chk(r["code"] == 0 and r["asked"] == 0, "sign-release.ps1 -CheckOnly: no question", r)
    for extra in ([], ["-CheckOnly"]):
        p = subprocess.run(ps + extra, cwd=d, capture_output=True, text=True, stdin=subprocess.DEVNULL, creationflags=NO_WINDOW, timeout=60)
        chk(p.returncode == 1 and "nobody can type" in p.stdout + p.stderr and "STOP" in p.stdout and not os.path.exists(exe + ".sig"), "sign-release.ps1 %swhere nobody can type: stops with a sentence, no .sig" % ("".join(e + " " for e in extra)), p)

    spare = os.path.join(d, "stick")
    os.makedirs(spare)
    os.environ["NEWTPAD_RELEASE_KEY"] = os.path.join(d, "elsewhere", "c.key")
    os.makedirs(os.path.dirname(os.environ["NEWTPAD_RELEASE_KEY"]))
    spare = os.path.join(spare, "spare.key")
    r = ask(["keygen", "--spare", spare, "--passphrase", "--allow-temp"], [PASS, PASS])
    lines = open(pub).read().split()
    chk(r["code"] == 0 and len(lines) == 2 and "kind passphrase" in open(spare).read(), "keygen --spare --passphrase: protected from the start", r)
    chk(len(lines) == 2 and ("public " + lines[1]) in open(spare).read(), "and its public half is line 2")
    return 1 if bad else 0


if __name__ == "__main__":
    if sys.argv[1:2] == ["--worker"]:
        worker(sys.argv[2])
    elif len(sys.argv) != 4:
        sys.exit(__doc__)
    else:
        sys.exit(main())
