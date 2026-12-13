"""Client for Newtpad's live driver (`newtpad drive`). Standard library only.

Design: docs/superpowers/specs/2026-12-09-live-driver-design.md. Usage: README.md
next to this file. Every command prints one JSON object (or a PNG path) and exits
non-zero on failure, so an agent can drive Newtpad from a shell:

    python tools/drive/newtpad_drive.py start --hidden notes.txt
    python tools/drive/newtpad_drive.py type "hello"
    python tools/drive/newtpad_drive.py key ctrl+end
    python tools/drive/newtpad_drive.py state
    python tools/drive/newtpad_drive.py shot out.png
    python tools/drive/newtpad_drive.py stop

Safety rules this file keeps (the owner uses the same machine while it runs):
  * Only a DEBUG exe from this repo's build\\ is ever launched (PE subsystem 3),
    and always a COPY in a scratch directory, so the real build\\newtpad.exe is
    never locked and a release exe is never driven.
  * NEWTPAD_SESSION_DIR is always a scratch directory, never %APPDATA%\\Newtpad.
  * The process gets CREATE_NO_WINDOW (no console) and SW_SHOWNOACTIVATE.
  * kill-all only ever touches processes whose image lives under the scratch root.
"""

import argparse
import ctypes
import ctypes.wintypes as wt
import json
import os
import shutil
import struct
import subprocess
import sys
import threading
import time
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
SCRATCH_ROOT = os.path.join(os.environ.get("TEMP", os.path.join(REPO, "build")), "newtpad-drive")
DEFAULT_EXE = os.path.join(REPO, "build", "newtpad.exe")
DEFAULT_NS = "agent"
# The owner's right-hand monitor (spec, owner decisions). Overridable in one place.
DEFAULT_POS = os.environ.get("NEWTPAD_DRIVE_POS", "2560,32")
PIPE_PREFIX = "newtpad-drive-"

CREATE_NO_WINDOW = 0x08000000
CREATE_BREAKAWAY_FROM_JOB = 0x01000000
STARTF_USESHOWWINDOW = 0x00000001
SW_SHOWNOACTIVATE = 4

RAW_MAGIC = b"NPDRAW01"


class DriveError(Exception):
    pass


# --- instances ---------------------------------------------------------------------

def _inst_dir(ns):
    return os.path.join(SCRATCH_ROOT, ns)


def _state_path(ns):
    return os.path.join(_inst_dir(ns), "instance.json")


def _load_state(ns):
    try:
        with open(_state_path(ns), "r", encoding="utf-8") as f:
            return json.load(f)
    except OSError:
        return None


def _pid_alive(pid):
    PROCESS_QUERY_LIMITED_INFORMATION = 0x1000
    k32 = ctypes.windll.kernel32
    h = k32.OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, False, int(pid))
    if not h:
        return False
    try:
        code = wt.DWORD()
        if not k32.GetExitCodeProcess(h, ctypes.byref(code)):
            return False
        return code.value == 259  # STILL_ACTIVE
    finally:
        k32.CloseHandle(h)


def _pipe_exists(ns):
    try:
        return (PIPE_PREFIX + ns) in os.listdir("\\\\.\\pipe\\")
    except OSError:
        return False


def _is_under(path, root):
    p = os.path.normcase(os.path.abspath(path))
    r = os.path.normcase(os.path.abspath(root))
    return p == r or p.startswith(r.rstrip("\\/") + os.sep)


def _real_store():
    appdata = os.environ.get("APPDATA", "")
    return os.path.join(appdata, "Newtpad") if appdata else None


def _pe_subsystem(path):
    with open(path, "rb") as f:
        head = f.read(4096)
    if head[:2] != b"MZ":
        raise DriveError("%s is not a PE file" % path)
    pe = struct.unpack_from("<I", head, 0x3C)[0]
    if head[pe:pe + 4] != b"PE\0\0":
        raise DriveError("%s has no PE header" % path)
    # Optional header starts after the 20-byte COFF header; Subsystem is at +68.
    return struct.unpack_from("<H", head, pe + 4 + 20 + 68)[0]


