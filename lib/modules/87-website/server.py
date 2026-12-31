"""server-manager website: the web process.

Runs as its own user without rights, listens on 127.0.0.1 behind `tailscale serve`, and only
answers GET and HEAD, except for logging in and out. Numbers come from /proc; everything else is asked from the root
reader (server-manager.sh --web-read) over a unix socket, one topic at a time.
Python standard library only.
"""
import hashlib
import hmac
import json
import math
import os
import re
import secrets
import socket
import sys
import threading
import time
from collections import deque
from datetime import datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

# topic -> seconds an answer is reused
TTL = {"system": 60, "disks": 60, "services": 10, "ports": 30, "procs": 5, "apps": 15, "docker": 10,
       "dockerdisk": 120, "databases": 30, "security": 600, "alerts": 10, "backups": 60,
       "drive": 600, "updates": 600, "logs": 30}
AGAIN = 5                                   # a pull to refresh reads a topic again, but not twice in this time
RETRY = 10                                  # seconds before a failed topic is asked again
READ_TIMEOUT = 25
READ_MAX = 8 * 1024 * 1024
FILES = {"/": ("index.html", "text/html; charset=utf-8"),
         "/app.css": ("app.css", "text/css; charset=utf-8"),
         "/app.js": ("app.js", "text/javascript; charset=utf-8"),
         "/noto-sans-thai.woff2": ("noto-sans-thai.woff2", "font/woff2"),
         "/icon.svg": ("icon.svg", "image/svg+xml"),
         "/home-180.png": ("home-180.png", "image/png"),
         "/home-512.png": ("home-512.png", "image/png"),
         "/manifest.webmanifest": ("manifest.webmanifest", "application/manifest+json")}
CSP = ("default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self'; font-src 'self'; connect-src 'self'; "
       "manifest-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'")


# ---- who is asking -------------------------------------------------------------------------
def peer_uid(proc_net, client_port, server_port):
    """uid that owns the client end of a loopback connection, from /proc/net/tcp text"""
    local = ("0100007F", "0000000000000000FFFF00000100007F")
    for line in proc_net.splitlines():
        f = line.split()
        if len(f) < 8:
            continue
        a, _, ap = f[1].partition(":")
        b, _, bp = f[2].partition(":")
        if a in local and b in local and ap == "%04X" % client_port and bp == "%04X" % server_port and f[7].isdigit():
            return int(f[7])
    return None


def connection_uid(client_port, server_port):
    for name in ("/proc/net/tcp", "/proc/net/tcp6"):
        try:
            with open(name) as f:
                uid = peer_uid(f.read(), client_port, server_port)
        except OSError:
            continue
        if uid is not None:
            return uid
    return None


class Gate:
    """All three must hold: sent by root here (tailscaled), the owner's name, our own address"""
    def __init__(self, owner, host):
        self.owner, self.host = owner.strip().lower(), host.strip().lower()

    def allowed(self, uid, login, host):
        return bool(uid == 0 and self.owner and self.host
                    and login and login.strip().lower() == self.owner
                    and host and host.strip().lower() == self.host)


# ---- user name and password -----------------------------------------------------------------
def _scrypt(password, salt, n, r, p):
    return hashlib.scrypt(password.encode("utf-8", "replace"), salt=salt, n=n, r=r, p=p, maxmem=80 * 1024 * 1024, dklen=32)


def hash_password(password):
    salt, n, r, p = secrets.token_bytes(16), 32768, 8, 1
    return f"scrypt:{n}:{r}:{p}:{salt.hex()}:{_scrypt(password, salt, n, r, p).hex()}"


def check_password(password, stored):
    try:
        kind, n, r, p, salt, want = stored.split(":")
        return kind == "scrypt" and hmac.compare_digest(
            _scrypt(password, bytes.fromhex(salt), int(n), int(r), int(p)), bytes.fromhex(want))
    except ValueError:
        return False


