"""MCP server for Newtpad's live driver (T7, server part). Standard library only.

JSON-RPC 2.0 over stdio, one message per line, as the Model Context Protocol's
stdio transport specifies. Every tool is a thin wrapper over newtpad_drive.py, so
the safety rules are that file's: only a DEBUG exe from this repo's build\\ is
driven, always a copy in scratch, NEWTPAD_SESSION_DIR always scratch, and the
instance is HIDDEN unless a caller passes hidden:false. Registered for this repo
in .mcp.json; run by hand with

    python tools/drive/newtpad_mcp.py

and nothing but protocol messages ever goes to stdout (diagnostics go to stderr).
"""

import base64
import json
import os
import sys
import tempfile
import traceback

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import newtpad_drive as nd  # noqa: E402

PROTOCOL_VERSION = "2025-06-18"
SERVER_INFO = {"name": "newtpad-drive", "version": "1"}
DEFAULT_NS = os.environ.get("NEWTPAD_MCP_NS", "mcp")


def _obj(props, required=()):
    s = {"type": "object", "properties": props, "additionalProperties": False}
    if required:
        s["required"] = list(required)
    return s


NS = {"type": "string", "description": "instance namespace, [a-z0-9-]{1,32} (default %s)" % DEFAULT_NS}
SECTIONS = ["window", "tabs", "doc", "overlay", "status", "notice", "settings", "jobs", "question"]

TOOLS = [
    {"name": "newtpad_start",
     "description": "Launch a driven Newtpad (a copy of the repo's debug build) with a scratch session. HIDDEN by default: nothing appears on screen. Files are copied into scratch; the originals are never edited.",
     "inputSchema": _obj({"ns": NS,
                          "files": {"type": "array", "items": {"type": "string"}},
                          "hidden": {"type": "boolean", "default": True},
                          "size": {"type": "string", "description": "W,H at 96 DPI, e.g. 1280,720"},
                          "fresh": {"type": "boolean", "default": True, "description": "wipe the scratch session first"}})},
    {"name": "newtpad_stop",
     "description": "Quit the instance (hot-exit into scratch), killing it if it does not exit.",
     "inputSchema": _obj({"ns": NS, "kill": {"type": "boolean", "default": False}})},
    {"name": "newtpad_key",
     "description": "Press a chord through the real frame loop, e.g. ctrl+s, ctrl+shift+l, alt+z, esc, enter. Reports the commands it dispatched.",
     "inputSchema": _obj({"ns": NS, "chord": {"type": "string"},
                          "repeat": {"type": "integer", "minimum": 1, "maximum": 1000, "default": 1},
                          "burst": {"type": "boolean", "default": False}}, ["chord"])},
    {"name": "newtpad_type",
     "description": "Type text (one character per frame unless burst).",
     "inputSchema": _obj({"ns": NS, "text": {"type": "string"}, "burst": {"type": "boolean", "default": False}}, ["text"])},
    {"name": "newtpad_mouse",
     "description": "Mouse through the real frame loop: op move|press|release|click|drag|wheel at x/y (client px) or on a widget name from newtpad_layout. click takes clicks 1-3 and hold (frames the button stays down after the press frame; default 1, like a real mouse; 0 = released before the next frame); drag takes to [x,y] or to_on and steps; wheel takes dy (+ = up) / dx; click/drag/wheel take mods. Caption and border presses are refused.",
     "inputSchema": _obj({"ns": NS,
                          "op": {"type": "string", "enum": ["move", "press", "release", "click", "drag", "wheel"]},
                          "x": {"type": "integer"}, "y": {"type": "integer"},
                          "on": {"type": "string"},
                          "button": {"type": "string", "enum": ["left", "right", "middle"]},
                          "clicks": {"type": "integer", "minimum": 1, "maximum": 3},
                          "hold": {"type": "integer", "minimum": 0, "maximum": 120},
                          "mods": {"type": "array", "items": {"type": "string", "enum": ["ctrl", "shift", "alt"]}},
                          "to": {"type": "array", "items": {"type": "integer"}, "minItems": 2, "maxItems": 2},
                          "to_on": {"type": "string"},
                          "steps": {"type": "integer", "minimum": 1, "maximum": 200},
                          "dy": {"type": "integer"}, "dx": {"type": "integer"}}, ["op"])},
    {"name": "newtpad_state",
     "description": "The state dump: window, tabs, doc (caret, selection, view), overlay (menu, palette, find), status bar, notice, settings, jobs.",
     "inputSchema": _obj({"ns": NS, "sections": {"type": "array", "items": {"type": "string", "enum": SECTIONS}}})},
    {"name": "newtpad_layout",
     "description": "Named widget rects (client px) from the producers the frame hit-tests against, each with its click effect, plus the widgets deliberately not exposed and why.",
     "inputSchema": _obj({"ns": NS, "name": {"type": "string"}})},
    {"name": "newtpad_screenshot",
     "description": "The frame the instance last presented, as a PNG image.",
     "inputSchema": _obj({"ns": NS,
                          "region": {"type": "array", "items": {"type": "integer"}, "minItems": 4, "maxItems": 4, "description": "x,y,w,h crop"},
                          "zoom": {"type": "integer", "enum": [1, 2, 3, 4]},
                          "scale": {"type": "number", "enum": [1.0, 0.5]}})},
    {"name": "newtpad_wait",
     "description": "Wait: exactly one of frames N, ms N (the virtual clock moves by N), or idle (with timeout_ms).",
     "inputSchema": _obj({"ns": NS, "frames": {"type": "integer"}, "ms": {"type": "integer"},
                          "idle": {"type": "boolean"}, "timeout_ms": {"type": "integer"}})},
    {"name": "newtpad_clipboard",
     "description": "The instance's VIRTUAL clipboard (the real one is never touched): op get, or op set with text.",
     "inputSchema": _obj({"ns": NS, "op": {"type": "string", "enum": ["get", "set"]}, "text": {"type": "string"}}, ["op"])},
    {"name": "newtpad_dialog",
     "description": "Queue answers for the next modal dialogs, e.g. [{kind: confirm_discard, answer: discard}] or [{kind: save_file, path: C:\\\\x.txt}]; clear drops the queue. With nothing queued a dialog gets its safe default.",
     "inputSchema": _obj({"ns": NS, "queue": {"type": "array", "items": {"type": "object"}},
                          "clear": {"type": "boolean", "default": False}})},
]


