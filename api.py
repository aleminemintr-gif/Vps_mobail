#!/usr/bin/env python3
"""vps_mobail API - run GUI programs and Android apps headless on a server.

One process, stdlib only. Every instance owns its display, data dir and log.
The API is the single source of truth; mcp.py is a thin client over it.
"""
import argparse, hashlib, json, os, re, shutil, signal, socket, subprocess, sys, time, threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ROOT = os.environ.get("VPS_MOBAIL_ROOT", "/var/lib/vps_mobail")
CONF = os.environ.get("VPS_MOBAIL_CONF", "/etc/vps_mobail")
APPS = os.path.join(CONF, "apps.json")
TOKENS = os.path.join(CONF, "tokens.json")
LOG = os.environ.get("VPS_MOBAIL_LOG", "/var/log/vps_mobail/api.log")
LOG_DIR = os.path.dirname(LOG)
INST = os.path.join(ROOT, "instances")
DISPLAY_BASE = int(os.environ.get("VPS_MOBAIL_DISPLAY_BASE", "101"))
VNC_BASE = int(os.environ.get("VPS_MOBAIL_VNC_BASE", "5901"))
WEB_BASE = int(os.environ.get("VPS_MOBAIL_WEB_BASE", "6081"))
ADB_SERIAL = os.environ.get("VPS_MOBAIL_ADB_SERIAL", "127.0.0.1:5555")
ADB = ["adb", "-s", ADB_SERIAL]
_adb_ready = False

os.makedirs(INST, exist_ok=True)
os.makedirs(os.path.dirname(LOG), exist_ok=True)
_lock = threading.Lock()


def log(entry):
    entry["ts"] = time.strftime("%Y-%m-%dT%H:%M:%S%z")
    with open(LOG, "a") as f:
        f.write(json.dumps(entry, ensure_ascii=False) + "\n")


def load_json(path, default):
    try:
        with open(path) as f:
            return json.load(f)
    except Exception:
        return default


def programs():
    return {p["id"]: p for p in load_json(APPS, {"programs": []})["programs"]}


def sha(tok):
    return hashlib.sha256(tok.encode()).hexdigest()


def auth_tokens():
    return load_json(TOKENS, {"tokens": {}}).get("tokens", {})


def run(cmd, **kw):
    kw.setdefault("stdout", subprocess.PIPE)
    kw.setdefault("stderr", subprocess.PIPE)
    kw.setdefault("timeout", 60)
    return subprocess.run(cmd, **kw)


def adb_prepare():
    """Connect the local adb server to a TCP Android (redroid in Docker) once per process."""
    global _adb_ready
    if _adb_ready:
        return
    if ":" in ADB_SERIAL:
        try:
            run(["adb", "connect", ADB_SERIAL], timeout=20)
        except Exception:
            pass
    _adb_ready = True


def free_display():
    used = set()
    for f in os.listdir("/tmp"):
        m = re.match(r"^\.X(\d+)-lock$", f)
        if m:
            used.add(int(m.group(1)))
    n = DISPLAY_BASE
    while n in used:
        n += 1
    return n


def inst_dir(iid):
    return os.path.join(INST, iid)


def state_path(iid):
    return os.path.join(inst_dir(iid), "state.json")


def read_state(iid):
    return load_json(state_path(iid), None)


def write_state(iid, st):
    os.makedirs(inst_dir(iid), exist_ok=True)
    tmp = state_path(iid) + ".tmp"
    with open(tmp, "w") as f:
        json.dump(st, f, indent=2)
    os.replace(tmp, state_path(iid))


def port_open(port):
    s = socket.socket()
    try:
        return s.connect_ex(("127.0.0.1", port)) == 0
    finally:
        s.close()


def pid_alive(pid):
    if not pid:
        return False
    try:
        os.kill(pid, 0)
        return True
    except OSError:
        return False


def spawn(cmd, logfile, env=None):
    os.makedirs(os.path.dirname(logfile), exist_ok=True)
    f = open(logfile, "ab")
    p = subprocess.Popen(cmd, stdout=f, stderr=f, stdin=subprocess.DEVNULL,
                         env=env or os.environ.copy(), start_new_session=True)
    return p.pid


def rss_kb(pids):
    total = 0
    for pid in pids:
        try:
            with open(f"/proc/{pid}/status") as f:
                for line in f:
                    if line.startswith("VmRSS:"):
                        total += int(line.split()[1])
        except Exception:
            pass
    return total