class Login:
    """one user name and password; after 5 wrong tries each next one has to wait longer"""
    def __init__(self, user, stored, clock=time.monotonic):
        self.user, self.stored, self.clock = user, stored, clock
        self.ready = bool(user and stored)
        self.wrong, self.until, self.lock = 0, 0.0, threading.Lock()

    def wait(self):
        return max(0, math.ceil(self.until - self.clock()))

    def check(self, user, password):
        with self.lock:                                 # one at a time: it takes memory on purpose
            if not self.ready or self.wait():
                return False
            good = check_password(password, self.stored)
            if hmac.compare_digest(user.encode("utf-8", "replace"), self.user.encode("utf-8", "replace")) and good:
                self.wrong = 0
                return True
            self.wrong += 1
            if self.wrong >= 5:
                self.until = self.clock() + min(900, 30 * 2 ** min(self.wrong - 5, 10))
            return False


def device(agent):
    a = agent or ""
    find = lambda names: next((n for k, n in names if k in a), "")
    kind = find((("iPhone", "iPhone"), ("iPad", "iPad"), ("Android", "Android"), ("CrOS", "Chromebook"),
                 ("Macintosh", "Mac"), ("Windows", "Windows"), ("Linux", "Linux")))
    browser = find((("Edg", "Edge"), ("OPR/", "Opera"), ("SamsungBrowser", "Samsung Internet"), ("Firefox/", "Firefox"),
                    ("FxiOS", "Firefox"), ("Chrome/", "Chrome"), ("CriOS", "Chrome"), ("Safari/", "Safari")))
    return ", ".join(x for x in (kind, browser) if x) or "Unknown device"


COOKIE = "__Host-server-manager"
COOKIE_AGE = 400 * 86400                    # the longest a browser allows; every visit starts it again


class Sessions:
    """One file per logged in device, named after the hash of its token. No end date: a session
    lives as long as its file, so the menu logs a device out by deleting it, at once."""
    def __init__(self, folder):
        self.folder = folder

    @staticmethod
    def name(token):
        return hashlib.sha256(token.encode("utf-8", "replace")).hexdigest()

    def make(self, device_name, ip):
        os.makedirs(self.folder, mode=0o700, exist_ok=True)
        token = secrets.token_urlsafe(32)
        with open(os.path.join(self.folder, self.name(token)), "x") as f:
            json.dump({"at": int(time.time()), "device": device_name, "ip": ip}, f)
        return token

    def known(self, token):
        if not token:
            return False
        path = os.path.join(self.folder, self.name(token))
        try:                                            # utime never makes a file: a deleted one stays deleted
            if time.time() - os.stat(path).st_mtime > 60:
                os.utime(path)
            return True
        except OSError:
            return False

    def end(self, token):
        self.kick(self.name(token))

    def _files(self):
        try:
            return [f for f in os.listdir(self.folder) if re.fullmatch(r"[0-9a-f]{64}", f)]
        except OSError:
            return []

    def list(self):
        """newest used first"""
        clean = lambda v: re.sub(r"[^\x20-\x7e]+", " ", str(v))[:60]
        rows = []
        for f in self._files():
            path = os.path.join(self.folder, f)
            try:
                used = int(os.stat(path).st_mtime)
                with open(path, errors="replace") as h:
                    d = json.load(h)
                rows.append({"id": f[:12], "used": used, "at": int(d["at"]), "device": clean(d["device"]), "ip": clean(d["ip"])})
            except OSError:
                continue
            except (ValueError, KeyError, TypeError):
                rows.append({"id": f[:12], "used": used, "at": used, "device": "Unknown device", "ip": ""})
        return sorted(rows, key=lambda r: -r["used"])

    def kick(self, which):
        for f in self._files():
            if which == "all" or (re.fullmatch(r"[0-9a-f]{12,64}", which) and f.startswith(which)):
                try:
                    os.unlink(os.path.join(self.folder, f))
                except FileNotFoundError:
                    pass
        if which == "all":
            try:
                os.rmdir(self.folder)
            except OSError:
                pass


