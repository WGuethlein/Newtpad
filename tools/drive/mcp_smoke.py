"""Smoke test for newtpad_mcp.py: start the server as a child process, pipe it
initialize, tools/list and a start / type / screenshot / stop sequence over stdio,
and validate every reply's shape and the PNG's magic. Standard library only. The
Newtpad instance it starts is HIDDEN.

    python tools/drive/mcp_smoke.py
"""

import base64
import json
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
SERVER = os.path.join(HERE, "newtpad_mcp.py")
EXPECTED_TOOLS = {"newtpad_start", "newtpad_stop", "newtpad_key", "newtpad_type", "newtpad_mouse",
                  "newtpad_state", "newtpad_layout", "newtpad_screenshot", "newtpad_wait",
                  "newtpad_clipboard", "newtpad_dialog"}
BAD = [0]


def check(cond, label):
    if not cond:
        BAD[0] += 1
    print("  %-4s %s" % ("ok" if cond else "FAIL", label))
    return cond


class Client:
    def __init__(self):
        self.p = subprocess.Popen([sys.executable, SERVER], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                  stderr=subprocess.PIPE, cwd=os.path.dirname(os.path.dirname(HERE)))
        self.next = 0

    def send(self, method, params=None, note=False):
        msg = {"jsonrpc": "2.0", "method": method}
        if params is not None:
            msg["params"] = params
        if not note:
            self.next += 1
            msg["id"] = self.next
        self.p.stdin.write((json.dumps(msg) + "\n").encode("utf-8"))
        self.p.stdin.flush()
        if note:
            return None
        line = self.p.stdout.readline()
        if not line:
            raise RuntimeError("the server closed stdout; stderr:\n%s" % self.p.stderr.read().decode("utf-8", "replace"))
        rep = json.loads(line.decode("utf-8"))
        check(rep.get("jsonrpc") == "2.0" and rep.get("id") == msg["id"], "%s: a JSON-RPC 2.0 reply with id %d" % (method, msg["id"]))
        return rep

    def call(self, tool, **args):
        rep = self.send("tools/call", {"name": tool, "arguments": args})
        res = rep.get("result", {})
        check(isinstance(res.get("content"), list) and len(res["content"]) >= 1 and "isError" in res,
              "%s: result has content[] and isError" % tool)
        return res

    def close(self):
        self.p.stdin.close()
        try:
            self.p.wait(10)
        except subprocess.TimeoutExpired:
            self.p.kill()


def text_json(res):
    for c in res["content"]:
        if c.get("type") == "text":
            return json.loads(c["text"])
    return {}