def start_instance(iid):
    st = read_state(iid)
    if not st:
        raise KeyError(iid)
    if st.get("running") and pid_alive(st.get("pid")):
        return st
    prog = programs().get(st["program"])
    if not prog:
        raise KeyError(st["program"])
    d = inst_dir(iid)
    os.makedirs(os.path.join(d, "home"), exist_ok=True)
    env = os.environ.copy()
    env["HOME"] = os.path.join(d, "home")
    env["XDG_RUNTIME_DIR"] = os.path.join(d, "run")
    os.makedirs(env["XDG_RUNTIME_DIR"], exist_ok=True)
    os.chmod(env["XDG_RUNTIME_DIR"], 0o700)
    logfile = os.path.join(LOG_DIR, iid + ".log")

    if prog["kind"] == "x11":
        disp = st.get("display") or free_display()
        vnc = st.get("vnc_port") or (VNC_BASE + disp - DISPLAY_BASE)
        web = st.get("web_port") or (WEB_BASE + disp - DISPLAY_BASE)
        env["DISPLAY"] = ":%d" % disp
        pids = {}
        pids["xvfb"] = spawn(["Xvfb", ":%d" % disp, "-screen", "0", prog.get("geometry", "1024x768x24"),
                              "-nolisten", "tcp"], logfile, env)
        for _ in range(40):
            if port_open(0) or os.path.exists("/tmp/.X%d-lock" % disp):
                break
            time.sleep(0.1)
        pids["vnc"] = spawn(["x11vnc", "-display", ":%d" % disp, "-rfbport", str(vnc),
                             "-localhost", "-forever", "-shared", "-nopw", "-quiet"], logfile, env)
        pids["web"] = spawn(["websockify", "--web", "/usr/share/novnc", str(web),
                             "127.0.0.1:%d" % vnc], logfile, env)
        pids["app"] = spawn(prog["cmd"], logfile, env)
        st.update({"display": disp, "vnc_port": vnc, "web_port": web, "pids": pids,
                   "pid": pids["app"], "running": True, "started_at": time.time(),
                   "log": logfile})
    else:  # android app: adb to the redroid container or the local waydroid session
        adb_prepare()
        pkg = prog["package"]
        res = run(ADB + ["shell", "cmd", "package", "resolve-activity", "--brief", pkg], timeout=30)
        act = (res.stdout.decode(errors="replace").strip().splitlines() or [""])[-1].strip()
        if "/" not in act:
            raise RuntimeError("cannot resolve launcher activity for " + pkg + ": " + act)
        # `am start -W` hangs on Android 9, so start without -W and confirm the process instead.
        r = run(ADB + ["shell", "am", "start", "-n", act], timeout=60)
        out = r.stdout.decode(errors="replace")
        if r.returncode != 0 or "Error" in out:
            raise RuntimeError(out[-300:])
        for _ in range(20):
            p = run(ADB + ["shell", "pidof", pkg], timeout=15)
            if p.returncode == 0 and p.stdout.strip():
                break
            time.sleep(1)
        st.update({"running": True, "activity": act, "started_at": time.time(), "log": logfile})
    write_state(iid, st)
    return st


def stop_instance(iid):
    st = read_state(iid)
    if not st:
        raise KeyError(iid)
    prog = programs().get(st["program"], {})
    if prog.get("kind") == "x11":
        for key in ("app", "web", "vnc", "xvfb"):
            pid = (st.get("pids") or {}).get(key)
            if pid_alive(pid):
                try:
                    os.killpg(os.getpgid(pid), signal.SIGTERM)
                except Exception:
                    try:
                        os.kill(pid, signal.SIGTERM)
                    except Exception:
                        pass
        time.sleep(1.0)
        for key in ("app", "web", "vnc", "xvfb"):
            pid = (st.get("pids") or {}).get(key)
            if pid_alive(pid):
                try:
                    os.kill(pid, signal.SIGKILL)
                except Exception:
                    pass
    else:
        adb_prepare()
        run(ADB + ["shell", "am", "force-stop", prog.get("package", "")])
    st.update({"running": False, "stopped_at": time.time(), "pids": {}, "pid": None})
    write_state(iid, st)
    return st