def _check_exe(exe):
    exe = os.path.abspath(exe)
    if not _is_under(exe, os.path.join(REPO, "build")):
        raise DriveError("refusing %s: only an exe under %s is driven" % (exe, os.path.join(REPO, "build")))
    if not os.path.isfile(exe):
        raise DriveError("%s does not exist -- run .\\build.bat first" % exe)
    sub = _pe_subsystem(exe)
    if sub != 3:
        raise DriveError("refusing %s: PE subsystem %d is not 3 (console) -- that is a RELEASE build, which has no driver" % (exe, sub))
    return exe


# --- the pipe ----------------------------------------------------------------------

def _open_pipe(ns, timeout):
    path = "\\\\.\\pipe\\" + PIPE_PREFIX + ns
    deadline = time.monotonic() + timeout
    busy = False
    while True:
        try:
            return open(path, "r+b", buffering=0)
        except FileNotFoundError:
            busy = False
        except OSError as e:
            # Between two clients the server is re-arming ConnectNamedPipe for a few
            # microseconds to a frame: PIPE_BUSY (231), NO_DATA (232, "being
            # closed"), or EINVAL from the CRT for the same states. Retry those.
            if getattr(e, "winerror", None) not in (231, 232, 2, 535, None) and e.errno != 22:
                raise
            busy = getattr(e, "winerror", None) == 231 or e.errno == 22
        if time.monotonic() > deadline:
            if busy:
                # The pipe exists but another client holds its one instance. The
                # driver drops a client that sends no complete line within 5 s, so
                # this persisting past the timeout means a client is mid-command.
                raise DriveError("pipe busy: %s exists but another client held it for %.0f s" % (path, timeout))
            raise DriveError("no driver on %s (is it running? `start` first)" % path)
        time.sleep(0.02)


def request(ns, obj, timeout=60.0):
    """Send one request object, return the reply object."""
    f = _open_pipe(ns, min(timeout, 10.0))
    out = {}

    def reader():
        try:
            buf = bytearray()
            while not buf.endswith(b"\n"):
                chunk = f.read(65536)
                if not chunk:
                    break
                buf += chunk
            out["data"] = bytes(buf)
        except OSError as e:
            out["err"] = e

    try:
        f.write((json.dumps(obj, ensure_ascii=False) + "\n").encode("utf-8"))
        t = threading.Thread(target=reader, daemon=True)
        t.start()
        t.join(timeout)
        if t.is_alive():
            raise DriveError("unresponsive: no reply to %r within %.0f s" % (obj.get("cmd"), timeout))
    finally:
        if "data" in out or "err" in out:
            f.close()
    if "err" in out:
        raise DriveError("pipe error: %s" % out["err"])
    data = out.get("data", b"")
    if not data:
        raise DriveError("the driven process closed the pipe without replying (crashed? see its log)")
    return json.loads(data.decode("utf-8", errors="replace"))


_next_id = [int(time.time() * 1000) % 1000000]


def send(ns, cmd, **args):
    _next_id[0] += 1
    obj = {"id": _next_id[0], "cmd": cmd}
    obj.update(args)
    rep = request(ns, obj)
    # An unknown key name RAISES, it does not come back as a quiet ok:false: a
    # script that sent "escape" (the name is "esc") carried on as if the key had
    # gone in, and the bug it then reported was not real (§6en).
    err = rep.get("error") if isinstance(rep, dict) else None
    if isinstance(err, dict) and err.get("code") == "bad_chord":
        raise DriveError("bad_chord: %s" % err.get("message", ""))
    return rep


# --- start / stop ------------------------------------------------------------------

