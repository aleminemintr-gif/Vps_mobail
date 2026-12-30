#!/usr/bin/env python3
"""vps_mobail MCP server: a thin skin over the HTTP API.

Any agent that speaks MCP can drive the machine with tools instead of shell.
The API stays the single source of truth; this file only maps tool calls to it.
"""
import base64, json, os, sys, urllib.error, urllib.request

API = os.environ.get("VPS_MOBAIL_API", "http://127.0.0.1:8787")
TOKEN = os.environ.get("VPS_MOBAIL_TOKEN", "")


def call(method, path, body=None, raw=False, lines=100):
    url = API.rstrip("/") + path
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method)
    req.add_header("Authorization", "Bearer " + TOKEN)
    if data:
        req.add_header("Content-Type", "application/json")
    req.add_header("X-Lines", str(lines))
    try:
        with urllib.request.urlopen(req, timeout=120) as r:
            payload = r.read()
            if raw:
                return payload, r.headers.get("Content-Type", "")
            return json.loads(payload or b"{}"), r.headers.get("Content-Type", "")
    except urllib.error.HTTPError as e:
        detail = e.read().decode(errors="replace")
        raise RuntimeError(f"API {method} {path} -> {e.code}: {detail[:500]}")


TOOLS = [
    {"name": "health", "description": "Machine health: load, free RAM, free disk, Waydroid session state, how many instances run.",
     "inputSchema": {"type": "object", "properties": {}}},
    {"name": "list_apps", "description": "List program definitions available on this machine (X11 programs and Android packages).",
     "inputSchema": {"type": "object", "properties": {}}},
    {"name": "list_instances", "description": "List instances with their id, program, running state, display, ports and RSS in MB.",
     "inputSchema": {"type": "object", "properties": {}}},
    {"name": "create_instance", "description": "Create an instance of a program. Each instance gets its own display, data dir and log, so two instances of the same program never share state. Does not start it.",
     "inputSchema": {"type": "object", "properties": {"program": {"type": "string", "description": "Program id from list_apps"},
                                                      "id": {"type": "string", "description": "Optional instance id (letters, digits, . _ -)"}},
                     "required": ["program"]}},
    {"name": "start_instance", "description": "Start an instance: own Xvfb display, VNC and noVNC port, then the program itself.",
     "inputSchema": {"type": "object", "properties": {"id": {"type": "string"}}, "required": ["id"]}},
    {"name": "stop_instance", "description": "Stop an instance and everything it started. Files and data are kept.",
     "inputSchema": {"type": "object", "properties": {"id": {"type": "string"}}, "required": ["id"]}},
    {"name": "restart_instance", "description": "Stop then start one instance.",
     "inputSchema": {"type": "object", "properties": {"id": {"type": "string"}}, "required": ["id"]}},
    {"name": "delete_instance", "description": "Delete an instance and its data dir. Irreversible.",
     "inputSchema": {"type": "object", "properties": {"id": {"type": "string"}}, "required": ["id"]}},
    {"name": "screenshot", "description": "Take a PNG screenshot of one instance's screen and return it inline.",
     "inputSchema": {"type": "object", "properties": {"id": {"type": "string"}}, "required": ["id"]}},
    {"name": "click", "description": "Click at pixel x,y on one instance's screen.",
     "inputSchema": {"type": "object", "properties": {"id": {"type": "string"}, "x": {"type": "integer"}, "y": {"type": "integer"},
                                                      "button": {"type": "integer", "description": "1 left, 2 middle, 3 right"}},
                     "required": ["id", "x", "y"]}},
    {"name": "type_text", "description": "Type text into the focused window of one instance.",
     "inputSchema": {"type": "object", "properties": {"id": {"type": "string"}, "text": {"type": "string"}},
                     "required": ["id", "text"]}},
    {"name": "press_key", "description": "Press a key or combo on one instance, e.g. Return, ctrl+l, alt+F4.",
     "inputSchema": {"type": "object", "properties": {"id": {"type": "string"}, "keys": {"type": "string"}},
                     "required": ["id", "keys"]}},
    {"name": "get_logs", "description": "Read the tail of one instance's log file.",
     "inputSchema": {"type": "object", "properties": {"id": {"type": "string"}, "lines": {"type": "integer"}},
                     "required": ["id"]}},
]


def text(s):
    return {"content": [{"type": "text", "text": s}]}


def run_tool(name, args):
    if name == "health":
        d, _ = call("GET", "/health")
        return text(json.dumps(d, indent=2))
    if name == "list_apps":
        d, _ = call("GET", "/apps")
        return text(json.dumps(d, indent=2))
    if name == "list_instances":
        d, _ = call("GET", "/instances")
        return text(json.dumps(d, indent=2))
    if name == "create_instance":
        d, _ = call("POST", "/instances", {"program": args["program"], "id": args.get("id")})
        return text(json.dumps(d, indent=2))
    if name in ("start_instance", "stop_instance", "restart_instance"):
        verb = name.split("_")[0]
        d, _ = call("POST", f"/instances/{args['id']}/{verb}")
        return text(json.dumps(d, indent=2))
    if name == "delete_instance":
        d, _ = call("DELETE", f"/instances/{args['id']}")
        return text(json.dumps(d, indent=2))
    if name == "screenshot":
        png, ctype = call("GET", f"/instances/{args['id']}/screenshot", raw=True)
        return {"content": [{"type": "image", "data": base64.b64encode(png).decode(), "mimeType": "image/png"}]}
    if name == "click":
        d, _ = call("POST", f"/instances/{args['id']}/click",
                    {"x": args["x"], "y": args["y"], "button": args.get("button", 1)})
        return text(json.dumps(d))
    if name == "type_text":
        d, _ = call("POST", f"/instances/{args['id']}/type", {"text": args["text"]})
        return text(json.dumps(d))
    if name == "press_key":
        d, _ = call("POST", f"/instances/{args['id']}/key", {"keys": args["keys"]})
        return text(json.dumps(d))
    if name == "get_logs":
        d, _ = call("GET", f"/instances/{args['id']}/logs", lines=args.get("lines", 100))
        return text(d.get("log", ""))
    raise RuntimeError("unknown tool " + name)


def handle(msg):
    mid = msg.get("id")
    method = msg.get("method")
    if method == "initialize":
        return {"jsonrpc": "2.0", "id": mid, "result": {
            "protocolVersion": msg.get("params", {}).get("protocolVersion", "2024-11-05"),
            "capabilities": {"tools": {"listChanged": False}},
            "serverInfo": {"name": "vps_mobail", "version": "1.0.0"}}}
    if method == "notifications/initialized":
        return None
    if method == "tools/list":
        return {"jsonrpc": "2.0", "id": mid, "result": {"tools": TOOLS}}
    if method == "tools/call":
        p = msg.get("params", {})
        try:
            return {"jsonrpc": "2.0", "id": mid, "result": run_tool(p.get("name"), p.get("arguments") or {})}
        except Exception as e:
            return {"jsonrpc": "2.0", "id": mid,
                    "result": {"content": [{"type": "text", "text": f"error: {e}"}], "isError": True}}
    if method == "ping":
        return {"jsonrpc": "2.0", "id": mid, "result": {}}
    return {"jsonrpc": "2.0", "id": mid, "error": {"code": -32601, "message": "method not found: %s" % method}}


def main():
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            msg = json.loads(line)
        except Exception:
            continue
        out = handle(msg)
        if out is not None:
            sys.stdout.write(json.dumps(out) + "\n")
            sys.stdout.flush()


if __name__ == "__main__":
    main()