class ToolError(Exception):
    pass


def _ns(args):
    ns = args.get("ns") or DEFAULT_NS
    if not _ns_ok(ns):
        raise ToolError("bad namespace %r" % ns)
    return ns


def _ns_ok(ns):
    return 0 < len(ns) <= 32 and all(c.isdigit() or ("a" <= c <= "z") or c == "-" for c in ns)


def _pick(args, *keys):
    return {k: args[k] for k in keys if k in args}


def _text(obj):
    return {"content": [{"type": "text", "text": json.dumps(obj, ensure_ascii=False)}],
            "isError": not obj.get("ok", True)}


# Every namespace this server started, so they can be killed when it exits (stdin
# closed). Belt and braces: each instance also gets --parent-pid, and exits by
# itself when this process is gone.
STARTED = set()


def _files(args):
    """`files` for newtpad_start: existing regular files, which start() COPIES into
    the instance's scratch directory -- the driven instance never sees the original
    path, so nothing it saves can land on it."""
    files = args.get("files", [])
    if not isinstance(files, list) or not all(isinstance(f, str) for f in files):
        raise ToolError("files must be a list of paths")
    for f in files:
        if not os.path.isfile(f):
            raise ToolError("not a file: %r" % f)
    return files


def cleanup():
    """Kill every instance this server started (the server is going away)."""
    for ns in sorted(STARTED):
        try:
            nd.stop(ns, kill=True)
        except Exception:  # best effort: --parent-pid is the second line
            traceback.print_exc(file=sys.stderr)
    STARTED.clear()