def start(ns=DEFAULT_NS, files=(), hidden=False, pos=None, size=None, exe=DEFAULT_EXE,
          session=None, fresh=False, idle_exit=900, parent_pid=None, timeout=30.0, system_theme=None,
          dpi=None, high_contrast=False):
    """Copy the exe into scratch, launch it driven, wait for its pipe, return hello."""
    exe = _check_exe(exe)
    st = _load_state(ns)
    if st and _pid_alive(st["pid"]):
        raise DriveError("namespace %r already has a driven instance (pid %d) -- `stop --ns %s` first" % (ns, st["pid"], ns))
    inst = _inst_dir(ns)
    bin_dir = os.path.join(inst, "bin")
    os.makedirs(bin_dir, exist_ok=True)
    run_exe = os.path.join(bin_dir, "newtpad.exe")
    # The image of an instance just stopped in this namespace can stay locked for a
    # moment after its process is gone (a test that restarts, a picture loop).
    for wait in (0.1, 0.2, 0.4, 0.8, 1.6, 0):
        try:
            shutil.copy2(exe, run_exe)
            break
        except PermissionError:
            if not wait:
                raise
            time.sleep(wait)
    pdb = os.path.splitext(exe)[0] + ".pdb"
    if os.path.isfile(pdb):
        shutil.copy2(pdb, os.path.join(bin_dir, "newtpad.pdb"))

    session = os.path.abspath(session or os.path.join(inst, "session"))
    real = _real_store()
    if real and _is_under(session, real):
        raise DriveError("refusing session dir %s: it is the real store under %%APPDATA%%\\Newtpad" % session)
    if fresh and os.path.isdir(session):
        shutil.rmtree(session)
    os.makedirs(session, exist_ok=True)

    # Files are COPIED into scratch: a driven run never edits the original.
    file_dir = os.path.join(inst, "files")
    os.makedirs(file_dir, exist_ok=True)
    opened = []
    for src in files:
        dst = os.path.join(file_dir, os.path.basename(src))
        shutil.copy2(src, dst)
        opened.append(dst)

    argv = [run_exe, "drive", "--pipe", ns, "--pos", pos or DEFAULT_POS, "--idle-exit", str(int(idle_exit))]
    if hidden:
        argv.append("--hidden")
    if size:
        argv += ["--size", size]
    if parent_pid:
        argv += ["--parent-pid", str(int(parent_pid))]
    if system_theme:
        # Follow Windows' answer ("light" / "dark"); a driven instance never reads
        # the real registry, and the default is dark.
        argv += ["--system-theme", system_theme]
    if dpi:
        # Pin the window's DPI (96..960): a picture at a scale no monitor has.
        argv += ["--dpi", str(int(dpi))]
    if high_contrast:
        # Windows' high contrast on, with the Night sky colours (UI spec 17.2).
        argv.append("--high-contrast")
    argv += opened

    env = dict(os.environ)
    env["NEWTPAD_SESSION_DIR"] = session
    env.pop("NEWTPAD_DRIVE", None)
    si = subprocess.STARTUPINFO()
    si.dwFlags |= STARTF_USESHOWWINDOW
    si.wShowWindow = SW_SHOWNOACTIVATE
    log_path = os.path.join(inst, "newtpad.log")
    log = open(log_path, "ab")
    popen_kw = dict(stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.STDOUT, env=env,
                    cwd=inst, startupinfo=si, close_fds=True)
    try:
        proc = subprocess.Popen(argv, creationflags=CREATE_NO_WINDOW | CREATE_BREAKAWAY_FROM_JOB, **popen_kw)
    except OSError:
        proc = subprocess.Popen(argv, creationflags=CREATE_NO_WINDOW, **popen_kw)
    log.close()

    state = {"pid": proc.pid, "ns": ns, "exe": run_exe, "source_exe": exe,
             "exe_built": time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(os.path.getmtime(exe))),
             "session": session, "log": log_path, "pipe": "\\\\.\\pipe\\" + PIPE_PREFIX + ns,
             "hidden": hidden, "files": opened}
    with open(_state_path(ns), "w", encoding="utf-8") as f:
        json.dump(state, f, indent=1)

    deadline = time.monotonic() + timeout
    while not _pipe_exists(ns):
        if proc.poll() is not None:
            raise DriveError("the driven process exited with %s before it was ready; log: %s\n%s" % (proc.returncode, log_path, _tail(log_path)))
        if time.monotonic() > deadline:
            proc.kill()
            raise DriveError("not ready after %.0f s; killed. log: %s" % (timeout, log_path))
        time.sleep(0.05)
    try:
        hello = request(ns, {"id": 0, "cmd": "hello"}, timeout=min(timeout, 30.0))
    except DriveError:
        proc.kill()  # never leave a process behind that answered nothing
        raise
    hello["client"] = state
    return hello