# ---- topics from the root reader -----------------------------------------------------------
class SocketReader:
    def __init__(self, path):
        self.path = path
        self.slots = threading.BoundedSemaphore(3)      # systemd allows 4

    def __call__(self, line):
        with self.slots, socket.socket(socket.AF_UNIX) as c:
            c.settimeout(READ_TIMEOUT)
            c.connect(self.path)
            c.sendall(line.encode() + b"\n")
            parts, size = [], 0
            while True:
                b = c.recv(65536)
                if not b:
                    break
                size += len(b)
                if size > READ_MAX:
                    raise ValueError("answer too long")
                parts.append(b)
        a = json.loads(b"".join(parts))
        if not isinstance(a, dict) or "ok" not in a:
            raise ValueError("not an answer")
        return a


class TopicCache:
    def __init__(self, reader, clock=time.time):
        self.reader, self.clock = reader, clock
        self.locks = {t: threading.Lock() for t in TTL}
        self.kept, self.next, self.read = {}, {}, {}

    def _fresh(self, name):
        return name in self.kept and self.clock() < self.next[name]

    def get(self, name, again=False):
        """again: the page was pulled down, so do not wait until the kept answer is old"""
        with self.locks[name]:
            if (self.clock() - self.read[name] < AGAIN if again and name in self.read else self._fresh(name)):
                return self.kept[name]
            try:
                a = self.reader(name)
                good = a["ok"] is True
            except (OSError, ValueError) as e:
                print(f"read {name}: {e}", file=sys.stderr)
                good = False
            now = self.read[name] = self.clock()
            if good:
                self.kept[name] = {"ok": True, "stale": False, "at": int(now), "data": a["data"]}
            else:
                old = self.kept.get(name)
                self.kept[name] = ({**old, "stale": True} if old and old["ok"] else
                                   {"ok": False, "stale": False, "at": int(now), "error": "failed"})
            self.next[name] = now + (TTL[name] if good else RETRY)
            return self.kept[name]

    def many(self, names, wait):
        """answers ready within `wait` seconds; None for the others, which go on in the background"""
        out, threads = {}, []
        for n in names:
            if self._fresh(n):
                out[n] = self.kept[n]
            elif not self.locks[n].locked():
                t = threading.Thread(target=self.get, args=(n,), daemon=True)
                t.start()
                threads.append(t)
        end = time.monotonic() + wait
        while time.monotonic() < end and not all(self._fresh(n) for n in names):
            time.sleep(0.02)
        return {n: out.get(n) or (self.kept[n] if self._fresh(n) else None) for n in names}

    def log(self, log_id):
        try:
            a = self.reader("log " + log_id)
        except (OSError, ValueError) as e:
            print(f"read log: {e}", file=sys.stderr)
            a = {"ok": False, "error": "failed"}
        return {**a, "at": int(self.clock())}


# ---- is the server fine? -------------------------------------------------------------------
STATE_TOPICS = ["services", "disks", "alerts", "docker", "apps", "databases", "security", "updates", "backups"]


def _services(d, _all, _live):
    for n in d["failed"]:
        yield "problem", "service_failed", {"name": n}


def _disks(d, _all, _live):
    for i in d["items"]:
        pct = 100 * i["used"] / i["size"] if i["size"] else 0
        if pct >= d["limit"]:
            yield "problem", "disk_full", {"mount": i["mount"], "pct": round(pct)}
        elif i["forecast"] == "grow" and i["days"] is not None and i["days"] < d["forecast_days"]:
            yield "look", "disk_forecast", {"mount": i["mount"], "days": i["days"]}


def _alerts(d, _all, live):
    if live and 100 - live["ram_pct"] < d["ram_free_pct"]:
        yield "problem", "ram_full", {"pct": round(live["ram_pct"])}


def _data(topics, name):
    t = topics.get(name)
    return t["data"] if t and t["ok"] else {}