def instance_view(iid, st=None):
    st = st or read_state(iid)
    if not st:
        return None
    prog = programs().get(st["program"], {})
    running = bool(st.get("running")) and (prog.get("kind") != "x11" or pid_alive(st.get("pid")))
    pids = [p for p in (st.get("pids") or {}).values() if p]
    return {
        "id": iid,
        "program": st["program"],
        "kind": prog.get("kind"),
        "running": running,
        "display": st.get("display"),
        "vnc_port": st.get("vnc_port"),
        "web_port": st.get("web_port"),
        "rss_mb": round(rss_kb(pids) / 1024.0, 1) if running else 0.0,
        "data_dir": inst_dir(iid),
        "log": st.get("log"),
        "started_at": st.get("started_at"),
    }


def list_instances():
    out = []
    for iid in sorted(os.listdir(INST)):
        v = instance_view(iid)
        if v:
            out.append(v)
    return out


def screenshot(iid):
    st = read_state(iid)
    if not st:
        raise KeyError(iid)
    prog = programs().get(st["program"], {})
    if prog.get("kind") == "x11":
        r = run(["import", "-display", ":%d" % st["display"], "-window", "root", "png:-"], timeout=30)
        return r.stdout
    adb_prepare()
    r = run(ADB + ["exec-out", "screencap", "-p"], timeout=60)
    return r.stdout


def android_backend():
    forced = os.environ.get("VPS_MOBAIL_ANDROID_BACKEND")
    if forced:
        return forced
    try:
        wd = run(["waydroid", "status"], timeout=15)
        if wd.returncode == 0 and b"RUNNING" in wd.stdout:
            return "waydroid"
    except Exception:
        pass
    try:
        adb_prepare()
        r = run(ADB + ["shell", "getprop", "sys.boot_completed"], timeout=10)
        if r.returncode == 0 and r.stdout.strip() == b"1":
            return "redroid"
    except Exception:
        pass
    return "none"


def host_health():
    mem = {}
    with open("/proc/meminfo") as f:
        for line in f:
            k, v = line.split(":", 1)
            mem[k] = int(v.split()[0])
    du = shutil.disk_usage("/")
    load = os.getloadavg()
    try:
        wd = run(["waydroid", "status"], timeout=15)
        wd_text = wd.stdout.decode(errors="replace").strip() if wd.returncode == 0 else "unavailable"
    except Exception:
        wd_text = "unavailable"
    return {
        "load1": load[0], "load5": load[1],
        "mem_total_mb": mem["MemTotal"] // 1024,
        "mem_available_mb": mem["MemAvailable"] // 1024,
        "disk_total_gb": round(du.total / 1e9, 1),
        "disk_free_gb": round(du.free / 1e9, 1),
        "waydroid": wd_text,
        "backend": android_backend(),
        "instances_running": sum(1 for i in list_instances() if i["running"]),
        "time": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
    }