def _tail(path, n=20):
    try:
        with open(path, "rb") as f:
            return b"\n".join(f.read().splitlines()[-n:]).decode("utf-8", "replace")
    except OSError:
        return ""


def stop(ns=DEFAULT_NS, kill=False, timeout=5.0):
    """Quit (hot-exit save into scratch) and wait; terminate if it does not exit."""
    st = _load_state(ns)
    pid = st["pid"] if st else None
    reply = None
    if pid and _pid_alive(pid) and not kill:
        try:
            reply = send(ns, "quit", mode="close")
        except DriveError as e:
            reply = {"ok": False, "error": {"code": "unreachable", "message": str(e)}}
    deadline = time.monotonic() + timeout
    while pid and _pid_alive(pid) and time.monotonic() < deadline and not kill:
        time.sleep(0.05)
    killed = False
    if pid and _pid_alive(pid):
        _terminate(pid)
        killed = True
    return {"ok": True, "ns": ns, "pid": pid, "quit_reply": reply, "killed": killed,
            "exited": not (pid and _pid_alive(pid))}


def _terminate(pid):
    PROCESS_TERMINATE = 0x0001
    k32 = ctypes.windll.kernel32
    h = k32.OpenProcess(PROCESS_TERMINATE | 0x00100000, False, int(pid))
    if h:
        k32.TerminateProcess(h, 1)
        k32.WaitForSingleObject(h, 5000)
        k32.CloseHandle(h)


class PROCESSENTRY32W(ctypes.Structure):
    _fields_ = [("dwSize", wt.DWORD), ("cntUsage", wt.DWORD), ("th32ProcessID", wt.DWORD),
                ("th32DefaultHeapID", ctypes.c_size_t), ("th32ModuleID", wt.DWORD),
                ("cntThreads", wt.DWORD), ("th32ParentProcessID", wt.DWORD),
                ("pcPriClassBase", ctypes.c_long), ("dwFlags", wt.DWORD),
                ("szExeFile", wt.WCHAR * 260)]


def _image_path(pid):
    k32 = ctypes.windll.kernel32
    h = k32.OpenProcess(0x1000, False, pid)
    if not h:
        return None
    try:
        buf = ctypes.create_unicode_buffer(32768)
        n = wt.DWORD(len(buf))
        if k32.QueryFullProcessImageNameW(h, 0, buf, ctypes.byref(n)):
            return buf.value
        return None
    finally:
        k32.CloseHandle(h)


def driven_processes():
    """Every newtpad.exe whose image lives under the scratch root -- never any other."""
    k32 = ctypes.windll.kernel32
    k32.CreateToolhelp32Snapshot.restype = wt.HANDLE
    snap = k32.CreateToolhelp32Snapshot(0x2, 0)
    out = []
    e = PROCESSENTRY32W()
    e.dwSize = ctypes.sizeof(e)
    ok = k32.Process32FirstW(snap, ctypes.byref(e))
    while ok:
        if e.szExeFile.lower() == "newtpad.exe":
            p = _image_path(e.th32ProcessID)
            if p and _is_under(p, SCRATCH_ROOT):
                out.append((e.th32ProcessID, p))
        ok = k32.Process32NextW(snap, ctypes.byref(e))
    k32.CloseHandle(snap)
    return out


def kill_all():
    procs = driven_processes()
    for pid, _ in procs:
        _terminate(pid)
    return {"ok": True, "killed": [{"pid": p, "exe": x} for p, x in procs],
            "remaining": [p for p, _ in driven_processes()]}


# --- screenshots -------------------------------------------------------------------

def read_raw(path):
    """(w, h, bgra bytes) from a NPDRAW01 file."""
    with open(path, "rb") as f:
        data = f.read()
    if data[:8] != RAW_MAGIC:
        raise DriveError("%s is not a NPDRAW01 file" % path)
    w, h = struct.unpack_from("<II", data, 8)
    px = data[16:]
    if len(px) != w * h * 4:
        raise DriveError("%s: %d bytes of pixels for %dx%d" % (path, len(px), w, h))
    return w, h, px