def _docker(d, topics, _live):
    if d["state"] == "stopped":
        if _data(topics, "apps").get("apps") or _data(topics, "databases").get("state", "none") != "none":
            yield "problem", "docker_stopped", {}
        return
    known = {"Deploy: " + a["name"] for a in _data(topics, "apps").get("apps", [])}
    for c in d["containers"]:
        if c["owner"] in known or c["owner"] == "Database":
            continue                                     # said by the app or the database
        if c["down"]:
            yield "problem", "container_down", {"name": c["name"]}
        elif c["health"] == "unhealthy":
            yield "problem", "container_unhealthy", {"name": c["name"]}


def _apps(d, _all, _live):
    for a in d["apps"]:
        if a["state"] in ("down", "unhealthy"):
            yield "problem", "app_down", {"name": a["name"], "state": a["state"]}


def _databases(d, topics, _live):
    docker = _data(topics, "docker")
    if d["state"] in ("none", "healthy", "starting") or docker.get("state") == "stopped":
        return
    if any(c["owner"] == "Database" and c.get("on_purpose") for c in docker.get("containers", [])):
        return
    yield "problem", "database_down", {}


def _security(d, _all, _live):
    for i in d["items"]:
        if i["level"] == "CRIT" and i["id"] != "secupd":  # waiting updates: said by updates
            yield "problem", "security", {"title": i["title"]}


def _updates(d, _all, _live):
    if d["security"]:
        yield "look", "security_updates", {"count": d["security"]}
    if d["reboot"]:
        yield "look", "reboot", {}


def _backups(d, _all, _live):
    for kind in ("db", "server"):
        b = d[kind]
        if b["last_result"] in ("FAILED", "PARTIAL"):
            yield "look", "backup_failed", {"kind": kind, "at": b["last_at"], "text": b.get("last_text", "")}
        elif b["schedule"] != "off" and b["last_at"]:
            age = datetime.now() - datetime.strptime(b["last_at"], "%Y-%m-%d %H:%M")
            if age.total_seconds() > 48 * 3600:
                yield "look", "backup_late", {"kind": kind, "at": b["last_at"]}


RULES = {"services": _services, "disks": _disks, "alerts": _alerts, "docker": _docker, "apps": _apps,
         "databases": _databases, "security": _security, "updates": _updates, "backups": _backups}


def overall(topics, live):
    """{level: problem | look | unknown | checking | fine, reasons, pending}"""
    reasons, pending = [], []
    for name in STATE_TOPICS:
        t = topics.get(name)
        if t is None:
            pending.append(name)
            continue
        found = []
        try:
            if t["ok"]:
                found = [{"level": lv, "code": c, "args": a} for lv, c, a in RULES[name](t["data"], topics, live)]
            readable = t["ok"] and not t["stale"]
        except (KeyError, TypeError, ValueError):
            readable = False
        reasons += found
        if not readable:
            reasons.append({"level": "unknown", "code": "unreadable", "args": {"topic": name}})
    order = ["problem", "look", "unknown"]
    reasons.sort(key=lambda r: order.index(r["level"]))
    level = reasons[0]["level"] if reasons else "checking" if pending else "fine"
    return {"level": level, "reasons": reasons, "pending": pending}


# ---- numbers from /proc --------------------------------------------------------------------
def cpu_ticks(stat):
    v = [int(x) for x in stat.split("\n", 1)[0].split()[1:9]]
    return sum(v), v[3] + v[4]


def memory(text):
    kb = {m[0]: int(m[1]) for m in re.findall(r"^(\w+):\s+(\d+)", text, re.M)}
    ram, free = kb.get("MemTotal", 0), kb.get("MemAvailable", 0)
    swap, sfree = kb.get("SwapTotal", 0), kb.get("SwapFree", 0)
    pct = lambda used, total: round(100 * used / total, 1) if total else 0.0
    return {"ram_total": ram * 1024, "ram_used": (ram - free) * 1024, "ram_pct": pct(ram - free, ram),
            "swap_total": swap * 1024, "swap_used": (swap - sfree) * 1024, "swap_pct": pct(swap - sfree, swap)}