def call_tool(name, args):
    if name == "newtpad_start":
        ns = _ns(args)
        files = _files(args)
        STARTED.add(ns)
        hello = nd.start(ns, files=files, hidden=args.get("hidden", True),
                         size=args.get("size"), fresh=args.get("fresh", True), parent_pid=os.getpid())
        return _text(hello)
    if name == "newtpad_stop":
        return _text(nd.stop(_ns(args), kill=bool(args.get("kill", False))))
    if name == "newtpad_key":
        return _text(nd.send(_ns(args), "key", **_pick(args, "chord", "repeat", "burst")))
    if name == "newtpad_type":
        return _text(nd.send(_ns(args), "type", **_pick(args, "text", "burst")))
    if name == "newtpad_mouse":
        kw = _pick(args, "op", "x", "y", "on", "button", "clicks", "hold", "mods", "to", "to_on", "steps", "dy", "dx")
        return _text(nd.send(_ns(args), "mouse", **kw))
    if name == "newtpad_state":
        return _text(nd.send(_ns(args), "state", **_pick(args, "sections")))
    if name == "newtpad_layout":
        return _text(nd.send(_ns(args), "layout", **_pick(args, "name")))
    if name == "newtpad_screenshot":
        ns = _ns(args)
        fd, path = tempfile.mkstemp(prefix="newtpad-mcp-", suffix=".png")
        os.close(fd)
        try:
            rep = nd.shot(ns, path, tuple(args["region"]) if "region" in args else None,
                          int(args.get("zoom", 1)), float(args.get("scale", 1.0)))
            if not rep.get("ok"):
                return _text(rep)
            with open(path, "rb") as f:
                data = f.read()
        finally:
            try:
                os.remove(path)
            except OSError:
                pass
        meta = {"ok": True, "frame": rep.get("frame"), "w": rep.get("png_w"), "h": rep.get("png_h")}
        return {"content": [{"type": "image", "data": base64.b64encode(data).decode("ascii"), "mimeType": "image/png"},
                            {"type": "text", "text": json.dumps(meta)}], "isError": False}
    if name == "newtpad_wait":
        ns = _ns(args)
        if args.get("idle"):
            return _text(nd.send(ns, "wait", until="idle", timeout_ms=int(args.get("timeout_ms", 5000))))
        return _text(nd.send(ns, "wait", **_pick(args, "frames", "ms")))
    if name == "newtpad_clipboard":
        return _text(nd.send(_ns(args), "clipboard", **_pick(args, "op", "text")))
    if name == "newtpad_dialog":
        ns = _ns(args)
        q = []
        for e in args.get("queue", []):
            e = dict(e)
            if "path" in e:
                # Only inside this instance's scratch directory: a driven Save As
                # writes wherever this says (nd.dialog_path has the reasoning).
                e["path"] = nd.dialog_path(ns, str(e["path"]))
            q.append(e)
        return _text(nd.send(ns, "dialog", clear=bool(args.get("clear", False)), queue=q))
    raise ToolError("unknown tool %r" % name)


def handle(msg):
    """One request -> one response object, or None for a notification."""
    mid = msg.get("id")
    method = msg.get("method")
    is_note = "id" not in msg

    def ok(result):
        return None if is_note else {"jsonrpc": "2.0", "id": mid, "result": result}

    def err(code, text):
        return None if is_note else {"jsonrpc": "2.0", "id": mid, "error": {"code": code, "message": text}}

    if method == "initialize":
        want = (msg.get("params") or {}).get("protocolVersion") or PROTOCOL_VERSION
        return ok({"protocolVersion": want if isinstance(want, str) else PROTOCOL_VERSION,
                   "capabilities": {"tools": {"listChanged": False}},
                   "serverInfo": SERVER_INFO,
                   "instructions": "Drive a hidden debug Newtpad. newtpad_start first; newtpad_layout names the clickable widgets; newtpad_stop when done."})
    if method in ("notifications/initialized", "notifications/cancelled"):
        return None
    if method == "ping":
        return ok({})
    if method == "tools/list":
        return ok({"tools": TOOLS})
    if method == "tools/call":
        p = msg.get("params") or {}
        name, args = p.get("name"), p.get("arguments") or {}
        if name not in {t["name"] for t in TOOLS}:
            return err(-32602, "unknown tool %r" % name)
        try:
            return ok(call_tool(name, args))
        except (nd.DriveError, ToolError, OSError, ValueError, KeyError, TypeError) as e:
            # A tool that failed is a RESULT with isError, so the model sees why.
            return ok({"content": [{"type": "text", "text": "%s: %s" % (type(e).__name__, e)}], "isError": True})
    if method is None:
        return err(-32600, "invalid request")
    return err(-32601, "method not found: %s" % method)


def serve(inp=None, out=None):
    inp = inp or sys.stdin.buffer
    out = out or sys.stdout.buffer
    for raw in inp:
        line = raw.strip()
        if not line:
            continue
        try:
            msg = json.loads(line.decode("utf-8"))
        except ValueError as e:
            resp = {"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": "parse error: %s" % e}}
        else:
            try:
                if isinstance(msg, list):
                    resp = [r for r in (handle(m) for m in msg) if r is not None] or None
                else:
                    resp = handle(msg)
            except Exception as e:  # never die on one bad message
                traceback.print_exc(file=sys.stderr)
                resp = {"jsonrpc": "2.0", "id": msg.get("id") if isinstance(msg, dict) else None,
                        "error": {"code": -32603, "message": "internal error: %s" % e}}
        if resp is not None:
            out.write((json.dumps(resp, ensure_ascii=False) + "\n").encode("utf-8"))
            out.flush()


if __name__ == "__main__":
    try:
        serve()
    finally:
        cleanup()