def bgra_to_rgb_rows(w, h, bgra, region=None, zoom=1, scale=1.0):
    """Rows of RGB bytes after crop, integer zoom, or nearest downsample."""
    x0, y0, cw, ch = region if region else (0, 0, w, h)
    x0, y0 = max(0, x0), max(0, y0)
    cw, ch = min(cw, w - x0), min(ch, h - y0)
    if cw <= 0 or ch <= 0:
        raise DriveError("region is outside the %dx%d image" % (w, h))
    step = 1
    if scale < 1.0:
        step = max(1, int(round(1.0 / scale)))
    rows = []
    for y in range(y0, y0 + ch, step):
        row = bgra[(y * w + x0) * 4:(y * w + x0 + cw) * 4]
        if step > 1:
            row = b"".join(row[i:i + 4] for i in range(0, len(row), 4 * step))
        n = len(row) // 4
        rgb = bytearray(n * 3)
        rgb[0::3] = row[2::4]
        rgb[1::3] = row[1::4]
        rgb[2::3] = row[0::4]
        if zoom > 1:
            rgb = bytearray(b"".join(bytes(rgb[i:i + 3]) * zoom for i in range(0, len(rgb), 3)))
            for _ in range(zoom):
                rows.append(bytes(rgb))
        else:
            rows.append(bytes(rgb))
    return rows


def write_png(path, rows):
    h = len(rows)
    w = len(rows[0]) // 3 if h else 0

    def chunk(kind, body):
        c = struct.pack(">I", len(body)) + kind + body
        return c + struct.pack(">I", zlib.crc32(kind + body) & 0xFFFFFFFF)

    raw = b"".join(b"\x00" + r for r in rows)
    png = (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
           + chunk(b"IDAT", zlib.compress(raw, 6)) + chunk(b"IEND", b""))
    with open(path, "wb") as f:
        f.write(png)
    return w, h


def read_png(path):
    """Minimal reader for the PNGs write_png makes (8-bit RGB, filter 0): (w, h, rows)."""
    with open(path, "rb") as f:
        data = f.read()
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise DriveError("not a PNG")
    pos, idat, w, h = 8, b"", 0, 0
    while pos < len(data):
        n = struct.unpack_from(">I", data, pos)[0]
        kind = data[pos + 4:pos + 8]
        body = data[pos + 8:pos + 8 + n]
        if zlib.crc32(kind + body) & 0xFFFFFFFF != struct.unpack_from(">I", data, pos + 8 + n)[0]:
            raise DriveError("bad CRC in %s chunk" % kind)
        if kind == b"IHDR":
            w, h, depth, ctype = struct.unpack_from(">IIBB", body)
            if depth != 8 or ctype != 2:
                raise DriveError("only 8-bit RGB is supported")
        elif kind == b"IDAT":
            idat += body
        pos += 12 + n
    raw = zlib.decompress(idat)
    stride = w * 3 + 1
    rows = []
    for y in range(h):
        if raw[y * stride] != 0:
            raise DriveError("only filter 0 is supported")
        rows.append(raw[y * stride + 1:(y + 1) * stride])
    return w, h, rows


def shot(ns, out, region=None, zoom=1, scale=1.0):
    """Take a screenshot of the true frame and write it as a PNG."""
    rep = send(ns, "screenshot")
    if not rep.get("ok"):
        return rep
    w, h, px = read_raw(rep["raw"])
    rows = bgra_to_rgb_rows(w, h, px, region, zoom, scale)
    pw, ph = write_png(out, rows)
    rep["png"] = os.path.abspath(out)
    rep["png_w"], rep["png_h"] = pw, ph
    return rep


def _with_shot(rep, out):
    if out and rep.get("ok") and "raw" in rep:
        w, h, px = read_raw(rep["raw"])
        write_png(out, bgra_to_rgb_rows(w, h, px))
        rep["png"] = os.path.abspath(out)
    return rep


# --- mouse / layout ------------------------------------------------------------------