def default_iface(route):
    for line in route.splitlines()[1:]:
        f = line.split()
        if len(f) > 1 and f[1] == "00000000":
            return f[0]
    return None


def net_bytes(dev, iface):
    for line in dev.splitlines():
        name, _, rest = line.partition(":")
        if iface and name.strip() == iface:
            f = rest.split()
            return int(f[0]), int(f[8])
    return 0, 0


def _read(path):
    with open(path) as f:
        return f.read()


class Sampler:
    """looks every 10 seconds for the history, every 2 while somebody watches"""
    def __init__(self, history):
        self.history, self.now, self.last, self.watched = history, None, None, 0.0

    def sample(self):
        t = time.time()
        rx, tx = net_bytes(_read("/proc/net/dev"), default_iface(_read("/proc/net/route")))
        cur = (t, *cpu_ticks(_read("/proc/stat")), rx, tx)
        old, self.last = self.last, cur
        if old is None or cur[0] <= old[0]:
            return
        dt, ticks = cur[0] - old[0], cur[1] - old[1]
        v = {"at": int(t), "cpu": round(100 * (ticks - (cur[2] - old[2])) / ticks, 1) if ticks > 0 else 0.0,
             "rx": max(0, int((rx - old[3]) / dt)), "tx": max(0, int((tx - old[4]) / dt)),
             "load": [float(x) for x in _read("/proc/loadavg").split()[:3]],
             "uptime": int(float(_read("/proc/uptime").split()[0])), "cores": os.cpu_count() or 1,
             **memory(_read("/proc/meminfo"))}
        v["cpu"] = min(100.0, max(0.0, v["cpu"]))
        self.now = v
        if self.history:
            self.history.add(t, (v["cpu"], v["ram_pct"], v["swap_pct"], v["rx"], v["tx"]))

    def live(self):
        self.watched = time.monotonic()
        return self.now

    def run(self):
        while True:
            try:
                self.sample()
            except (OSError, ValueError, IndexError) as e:
                print(f"sample: {e}", file=sys.stderr)
            for _ in range(5):                          # 10 s, or 2 s when watched
                time.sleep(2)
                if self.now is None or time.monotonic() - self.watched < 10:
                    break


# ---- history -------------------------------------------------------------------------------
STEP = {"minute": 60, "quarter": 900}
KEEP = {"minute": 24 * 60, "quarter": 30 * 96}
RANGES = {"1h": ("minute", 3600, 60), "24h": ("minute", 86400, 300), "30d": ("quarter", 30 * 86400, 7200)}