class Handler(BaseHTTPRequestHandler):
    server_version = "vps_mobail/1.0"

    def log_message(self, fmt, *args):
        pass

    def _send(self, code, body, ctype="application/json"):
        if isinstance(body, (dict, list)):
            body = json.dumps(body, ensure_ascii=False).encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _auth(self, need_act):
        hdr = self.headers.get("Authorization", "")
        tok = hdr[7:] if hdr.startswith("Bearer ") else ""
        entry = auth_tokens().get(sha(tok))
        if not entry:
            return None
        if need_act and entry.get("scope") != "act":
            return None
        return entry

    def _body(self):
        n = int(self.headers.get("Content-Length") or 0)
        if not n:
            return {}
        try:
            return json.loads(self.rfile.read(n).decode())
        except Exception:
            return {}

    def _handle(self, method):
        path = self.path.split("?")[0].rstrip("/") or "/"
        parts = [p for p in path.split("/") if p]
        need_act = method in ("POST", "DELETE")
        who = self._auth(need_act)
        if not who:
            log({"method": method, "path": path, "status": 401, "token": "invalid-or-insufficient"})
            return self._send(401, {"error": "unauthorized", "detail": "Bearer token missing or scope too low"})
        try:
            code, body, ctype = self.route(method, parts)
        except KeyError as e:
            code, body, ctype = 404, {"error": "not_found", "detail": str(e)}, "application/json"
        except Exception as e:
            code, body, ctype = 500, {"error": "internal", "detail": str(e)}, "application/json"
        log({"method": method, "path": path, "status": code, "token": who.get("name")})
        self._send(code, body, ctype)

    def route(self, method, parts):
        J = "application/json"
        if parts == ["health"]:
            return 200, host_health(), J
        if parts == ["apps"]:
            return 200, {"programs": list(programs().values())}, J
        if parts == ["instances"] and method == "GET":
            return 200, {"instances": list_instances()}, J
        if parts == ["instances"] and method == "POST":
            b = self._body()
            prog = b.get("program")
            if prog not in programs():
                return 400, {"error": "unknown_program", "known": list(programs())}, J
            iid = b.get("id") or "%s-%d" % (prog, int(time.time() * 1000) % 100000)
            if not re.match(r"^[A-Za-z0-9._-]{1,64}$", iid):
                return 400, {"error": "bad_id"}, J
            with _lock:
                st = read_state(iid) or {"id": iid, "program": prog, "created_at": time.time()}
                write_state(iid, st)
            return 201, instance_view(iid), J
        if len(parts) >= 2 and parts[0] == "instances":
            iid = parts[1]
            if read_state(iid) is None:
                return 404, {"error": "not_found", "detail": iid}, J
            if len(parts) == 2 and method == "GET":
                return 200, instance_view(iid), J
            if len(parts) == 2 and method == "DELETE":
                with _lock:
                    try:
                        stop_instance(iid)
                    except Exception:
                        pass
                    shutil.rmtree(inst_dir(iid), ignore_errors=True)
                return 200, {"deleted": iid}, J
            action = parts[2] if len(parts) > 2 else ""
            if action == "start" and method == "POST":
                with _lock:
                    return 200, instance_view(iid, start_instance(iid)), J
            if action == "stop" and method == "POST":
                with _lock:
                    return 200, instance_view(iid, stop_instance(iid)), J
            if action == "restart" and method == "POST":
                with _lock:
                    stop_instance(iid)
                    return 200, instance_view(iid, start_instance(iid)), J
            if action == "screenshot":
                png = screenshot(iid)
                if not png:
                    return 502, {"error": "screenshot_failed"}, J
                return 200, png, "image/png"
            if action == "logs":
                st = read_state(iid)
                path = st.get("log") or ""
                lines = int(self.headers.get("X-Lines") or 100)
                try:
                    with open(path, "rb") as f:
                        data = f.read().splitlines()[-lines:]
                    return 200, {"log": "\n".join(x.decode(errors="replace") for x in data)}, J
                except Exception as e:
                    return 200, {"log": "", "note": str(e)}, J
            if action in ("click", "type", "key") and method == "POST":
                b = self._body()
                st = read_state(iid)
                prog = programs().get(st["program"], {})
                env = os.environ.copy()
                if prog.get("kind") == "x11":
                    env["DISPLAY"] = ":%d" % st["display"]
                    if action == "click":
                        cmd = ["xdotool", "mousemove", str(int(b.get("x", 0))), str(int(b.get("y", 0))),
                               "click", str(int(b.get("button", 1)))]
                    elif action == "type":
                        cmd = ["xdotool", "type", "--delay", "25", "--", str(b.get("text", ""))]
                    else:
                        cmd = ["xdotool", "key", "--", str(b.get("keys", "Return"))]
                else:
                    adb_prepare()
                    if action == "click":
                        cmd = ADB + ["shell", "input", "tap", str(int(b.get("x", 0))), str(int(b.get("y", 0)))]
                    elif action == "type":
                        txt = str(b.get("text", "")).replace(" ", "%s")
                        cmd = ADB + ["shell", "input", "text", txt]
                    else:
                        cmd = ADB + ["shell", "input", "keyevent", str(b.get("key") or b.get("keys") or "KEYCODE_ENTER")]
                r = run(cmd, timeout=30, env=env)
                return 200, {"ok": r.returncode == 0, "stderr": r.stderr.decode(errors="replace")[:500]}, J
            return 404, {"error": "not_found", "detail": "/".join(parts)}, J
        return 404, {"error": "not_found", "detail": self.path}, J

    def do_GET(self):
        self._handle("GET")

    def do_POST(self):
        self._handle("POST")

    def do_DELETE(self):
        self._handle("DELETE")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=8787)
    a = ap.parse_args()
    srv = ThreadingHTTPServer((a.host, a.port), Handler)
    print(f"vps_mobail api on http://{a.host}:{a.port}", flush=True)
    srv.serve_forever()


if __name__ == "__main__":
    main()