def mouse_args(op, x=None, y=None, on=None, button="left", clicks=1, mods=(), to=None,
               to_on=None, steps=8, dy=0, dx=0, hold=None):
    """The request fields for a `mouse` command, leaving out every default.

    A click holds the button for the press frame plus `hold` frames (default 1,
    the instance's own default) before the release, as a real mouse does; hold=0
    is the old same-frame shape (`--same-frame`)."""
    kw = {"op": op}
    if hold is not None:
        kw["hold"] = int(hold)
    if on is not None:
        kw["on"] = on
    elif x is not None or y is not None:
        kw["x"], kw["y"] = x, y
    if button != "left":
        kw["button"] = button
    if clicks != 1:
        kw["clicks"] = clicks
    if mods:
        kw["mods"] = list(mods)
    if to is not None:
        kw["to"] = [int(v) for v in to.split(",")] if isinstance(to, str) else list(to)
    if to_on is not None:
        kw["to_on"] = to_on
    if op == "drag":
        kw["steps"] = steps
    if dy:
        kw["dy"] = dy
    if dx:
        kw["dx"] = dx
    return kw


def mouse(ns, op, **kw):
    return send(ns, "mouse", **mouse_args(op, **kw))


def layout(ns, name=None):
    """{name: widget} for the current frame."""
    rep = send(ns, "layout", **({"name": name} if name else {}))
    if not rep.get("ok"):
        raise DriveError("layout failed: %r" % rep.get("error"))
    return {w["name"]: w for w in rep["widgets"]}


# --- CLI ---------------------------------------------------------------------------

def dialog_path(ns, path):
    """The path a queued open_file / save_file answer may name: inside this
    instance's scratch directory, and nowhere else. A relative path is taken
    relative to its `files` directory (where `start` copies fixtures).

    The reason is the owner's files. A driven Save As writes wherever the queued
    answer says, and a driven Open of a real file followed by Ctrl+S writes that
    file in place -- so an unchecked path here is a write anywhere on the disk,
    and through the MCP server the path comes from a model."""
    inst = os.path.realpath(_inst_dir(ns))
    p = path if os.path.isabs(path) else os.path.join(inst, "files", path)
    p = os.path.realpath(p)
    if not _is_under(p, inst):
        raise DriveError("refusing dialog path %s: a driven open/save answers only inside %s" % (p, inst))
    return p


def dialog_entry(s, ns=DEFAULT_NS):
    """`kind=answer` (confirm_discard=discard) or, for open_file/save_file, `kind=path`."""
    kind, _, val = s.partition("=")
    if kind in ("open_file", "save_file") and val not in ("cancel", "ok", ""):
        return {"kind": kind, "path": dialog_path(ns, val)}
    return {"kind": kind, "answer": val}


def _quad(s):
    v = [int(x) for x in s.split(",")]
    if len(v) != 4:
        raise argparse.ArgumentTypeError("want x,y,w,h")
    return tuple(v)