class History:
    """averages per minute (24 h) and per 15 minutes (30 days), one text file each"""
    def __init__(self, folder):
        self.folder, self.lock = folder, threading.Lock()
        self.rows = {k: deque(self._load(k), maxlen=KEEP[k]) for k in STEP}
        self.open = {k: None for k in STEP}             # (slot, [samples])
        self.lines = {k: len(self.rows[k]) for k in STEP}

    def _file(self, kind):
        return os.path.join(self.folder, kind)

    def _load(self, kind):
        rows = []
        try:
            with open(self._file(kind), errors="replace") as f:
                for line in f:
                    try:
                        v = [float(x) for x in line.split(",")]
                    except ValueError:
                        continue
                    if len(v) == 6 and all(map(math.isfinite, v)) and (not rows or v[0] > rows[-1][0]):
                        rows.append([int(v[0]), *v[1:]])
        except OSError:
            pass
        return rows

    def _save(self, kind, row):
        try:
            if self.lines[kind] >= KEEP[kind] * 1.5:
                tmp = self._file(kind) + ".new"
                with open(tmp, "w") as f:
                    f.writelines(",".join(map(str, r)) + "\n" for r in self.rows[kind])
                os.replace(tmp, self._file(kind))
                self.lines[kind] = len(self.rows[kind])
            else:
                with open(self._file(kind), "a") as f:
                    f.write(",".join(map(str, row)) + "\n")
                self.lines[kind] += 1
        except OSError as e:
            print(f"history: {e}", file=sys.stderr)

    def add(self, at, values):
        with self.lock:
            for kind, step in STEP.items():
                slot, cur = int(at) // step * step, self.open[kind]
                if cur and cur[0] == slot:
                    cur[1].append(values)
                    continue
                self.open[kind] = (slot, [values])
                rows = self.rows[kind]
                while rows and rows[-1][0] >= slot:     # the clock was set back
                    rows.pop()
                if cur and cur[0] < slot:
                    n = len(cur[1])
                    row = [cur[0], *(round(sum(c) / n, 1) for c in zip(*cur[1]))]
                    if not rows or rows[-1][0] < row[0]:
                        rows.append(row)
                        self._save(kind, row)

    def series(self, name, now=None):
        kind, span, step = RANGES[name]
        now = time.time() if now is None else now
        groups = {}
        with self.lock:
            for r in self.rows[kind]:
                if now - span <= r[0] <= now:
                    groups.setdefault(r[0] // step * step, []).append(r[1:])
        return {"range": name, "step": step, "from": int(now - span), "to": int(now),
                "points": [[t, *(round(sum(c) / len(v), 1) for c in zip(*v))] for t, v in groups.items()]}


# ---- web -----------------------------------------------------------------------------------
class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version, sys_version = "server-manager", ""
    timeout = 30
    uid = None

    def log_message(self, *_args):
        pass

    def _send(self, code, body, kind="application/json", store=False, cookie=None):
        if not isinstance(body, bytes):
            body = json.dumps(body, ensure_ascii=False, separators=(",", ":")).encode("utf-8", "replace")
        self.send_response(code)
        for k, v in (("Content-Type", kind), ("Content-Length", str(len(body))),
                     ("Cache-Control", "max-age=604800" if kind == "font/woff2" else "no-cache" if store else "no-store"),
                     ("Content-Security-Policy", CSP), ("X-Content-Type-Options", "nosniff"),
                     ("Referrer-Policy", "no-referrer"), ("Cross-Origin-Resource-Policy", "same-origin")):
            self.send_header(k, v)
        if cookie is not None:
            self.send_header("Set-Cookie", f"{COOKIE}={cookie}; Path=/; Max-Age={COOKIE_AGE if cookie else 0}; Secure; HttpOnly; SameSite=Strict")
        if code in (400, 403, 405):
            self.send_header("Connection", "close")
            self.close_connection = True
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def _one(self, name):
        v = self.headers.get_all(name) or []
        return v[0] if len(v) == 1 else None

    def _go(self):
        if self.uid is None:
            self.uid = connection_uid(self.client_address[1], self.server.server_address[1])
        if not self.server.gate.allowed(self.uid, self._one("Tailscale-User-Login"), self._one("Host")):
            self._send(403, {"error": "forbidden"})
        elif self.command == "POST" and self.path in ("/api/login", "/api/logout"):
            self._post()
        elif self.command not in ("GET", "HEAD"):
            self._send(405, {"error": "view only"})
        else:
            self._route()

    do_GET = do_HEAD = do_POST = do_PUT = do_DELETE = do_PATCH = do_OPTIONS = _go

    def _token(self):
        for part in (self._one("Cookie") or "").split(";"):
            k, _, v = part.strip().partition("=")
            if k == COOKIE:
                return v
        return None

    def _need_login(self):
        self._send(401, {"error": "login" if self.server.login.ready else "no-login-set"})

    def _post(self):
        srv = self.server
        # other apps on this server have the same name with another port; only this page may ask
        if (self._one("Origin") or "").lower() != "https://" + srv.gate.host:
            return self._send(403, {"error": "forbidden"})
        size = self._one("Content-Length") or ""
        if not re.fullmatch(r"[0-9]{1,4}", size) or int(size) > 4096:
            return self._send(400, {"error": "bad request"})
        raw = self.rfile.read(int(size))
        if self.path == "/api/logout":
            srv.sessions.end(self._token() or "")
            return self._send(200, {"ok": True}, cookie="")
        try:
            a = json.loads(raw)
            user, password = a["user"], a["password"]
            if not (isinstance(user, str) and isinstance(password, str)):
                raise ValueError
        except (ValueError, KeyError, TypeError):
            return self._send(400, {"error": "bad request"})
        if not srv.login.ready:
            return self._need_login()
        if srv.login.wait():
            return self._send(429, {"error": "wait", "seconds": srv.login.wait()})
        if not srv.login.check(user, password):
            print("log in: wrong user name or password", file=sys.stderr)
            return self._send(401, {"error": "wrong"})
        ip = (self._one("X-Forwarded-For") or "").split(",")[0].strip()
        token = srv.sessions.make(device(self._one("User-Agent")), ip)
        print("log in: ok", file=sys.stderr)
        self._send(200, {"ok": True}, cookie=token)

    def _route(self):
        srv, url = self.server, urlsplit(self.path)
        path, q = url.path, parse_qs(url.query)
        arg = lambda k: q.get(k, [""])[0]
        if path in FILES:
            name, kind = FILES[path]
            try:
                with open(os.path.join(srv.web, name), "rb") as f:
                    return self._send(200, f.read(), kind, store=True)
            except OSError:
                pass
        elif path.startswith("/api/") and not (srv.login.ready and srv.sessions.known(self._token())):
            return self._need_login()
        elif path == "/api/live":
            return self._send(200, srv.sampler.live() or {})
        elif path == "/api/state":
            live = srv.sampler.live()
            return self._send(200, {**overall(srv.cache.many(STATE_TOPICS, wait=2), live), "at": int(time.time())},
                              cookie=self._token())
        elif path == "/api/history" and arg("range") in RANGES:
            return self._send(200, srv.sampler.history.series(arg("range")))
        elif path.startswith("/api/topic/") and path[11:] in TTL:
            return self._send(200, srv.cache.get(path[11:], again=arg("again") == "1"))
        elif path == "/api/log" and re.fullmatch(r"[\x20-\x7e]{1,300}", arg("id")):
            a = srv.cache.log(arg("id"))
            if a["ok"] or a.get("error") != "unknown":
                return self._send(200, a)
        self._send(404, {"error": "not found"})


class Server(ThreadingHTTPServer):
    daemon_threads = True

    def handle_error(self, _request, _client):
        if not isinstance(sys.exc_info()[1], (ConnectionError, TimeoutError)):
            super().handle_error(_request, _client)


def make_server(port, gate, cache, sampler, web, login, sessions):
    srv = Server(("127.0.0.1", port), Handler)
    srv.gate, srv.cache, srv.sampler, srv.web = gate, cache, sampler, web
    srv.login, srv.sessions = login, sessions
    return srv


def command(what, folder="", which=""):
    """for the menu: hash (password on stdin) | sessions <folder> | kick <folder> <id or all>"""
    if what == "hash":
        print(hash_password(sys.stdin.readline().rstrip("\n")))
    elif what == "sessions":
        for r in Sessions(folder).list():
            print(r["id"], r["at"], r["used"], r["device"], r["ip"], sep="\t")
    elif what == "kick":
        Sessions(folder).kick(which)


def main():
    if len(sys.argv) > 1:
        return command(*sys.argv[1:])
    e = os.environ
    state = e.get("STATE_DIRECTORY", "/var/lib/server-manager-web")
    gate = Gate(e["WB_OWNER"], f"{e['WB_HOST']}:{e['WB_PORT']}")
    sampler = Sampler(History(state))
    threading.Thread(target=sampler.run, daemon=True).start()
    cache = TopicCache(SocketReader(e.get("WB_SOCKET", "/run/server-manager-web-read.sock")))
    web = os.path.join(os.path.dirname(os.path.abspath(__file__)), "web")
    make_server(int(e["WB_LOCAL_PORT"]), gate, cache, sampler, web,
                Login(e.get("WB_LOGIN", ""), e.get("WB_PASS", "")), Sessions(os.path.join(state, "sessions"))).serve_forever()


if __name__ == "__main__":
    main()