def main():
    print("-- MCP server smoke test (stdio, JSON-RPC 2.0) --")
    c = Client()
    ns = "mcpsmoke-%d" % os.getpid()
    try:
        rep = c.send("initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                                    "clientInfo": {"name": "mcp_smoke", "version": "1"}})
        r = rep.get("result", {})
        check(r.get("protocolVersion") == "2025-06-18" and "tools" in r.get("capabilities", {}) and r.get("serverInfo", {}).get("name"),
              "initialize: protocolVersion, capabilities.tools, serverInfo")
        c.send("notifications/initialized", note=True)
        rep = c.send("tools/list")
        tools = rep.get("result", {}).get("tools", [])
        names = {t["name"] for t in tools}
        check(names == EXPECTED_TOOLS, "tools/list: exactly the eleven tools (missing %s, extra %s)" % (sorted(EXPECTED_TOOLS - names), sorted(names - EXPECTED_TOOLS)))
        check(all(t.get("inputSchema", {}).get("type") == "object" and t.get("description") for t in tools), "every tool has a description and an object inputSchema")
        rep = c.send("no/such/method")
        check(rep.get("error", {}).get("code") == -32601, "an unknown method is error -32601")

        res = c.call("newtpad_start", ns=ns)
        hello = text_json(res)
        check(not res["isError"] and hello.get("ok") and hello.get("window", {}).get("hidden") is True and hello["window"]["visible"] is False,
              "newtpad_start: ok, and the window is hidden and not visible")
        res = c.call("newtpad_type", ns=ns, text="hello mcp", burst=True)
        check(not res["isError"] and text_json(res).get("ok"), "newtpad_type: ok")
        res = c.call("newtpad_state", ns=ns, sections=["doc"])
        st = text_json(res)
        check(st.get("doc", {}).get("bytes") == 9, "newtpad_state: the typed text is in the document (%r bytes)" % st.get("doc", {}).get("bytes"))
        res = c.call("newtpad_layout", ns=ns, name="editor")
        lay = text_json(res)
        check(len(lay.get("widgets", [])) == 1, "newtpad_layout name=editor: one widget")
        res = c.call("newtpad_mouse", ns=ns, op="click", on="editor")
        check(not res["isError"] and text_json(res).get("target") == "editor", "newtpad_mouse: a click on a named widget")
        res = c.call("newtpad_screenshot", ns=ns)
        imgs = [x for x in res["content"] if x.get("type") == "image"]
        png = base64.b64decode(imgs[0]["data"]) if imgs else b""
        check(len(imgs) == 1 and imgs[0].get("mimeType") == "image/png", "newtpad_screenshot: one image content block, image/png")
        check(png[:8] == b"\x89PNG\r\n\x1a\n" and len(png) > 1000, "...whose data is a PNG (magic ok, %d bytes)" % len(png))
        res = c.call("newtpad_clipboard", ns=ns, op="get")
        check(not res["isError"], "newtpad_clipboard get: ok")
        res = c.call("newtpad_mouse", ns=ns, op="click", on="caption.max")
        check(res["isError"] and "refused_nonclient" in res["content"][0]["text"], "a refused press is a tool result with isError")

        # The file boundary. A queued save_file answer is where a driven Save As
        # WRITES, and an open_file answer is a file a driven Ctrl+S then writes in
        # place -- so neither may leave the instance's scratch directory. Queuing
        # is refused; no dialog is raised and nothing is written either way.
        outside = os.path.join(os.path.dirname(os.path.dirname(HERE)), "mcp-smoke-must-not-exist.txt")
        for kind in ("save_file", "open_file"):
            res = c.call("newtpad_dialog", ns=ns, queue=[{"kind": kind, "path": outside}])
            check(res["isError"] and "refusing dialog path" in res["content"][0]["text"],
                  "newtpad_dialog: a %s path outside the instance's scratch is refused (%s)" % (kind, res["content"][0]["text"][:90]))
            res = c.call("newtpad_dialog", ns=ns, queue=[{"kind": kind, "path": "..\\..\\..\\escape.txt"}])
            check(res["isError"], "newtpad_dialog: a relative %s path that climbs out is refused too" % kind)
        res = c.call("newtpad_dialog", ns=ns, queue=[{"kind": "save_file", "path": "copy.txt"}])
        check(not res["isError"], "newtpad_dialog: a relative save_file path lands in the instance's files dir")
        res = c.call("newtpad_dialog", ns=ns, clear=True)
        check(not os.path.exists(outside), "...and nothing was written outside scratch")
        res = c.call("newtpad_start", ns=ns + "-x", files=[HERE])
        check(res["isError"] and "not a file" in res["content"][0]["text"], "newtpad_start: files must be regular files (a directory is refused)")

        res = c.call("newtpad_stop", ns=ns)
        stp = text_json(res)
        check(stp.get("exited") is True, "newtpad_stop: the instance exited")
    finally:
        c.close()
        sys.path.insert(0, HERE)
        import newtpad_drive as nd
        left = [p for p, x in nd.driven_processes() if ns in x]
        for p in left:
            nd._terminate(p)
        check(not left, "no smoke-test instance left running")

    # Closing the server's stdin WITHOUT newtpad_stop: the server exits and takes
    # its instance with it (it kills what it started; --parent-pid is the second
    # line), so a client that crashes leaves nothing behind.
    c = Client()
    ns2 = ns + "-eof"
    pid = None
    try:
        c.send("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "mcp_smoke", "version": "1"}})
        res = c.call("newtpad_start", ns=ns2)
        pid = text_json(res).get("pid")
        check(not res["isError"] and pid, "a second server started an instance (pid %r)" % pid)
    finally:
        c.close()
    import time
    deadline = time.monotonic() + 10
    while pid and nd._pid_alive(pid) and time.monotonic() < deadline:
        time.sleep(0.1)
    alive = bool(pid) and nd._pid_alive(pid)
    check(c.p.returncode is not None and not alive,
          "stdin closed: the server exited (code %r) and its instance is gone (alive %r)" % (c.p.returncode, alive))
    if alive:
        nd._terminate(pid)
    print("mcp_smoke: %s" % ("all ok" if BAD[0] == 0 else "FAIL -- %d failure(s)" % BAD[0]))
    return 1 if BAD[0] else 0


if __name__ == "__main__":
    sys.exit(main())