def main(argv=None):
    ap = argparse.ArgumentParser(description="Drive a debug Newtpad over its pipe.")
    ap.add_argument("--ns", default=os.environ.get("NEWTPAD_DRIVE_NS", DEFAULT_NS), help="namespace (default %(default)s)")
    sub = ap.add_subparsers(dest="cmd", required=True)

    p = sub.add_parser("start", help="launch a driven instance (a copy of build\\newtpad.exe)")
    p.add_argument("files", nargs="*")
    p.add_argument("--hidden", action="store_true", help="never show the window (screenshots still work)")
    p.add_argument("--pos", default=None, help="X,Y of a visible window (default %s)" % DEFAULT_POS)
    p.add_argument("--size", default=None, help="W,H at 96 DPI (default 1280,720)")
    p.add_argument("--exe", default=DEFAULT_EXE)
    p.add_argument("--session", default=None, help="session dir (default scratch)")
    p.add_argument("--fresh", action="store_true", help="wipe the scratch session first")
    p.add_argument("--idle-exit", type=int, default=900)
    p.add_argument("--parent-pid", type=int, default=None)
    p.add_argument("--system-theme", default=None, choices=["light", "dark"], help="Windows' app mode as Follow Windows sees it (default dark)")

    p = sub.add_parser("stop", help="quit the instance (hot-exit into scratch); kill it if it hangs")
    p.add_argument("--kill", action="store_true")

    p = sub.add_parser("send", help="send a raw JSON request")
    p.add_argument("json")

    p = sub.add_parser("key", help="a chord, e.g. ctrl+shift+l, alt+f4, ctrl+end")
    p.add_argument("chord")
    p.add_argument("--repeat", type=int, default=1)
    p.add_argument("--burst", action="store_true", help="all repeats in one frame")
    p.add_argument("--shot", default=None, help="PNG of the frame that drew the last step")

    p = sub.add_parser("type", help="type text (US layout; others go as WM_CHAR)")
    p.add_argument("text", nargs="?")
    p.add_argument("--file", default=None)
    p.add_argument("--burst", action="store_true")
    p.add_argument("--shot", default=None, help="PNG of the frame that drew the last step")

    p = sub.add_parser("mods", help="hold or release modifiers across commands")
    p.add_argument("--down", default="")
    p.add_argument("--up", default="")

    p = sub.add_parser("focus", help="simulate activation / deactivation")
    p.add_argument("active", choices=["on", "off"])

    p = sub.add_parser("state", help="dump state as JSON")
    p.add_argument("--sections", default=None, help="comma list: window,tabs,doc,overlay,status,notice,settings,jobs,filter,question")

    p = sub.add_parser("shot", help="screenshot to PNG")
    p.add_argument("out")
    p.add_argument("--region", type=_quad, default=None, help="x,y,w,h crop")
    p.add_argument("--zoom", type=int, default=1, choices=[1, 2, 3, 4])
    p.add_argument("--scale", type=float, default=1.0, choices=[1.0, 0.5])

    p = sub.add_parser("mouse", help="move / press / release / click / drag / wheel through the real frame loop")
    p.add_argument("op", choices=["move", "press", "release", "click", "drag", "wheel"])
    p.add_argument("--x", type=int, default=None)
    p.add_argument("--y", type=int, default=None)
    p.add_argument("--on", default=None, help="a widget name from `layout` (its rect's centre)")
    p.add_argument("--button", default="left", choices=["left", "right", "middle"])
    p.add_argument("--clicks", type=int, default=1, choices=[1, 2, 3])
    p.add_argument("--hold", type=int, default=None, help="click: frames the button stays down after the press frame (default 1, like a real mouse)")
    p.add_argument("--same-frame", action="store_true", help="click: the old shape, released before the very next frame (--hold 0)")
    p.add_argument("--mods", default="", help="comma list held for click/drag/wheel: ctrl,shift,alt")
    p.add_argument("--to", default=None, help="drag destination X,Y")
    p.add_argument("--to-on", default=None, help="drag destination widget name")
    p.add_argument("--steps", type=int, default=8)
    p.add_argument("--dy", type=int, default=0, help="wheel notches, + = up")
    p.add_argument("--dx", type=int, default=0, help="wheel tilt notches, + = right")
    p.add_argument("--shot", default=None, help="PNG of the frame that drew the last step")

    p = sub.add_parser("layout", help="named widget rects from the real producers")
    p.add_argument("--name", default=None)

    sub.add_parser("preview", help="the preview's block tree from the real layout pass (tools/obsidian-ref)")

    p = sub.add_parser("clipboard", help="the instance's VIRTUAL clipboard (the real one is never touched)")
    p.add_argument("op", choices=["get", "set"])
    p.add_argument("text", nargs="?", default="")

    p = sub.add_parser("dialog", help="queue answers for the next modal dialogs")
    p.add_argument("entries", nargs="*", help="kind=answer or kind=path, e.g. confirm_discard=discard save_file=C:\\x.txt")
    p.add_argument("--clear", action="store_true")

    p = sub.add_parser("answer", help="answer the in-app question shown: a role or a button index")
    p.add_argument("which", help="primary | other | cancel | 0..2")

    p = sub.add_parser("system-theme", help="flip Windows' light/dark app mode as the instance sees it (WM_SETTINGCHANGE)")
    p.add_argument("mode", choices=["light", "dark"])

    p = sub.add_parser("clock", help="advance the virtual clock (autosave, notices, caret)")
    p.add_argument("advance_ms", type=int)

    p = sub.add_parser("wait", help="frames N | ms N (virtual clock moves too) | idle")
    p.add_argument("form", choices=["frames", "ms", "idle"])
    p.add_argument("n", nargs="?", type=int, default=None, help="N, or the idle timeout in ms (default 5000)")

    sub.add_parser("kill-all", help="terminate every driven newtpad.exe under the scratch root")
    sub.add_parser("list", help="driven processes still running")

    a = ap.parse_args(argv)
    try:
        if a.cmd == "start":
            r = start(a.ns, a.files, a.hidden, a.pos, a.size, a.exe, a.session, a.fresh, a.idle_exit, a.parent_pid, system_theme=a.system_theme)
        elif a.cmd == "stop":
            r = stop(a.ns, a.kill)
        elif a.cmd == "send":
            r = request(a.ns, json.loads(a.json))
        elif a.cmd == "key":
            r = _with_shot(send(a.ns, "key", chord=a.chord, repeat=a.repeat, burst=a.burst, shot=bool(a.shot)), a.shot)
        elif a.cmd == "type":
            if a.file:
                r = send(a.ns, "type", file=os.path.abspath(a.file), burst=a.burst, shot=bool(a.shot))
            else:
                r = send(a.ns, "type", text=a.text or "", burst=a.burst, shot=bool(a.shot))
            r = _with_shot(r, a.shot)
        elif a.cmd == "mods":
            sp = lambda s: [x for x in s.split(",") if x]
            r = send(a.ns, "mods", down=sp(a.down), up=sp(a.up))
        elif a.cmd == "focus":
            r = send(a.ns, "focus", active=a.active == "on")
        elif a.cmd == "state":
            kw = {"sections": a.sections.split(",")} if a.sections else {}
            r = send(a.ns, "state", **kw)
        elif a.cmd == "shot":
            r = shot(a.ns, a.out, a.region, a.zoom, a.scale)
        elif a.cmd == "mouse":
            kw = mouse_args(a.op, x=a.x, y=a.y, on=a.on, button=a.button, clicks=a.clicks,
                            mods=[m for m in a.mods.split(",") if m], to=a.to, to_on=a.to_on,
                            steps=a.steps, dy=a.dy, dx=a.dx,
                            hold=0 if a.same_frame else a.hold)
            if a.op != "click" and "hold" in kw:
                raise DriveError("--hold / --same-frame apply to click only")
            r = _with_shot(send(a.ns, "mouse", shot=bool(a.shot), **kw), a.shot)
        elif a.cmd == "layout":
            r = send(a.ns, "layout", **({"name": a.name} if a.name else {}))
        elif a.cmd == "preview":
            r = send(a.ns, "preview")
        elif a.cmd == "clipboard":
            r = send(a.ns, "clipboard", op=a.op, **({"text": a.text} if a.op == "set" else {}))
        elif a.cmd == "dialog":
            r = send(a.ns, "dialog", clear=a.clear, queue=[dialog_entry(e, a.ns) for e in a.entries])
        elif a.cmd == "answer":
            r = send(a.ns, "answer", **({"button": int(a.which)} if a.which.isdigit() else {"role": a.which}))
        elif a.cmd == "system-theme":
            r = send(a.ns, "system_theme", light=(a.mode == "light"))
        elif a.cmd == "clock":
            r = send(a.ns, "clock", advance_ms=a.advance_ms)
        elif a.cmd == "wait":
            if a.form == "idle":
                r = send(a.ns, "wait", until="idle", timeout_ms=a.n or 5000)
            else:
                r = send(a.ns, "wait", **{a.form: a.n if a.n is not None else 1})
        elif a.cmd == "kill-all":
            r = kill_all()
        elif a.cmd == "list":
            r = {"ok": True, "running": [{"pid": p, "exe": x} for p, x in driven_processes()]}
        else:
            raise DriveError("unknown command")
    except DriveError as e:
        print(json.dumps({"ok": False, "error": {"code": "client", "message": str(e)}}))
        return 1
    print(json.dumps(r, indent=1, ensure_ascii=False))
    return 0 if r.get("ok", False) else 1


if __name__ == "__main__":
    sys.exit(main())
