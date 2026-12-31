"""Tests for the website's web process. Runs as root in the test container."""
import re, json, os, socket, struct, subprocess, sys, tempfile, threading, time, unittest, zlib
from datetime import datetime, timedelta
from http.client import HTTPConnection

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "../../lib/modules/87-website"))
import server as s

OWNER, HOST = "me@example.com", "box.tail1.ts.net:9001"
NAME = {"Tailscale-User-Login": OWNER, "Host": HOST}          # the right account, not logged in
GOOD = dict(NAME)                                            # logged in: HttpTest adds the cookie
PASSWORD = "correct horse 9"


class FakeReader:
    """answers like the root reader; counts the calls"""
    def __init__(self, answers=None, delay=0):
        self.answers, self.delay, self.calls = answers or {}, delay, []

    def __call__(self, line):
        self.calls.append(line)
        time.sleep(self.delay)
        a = self.answers.get(line, {"ok": True, "data": {"line": line}})
        if isinstance(a, Exception):
            raise a
        return a


class PeerTest(unittest.TestCase):
    ROW = "  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode\n"

    def row(self, local, rem, uid, st="01"):
        return f"   0: {local} {rem} {st} 00000000:00000000 00:00000000 00000000  {uid}        0 123 1\n"

    def test_finds_the_client_side(self):
        t = self.ROW + self.row("0100007F:4A39", "0100007F:9C40", 991) + self.row("0100007F:9C40", "0100007F:4A39", 0)
        self.assertEqual(s.peer_uid(t, 0x9C40, 0x4A39), 0)
        self.assertEqual(s.peer_uid(t, 0x4A39, 0x9C40), 991)

    def test_unknown_connection(self):
        self.assertIsNone(s.peer_uid(self.ROW, 1, 2))
        self.assertIsNone(s.peer_uid(self.ROW + "garbage\n", 1, 2))
        # the same port on another address is somebody else's connection
        self.assertIsNone(s.peer_uid(self.ROW + self.row("0200007F:9C40", "0100007F:4A39", 0), 0x9C40, 0x4A39))

    def test_v4_in_v6(self):
        m = "0000000000000000FFFF00000100007F"
        self.assertEqual(s.peer_uid(self.ROW + self.row(m + ":9C40", m + ":4A39", 0), 0x9C40, 0x4A39), 0)


class GateTest(unittest.TestCase):
    def setUp(self):
        self.g = s.Gate(OWNER, HOST)

    def test_each_rule(self):
        self.assertTrue(self.g.allowed(0, OWNER, HOST))
        self.assertTrue(self.g.allowed(0, OWNER.upper(), HOST.upper()))
        self.assertFalse(self.g.allowed(1000, OWNER, HOST))
        self.assertFalse(self.g.allowed(None, OWNER, HOST))
        for login in (None, "", "you@example.com", OWNER + ",x", " "):
            self.assertFalse(self.g.allowed(0, login, HOST), login)
        for host in (None, "", "127.0.0.1:19001", "evil.example", HOST[:-5]):
            self.assertFalse(self.g.allowed(0, OWNER, host), host)

    def test_empty_owner_lets_nobody_in(self):
        self.assertFalse(s.Gate("", HOST).allowed(0, "", HOST))


class CacheTest(unittest.TestCase):
    def test_reuses_and_refreshes(self):
        now = [100.0]
        r = FakeReader()
        c = s.TopicCache(r, clock=lambda: now[0])
        a = c.get("docker"); c.get("docker")
        self.assertEqual(r.calls, ["docker"])
        self.assertTrue(a["ok"]); self.assertFalse(a["stale"])
        now[0] += s.TTL["docker"] + 1
        c.get("docker")
        self.assertEqual(len(r.calls), 2)

    def test_a_pull_reads_again_but_not_twice_at_once(self):
        now = [100.0]
        r = FakeReader()
        c = s.TopicCache(r, clock=lambda: now[0])
        c.get("security", again=True)
        now[0] += s.AGAIN - 1; c.get("security", again=True)
        self.assertEqual(len(r.calls), 1, "read a moment ago")
        now[0] += 1; a = c.get("security", again=True)
        self.assertEqual(len(r.calls), 2, "long before its time is up")
        self.assertEqual(a["at"], int(now[0]))
        c.get("security")
        self.assertEqual(len(r.calls), 2, "the others get the new answer")

    def test_one_read_at_a_time(self):
        r = FakeReader(delay=0.2)
        c = s.TopicCache(r)
        ts = [threading.Thread(target=c.get, args=("docker",)) for _ in range(5)]
        [t.start() for t in ts]; [t.join() for t in ts]
        self.assertEqual(r.calls, ["docker"])

    def test_failure_keeps_the_last_value(self):
        now = [100.0]
        r = FakeReader()
        c = s.TopicCache(r, clock=lambda: now[0])
        first = c.get("docker")
        for bad in (OSError("gone"), {"ok": False, "error": "failed"}):
            now[0] += 1000
            r.answers["docker"] = bad
            again = c.get("docker")
            self.assertTrue(again["stale"]); self.assertEqual(again["data"], first["data"]); self.assertEqual(again["at"], first["at"])
        n = len(r.calls); c.get("docker")
        self.assertEqual(len(r.calls), n, "a failure is not asked again at once")

    def test_failure_with_nothing_before(self):
        a = s.TopicCache(FakeReader({"docker": OSError("x")})).get("docker")
        self.assertEqual((a["ok"], a["error"]), (False, "failed"))

    def test_peek_does_not_wait(self):
        c = s.TopicCache(FakeReader(delay=0.5))
        t = time.time(); got = c.many(["docker", "apps"], wait=0.05)
        self.assertLess(time.time() - t, 0.3)
        self.assertEqual(got, {"docker": None, "apps": None})
        time.sleep(1.2)
        self.assertTrue(c.many(["docker"], wait=0.05)["docker"]["ok"])


class ProcTest(unittest.TestCase):
    def test_parse(self):
        self.assertEqual(s.cpu_ticks("cpu  10 0 10 70 10 0 0 0\ncpu0 1\n"), (100, 80))
        m = s.memory("MemTotal: 1000 kB\nMemAvailable: 250 kB\nSwapTotal: 0 kB\nSwapFree: 0 kB\n")
        self.assertEqual((m["ram_pct"], m["swap_pct"], m["ram_used"]), (75.0, 0.0, 750 * 1024))
        route = "Iface Destination Gateway\neth1 0011AA00 0\neth0\t00000000\t0101A8C0\n"
        self.assertEqual(s.default_iface(route), "eth0")
        dev = "Inter-|\n face |\n  eth0: 500 1 0 0 0 0 0 0 900 1 0\n"
        self.assertEqual(s.net_bytes(dev, "eth0"), (500, 900))
        self.assertEqual(s.net_bytes(dev, None), (0, 0))

    def test_sampler_live(self):
        x = s.Sampler(None)
        x.sample(); time.sleep(0.3); x.sample()
        v = x.live()
        for k in ("at", "cpu", "ram_pct", "swap_pct", "load", "rx", "tx", "uptime", "cores", "ram_total"):
            self.assertIn(k, v)
        self.assertTrue(0 <= v["cpu"] <= 100)


class HistoryTest(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.mkdtemp()

    def test_minute_averages(self):
        h = s.History(self.d)
        for i, c in enumerate((10, 20, 30)):
            h.add(6000 + i * 10, (c, 50, 0, 0, 0))
        self.assertEqual(h.series("1h", now=6100)["points"], [])
        h.add(6060, (90, 50, 0, 0, 0))
        p = h.series("1h", now=6100)["points"]
        self.assertEqual(p, [[6000, 20, 50, 0, 0, 0]])

    def test_survives_restart_and_damage(self):
        h = s.History(self.d)
        for t in range(0, 1200, 30):
            h.add(900_000 + t, (10, 20, 30, 40, 50))
        n = len(h.series("1h", now=901_200)["points"])
        self.assertGreater(n, 15)
        with open(os.path.join(self.d, "minute"), "a") as f:
            f.write("broken line\n901170,nan,1,1,1,1\n12")
        self.assertEqual(len(s.History(self.d).series("1h", now=901_200)["points"]), n)
        self.assertEqual(len(h.series("30d", now=901_200)["points"]), 1)

    def test_trims(self):
        h = s.History(self.d)
        for i in range(s.KEEP["minute"] * 2):
            h.add(1_000_020 + i * 60, (1, 1, 1, 1, 1))
        with open(os.path.join(self.d, "minute")) as f:
            self.assertLessEqual(sum(1 for _ in f), s.KEEP["minute"] * 1.5 + 1)
        end = 1_000_020 + s.KEEP["minute"] * 2 * 60
        r = h.series("24h", now=end)
        self.assertLessEqual(len(r["points"]), 300)
        self.assertGreaterEqual(r["points"][0][0], end - 86400 - r["step"])

    def test_clock_goes_back(self):
        h = s.History(self.d)
        h.add(9000, (1, 1, 1, 1, 1)); h.add(3000, (5, 1, 1, 1, 1)); h.add(3060, (1, 1, 1, 1, 1))
        self.assertEqual([p[0] for p in h.series("1h", now=3100)["points"]], [3000])

    def test_a_folder_that_cannot_be_written(self):
        h = s.History("/proc/nope")
        h.add(6000, (1, 1, 1, 1, 1)); h.add(6060, (1, 1, 1, 1, 1))
        self.assertEqual(len(h.series("1h", now=6100)["points"]), 1)


def topics(**change):
    t = {
        "services": {"systemd": True, "failed": [], "running": []},
        "disks": {"limit": 90, "forecast_days": 14, "items": [{"mount": "/", "used": 50, "size": 100, "forecast": "flat", "days": None}]},
        "alerts": {"ram_free_pct": 10, "active": []},
        "docker": {"state": "ready", "containers": []},
        "apps": {"docker": "ready", "apps": []},
        "databases": {"state": "healthy"},
        "security": {"items": [{"id": "x", "level": "WARN", "title": "w"}]},
        "updates": {"security": 0, "reboot": False},
        "backups": {"db": {"schedule": "off", "last_at": "", "last_result": ""}, "server": {"schedule": "off", "last_at": "", "last_result": ""}},
    }
    t.update(change)
    return {k: v if v is None or "ok" in v else {"ok": True, "stale": False, "at": 1, "data": v} for k, v in t.items()}


class OverallTest(unittest.TestCase):
    LIVE = {"ram_pct": 40}

    def check(self, level, code, live=None, **change):
        o = s.overall(topics(**change), live or self.LIVE)
        self.assertEqual((o["level"], [r["code"] for r in o["reasons"]]), (level, code if isinstance(code, list) else [code]))
        return o

    def test_fine(self):
        self.check("fine", [])

    def test_problems(self):
        self.check("problem", "service_failed", services={"systemd": True, "failed": ["nginx"], "running": []})
        self.check("problem", "disk_full", disks={"limit": 90, "forecast_days": 14, "items": [{"mount": "/", "used": 95, "size": 100, "forecast": "flat", "days": None}]})
        self.check("problem", "ram_full", live={"ram_pct": 95})
        app = {"name": "shop", "state": "down"}
        self.check("problem", "app_down", apps={"docker": "ready", "apps": [app]},
                   docker={"state": "ready", "containers": [{"name": "sm-shop-api-1", "owner": "Deploy: shop", "down": True, "health": ""}]})
        self.check("problem", "container_down", docker={"state": "ready", "containers": [{"name": "x", "owner": "", "down": True, "health": ""}]})
        self.check("problem", "container_unhealthy", docker={"state": "ready", "containers": [{"name": "x", "owner": "", "down": False, "health": "unhealthy"}]})
        self.check("problem", "security", security={"items": [{"id": "uid0", "level": "CRIT", "title": "t"}]})

    def test_docker_stopped(self):
        self.check("problem", "docker_stopped", docker={"state": "stopped", "containers": []}, databases={"state": "stopped"})
        self.check("fine", [], docker={"state": "stopped", "containers": []}, databases={"state": "none"})
        self.check("fine", [], docker={"state": "none", "containers": []}, databases={"state": "none"})

    def test_database_stopped_on_purpose_is_fine(self):
        pg = {"name": "server-manager-postgres", "owner": "Database", "down": False, "health": "", "on_purpose": True}
        self.check("fine", [], docker={"state": "ready", "containers": [pg]}, databases={"state": "unhealthy"})
        self.check("problem", "database_down", databases={"state": "unhealthy"})

    def test_look(self):
        self.check("look", "reboot", updates={"security": 0, "reboot": True})
        self.check("look", "security_updates", updates={"security": 3, "reboot": False},
                   security={"items": [{"id": "secupd", "level": "CRIT", "title": "3 waiting"}]})
        self.check("look", "disk_forecast", disks={"limit": 90, "forecast_days": 14, "items": [{"mount": "/", "used": 50, "size": 100, "forecast": "grow", "days": 5}]})
        off = {"schedule": "off", "last_at": "", "last_result": ""}
        old = (datetime.now() - timedelta(days=3)).strftime("%Y-%m-%d %H:%M")
        new = (datetime.now() - timedelta(hours=25)).strftime("%Y-%m-%d %H:%M")
        self.check("look", "backup_failed", backups={"db": {"schedule": "03:00", "last_at": new, "last_result": "FAILED", "last_text": "x"}, "server": off})
        self.check("look", "backup_late", backups={"db": off, "server": {"schedule": "03:00", "last_at": old, "last_result": "OK"}})
        self.check("fine", [], backups={"db": {"schedule": "03:00", "last_at": new, "last_result": "OK"}, "server": off})

    def test_not_readable_is_never_fine(self):
        self.check("unknown", "unreadable", services={"ok": False, "error": "failed", "stale": False, "at": 0})
        self.check("unknown", "unreadable", docker={"ok": True, "stale": True, "at": 1, "data": {"state": "ready", "containers": []}})
        self.check("unknown", "unreadable", updates={"wrong": 1})
        o = self.check("checking", [], security=None)
        self.assertEqual(o["pending"], ["security"])
        self.check("problem", "service_failed", security=None, services={"systemd": True, "failed": ["a"], "running": []})


class PasswordTest(unittest.TestCase):
    def test_hash(self):
        a, b = s.hash_password("รหัส ผ่าน 1"), s.hash_password("รหัส ผ่าน 1")
        self.assertNotEqual(a, b, "salted")
        self.assertRegex(a, r"^[a-z0-9:]+$")                  # safe in web.conf
        self.assertTrue(s.check_password("รหัส ผ่าน 1", a))
        self.assertFalse(s.check_password("รหัส ผ่าน 2", a))
        for bad in ("", "x", "scrypt:1:2", "scrypt:a:b:c:d:e"):
            self.assertFalse(s.check_password("", bad), bad)

    def test_wrong_tries_must_wait(self):
        now = [1000.0]; l = s.Login("me", s.hash_password(PASSWORD), clock=lambda: now[0])
        for _ in range(5):
            self.assertEqual(l.wait(), 0); self.assertFalse(l.check("me", "no"))
        self.assertEqual(l.wait(), 30)
        self.assertFalse(l.check("me", PASSWORD), "even the right one waits")
        now[0] += 30; self.assertFalse(l.check("me", "no")); self.assertEqual(l.wait(), 60, "longer each time")
        now[0] += 60; self.assertTrue(l.check("me", PASSWORD)); self.assertFalse(l.check("me", "no")); self.assertEqual(l.wait(), 0, "starts over")

    def test_wait_has_a_limit(self):
        now = [0.0]; l = s.Login("me", s.hash_password(PASSWORD), clock=lambda: now[0])
        for _ in range(40):
            now[0] += l.wait(); l.check("me", "no")
        self.assertEqual(l.wait(), 900)

    def test_name_and_no_login_set(self):
        self.assertFalse(s.Login("me", s.hash_password(PASSWORD)).check("you", PASSWORD))
        for l in (s.Login("", ""), s.Login("me", ""), s.Login("", s.hash_password(""))):
            self.assertFalse(l.ready); self.assertFalse(l.check("", "")); self.assertFalse(l.check("me", ""))


class SessionTest(unittest.TestCase):
    def setUp(self):
        self.dir = os.path.join(tempfile.mkdtemp(), "sessions"); self.x = s.Sessions(self.dir)

    def test_lives_on_disk_without_the_token(self):
        t = self.x.make("iPhone", "100.1.1.1")
        self.assertTrue(self.x.known(t)); self.assertTrue(s.Sessions(self.dir).known(t), "after a restart")
        f, = os.listdir(self.dir)
        self.assertNotIn(t, f + s._read(os.path.join(self.dir, f)))
        self.assertEqual(os.stat(self.dir).st_mode & 0o777, 0o700)

    def test_never_expires(self):
        t = self.x.make("a", ""); f = os.path.join(self.dir, os.listdir(self.dir)[0])
        os.utime(f, (1, 1)); self.assertTrue(self.x.known(t))
        self.assertGreater(os.stat(f).st_mtime, time.time() - 5, "last used is noted")

    def test_wrong_tokens(self):
        t = self.x.make("a", "")
        for bad in (None, "", "x", "../" + t, t + "x", os.listdir(self.dir)[0], "\ud800", "ก"):
            self.assertFalse(self.x.known(bad), repr(bad))

    def test_list_and_kick(self):
        a, b, c = (self.x.make(n, "100.1.1.1") for n in ("one\x1b[31m\ttab", "two", "three"))
        rows = self.x.list()
        self.assertEqual(len(rows), 3); self.assertEqual({len(r["id"]) for r in rows}, {12})
        self.assertNotIn("\x1b", "".join(r["device"] for r in rows)); self.assertNotIn("\t", "".join(r["device"] for r in rows))
        self.x.kick(next(r["id"] for r in rows if r["device"] == "two"))
        self.assertEqual([self.x.known(t) for t in (a, b, c)], [True, False, True])
        for bad in ("", "*", "..", "zz"):
            self.x.kick(bad)
        self.assertTrue(self.x.known(a))
        self.x.kick("all"); self.assertEqual(self.x.list(), []); self.assertFalse(self.x.known(a))

    def test_a_damaged_file_is_listed_and_can_be_kicked(self):
        self.x.make("a", ""); f = os.path.join(self.dir, os.listdir(self.dir)[0]); os.truncate(f, 3)
        self.assertEqual(len(self.x.list()), 1); self.x.kick(self.x.list()[0]["id"]); self.assertEqual(self.x.list(), [])

    def test_device_names(self):
        ip = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_7 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Mobile/15E148 Safari/604.1"
        mac = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36"
        droid = "Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Mobile Safari/537.36"
        edge = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36 Edg/140.0.0.0"
        self.assertEqual([s.device(x) for x in (ip, mac, droid, edge, "curl/8", "", None)],
                         ["iPhone, Safari", "Mac, Chrome", "Android, Chrome", "Windows, Edge", "Unknown device", "Unknown device", "Unknown device"])


class HttpTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.reader = FakeReader({"log nope": {"ok": False, "error": "unknown"}, "ports": {"ok": False, "error": "failed"}})
        cls.web = tempfile.mkdtemp()
        for f in s.FILES.values():
            with open(os.path.join(cls.web, f[0]), "w") as h:
                h.write("content of " + f[0])
        os.chmod(cls.web, 0o755)
        sampler = s.Sampler(s.History(tempfile.mkdtemp())); sampler.sample(); time.sleep(0.05); sampler.sample()
        cls.srv = s.make_server(0, s.Gate(OWNER, HOST), s.TopicCache(cls.reader), sampler, cls.web,
                                s.Login("me", s.hash_password(PASSWORD)), s.Sessions(os.path.join(tempfile.mkdtemp(), "sessions")))
        cls.port = cls.srv.server_address[1]
        cls.srv.daemon_threads = False                  # server_close waits for the answers under way
        threading.Thread(target=cls.srv.serve_forever, daemon=True).start()
        cls.addClassCleanup(cls.srv.server_close); cls.addClassCleanup(cls.srv.shutdown)     # last one first
        cls.stored = cls.srv.login.stored
        GOOD["Cookie"] = "x=1; " + s.COOKIE + "=" + cls.srv.sessions.make("test", "")

    def setUp(self):
        self.srv.login = s.Login("me", self.stored)

    def post(self, path, body, headers=NAME, **more):
        body = body if isinstance(body, bytes) else json.dumps(body).encode()
        h = {**headers, "Origin": "https://" + HOST, "Content-Type": "application/json", "Content-Length": str(len(body)),
             **{k.replace("_", "-"): v for k, v in more.items()}}
        c = HTTPConnection("127.0.0.1", self.port, timeout=5)
        c.putrequest("POST", path, skip_host=True, skip_accept_encoding=True)
        for k, v in h.items():
            if v is not None: c.putheader(k, v)
        c.endheaders(body)
        r = c.getresponse(); b = r.read(); c.close()
        return r, b

    def test_api_needs_a_session(self):
        for p in ("/api/live", "/api/state", "/api/topic/docker", "/api/history?range=1h", "/api/log?id=system", "/api/nope"):
            for h in (NAME, {**NAME, "Cookie": s.COOKIE + "=nope"}):
                r, b = self.ask(p, h)
                self.assertEqual((r.status, json.loads(b)["error"]), (401, "login"), p)
        for p in s.FILES:
            self.assertEqual(self.ask(p, NAME)[0].status, 200, p)

    def test_log_in_and_out(self):
        r, _ = self.post("/api/login", {"user": "me", "password": PASSWORD}, User_Agent="Mozilla (iPhone)", X_Forwarded_For="100.9.9.9")
        self.assertEqual(r.status, 200)
        cookie = r.getheader("Set-Cookie")
        for part in ("__Host-", "; Secure", "; HttpOnly", "; SameSite=Strict", "; Path=/", "; Max-Age=34560000"):
            self.assertIn(part, cookie)
        me = {**NAME, "Cookie": cookie.split(";")[0]}
        self.assertEqual(self.ask("/api/live", me)[0].status, 200)
        self.assertIn(me["Cookie"], self.ask("/api/state", me)[0].getheader("Set-Cookie"), "the browser's 400 days start again")
        self.assertIn(("iPhone", "100.9.9.9"), [(x["device"], x["ip"]) for x in self.srv.sessions.list()])
        self.assertEqual(self.ask("/api/live", {**me, "Tailscale-User-Login": "you@example.com"})[0].status, 403, "a cookie alone is not enough")
        r, _ = self.post("/api/logout", {}, me)
        self.assertEqual(r.status, 200); self.assertIn("Max-Age=0", r.getheader("Set-Cookie"))
        self.assertEqual(self.ask("/api/live", me)[0].status, 401)

    def test_kicked_at_once(self):
        t = self.srv.sessions.make("kick me", ""); me = {**NAME, "Cookie": s.COOKIE + "=" + t}
        self.assertEqual(self.ask("/api/live", me)[0].status, 200)
        s.Sessions(self.srv.sessions.folder).kick(s.Sessions.name(t)[:12])       # another process: the menu
        self.assertEqual(self.ask("/api/live", me)[0].status, 401)

    def test_wrong_log_in(self):
        for u, p in (("me", "x"), ("you", PASSWORD), ("me", ""), ("ME", PASSWORD)):
            r, b = self.post("/api/login", {"user": u, "password": p})
            self.assertEqual((r.status, json.loads(b)["error"], r.getheader("Set-Cookie")), (401, "wrong", None))
        self.post("/api/login", {"user": "me", "password": "x"})
        r, b = self.post("/api/login", {"user": "me", "password": PASSWORD})
        self.assertEqual((r.status, json.loads(b)["error"]), (429, "wait")); self.assertGreater(json.loads(b)["seconds"], 0)

    def test_strange_log_in(self):
        ok = {"user": "me", "password": PASSWORD}
        self.assertEqual(self.post("/api/login", ok, Origin="https://box.tail1.ts.net:8443")[0].status, 403, "another app on this server")
        self.assertEqual(self.post("/api/login", ok, Origin=None)[0].status, 403)
        for body in (b"", b"oops", b"[]", b"{}", b'{"user":1,"password":[]}', b'{"user":"me","password":"\\ud800"}'):
            self.assertIn(self.post("/api/login", body)[0].status, (400, 401), body)
        self.assertEqual(self.post("/api/login", b"", Content_Length="999999999")[0].status, 400)
        self.assertEqual(self.post("/api/login", b"", Content_Length="-5")[0].status, 400)
        self.assertEqual(self.post("/api/login", ok, {**NAME, "Tailscale-User-Login": "you@example.com"})[0].status, 403)

    def test_no_login_set(self):
        self.srv.login = s.Login("", "")
        for r, b in (self.ask("/api/live"), self.post("/api/login", {"user": "", "password": ""})):
            self.assertEqual((r.status, json.loads(b)["error"]), (401, "no-login-set"))

    def ask(self, path, headers=GOOD, method="GET"):
        c = HTTPConnection("127.0.0.1", self.port, timeout=5)
        c.putrequest(method, path, skip_host=True, skip_accept_encoding=True)
        for k, v in headers.items():
            c.putheader(k, v)
        c.endheaders()
        r = c.getresponse(); body = r.read(); c.close()
        return r, body

    def test_only_on_this_server(self):
        self.assertEqual(self.srv.server_address[0], "127.0.0.1")

    def test_pages(self):
        r, b = self.ask("/")
        self.assertEqual((r.status, b), (200, b"content of index.html"))
        self.assertIn("default-src 'none'", r.getheader("Content-Security-Policy"))
        self.assertEqual(r.getheader("X-Content-Type-Options"), "nosniff")
        for p in s.FILES:
            self.assertEqual(self.ask(p)[0].status, 200, p)
        for p in ("/server.py", "/../server.py", "/%2e%2e/server.py", "//etc/passwd", "/api", "/api/topic/", "/api/topic/passwd", "/api/topic/log", "/x"):
            self.assertEqual(self.ask(p)[0].status, 404, p)

    def test_thai_font_comes_from_here(self):
        r, _ = self.ask("/noto-sans-thai.woff2")
        self.assertEqual((r.status, r.getheader("Content-Type")), (200, "font/woff2"))
        self.assertIn("max-age=", r.getheader("Cache-Control"))
        self.assertIn("font-src 'self'", self.ask("/")[0].getheader("Content-Security-Policy"))
        with open(os.path.join(os.path.dirname(os.path.abspath(s.__file__)), "web", "app.css"), encoding="utf-8") as h:
            css = h.read()
        for ref in re.findall(r'url\("?([^")]+)', css):
            self.assertIn(ref, s.FILES)
        for var in ("--font:", "--mono:"):
            self.assertTrue(css.split(var)[1].startswith('"Noto Sans Thai",'), var)

    def test_home_screen_icon_is_a_whole_picture(self):
        web = os.path.join(os.path.dirname(os.path.abspath(s.__file__)), "web")
        for size in (180, 512):
            with open(os.path.join(web, f"home-{size}.png"), "rb") as h:
                b = h.read()
            self.assertEqual(struct.unpack(">IIBB", b[16:26]), (size, size, 8, 2))       # RGB: iOS shows see-through as black
            rows = zlib.decompress(b[b.index(b"IDAT") + 4:-16])                          # one IDAT, rows without a filter
            corners = [rows[y * (size * 3 + 1) + 1 + x * 3:][:3] for y in (0, size - 1) for x in (0, size - 1)]
            self.assertNotIn(b"\xff\xff\xff", corners)

    def test_real_page_is_complete(self):
        web = os.path.join(os.path.dirname(os.path.abspath(s.__file__)), "web")
        self.assertEqual({f[0] for f in s.FILES.values()}, set(os.listdir(web)))
        for f in ("index.html", "manifest.webmanifest"):
            with open(os.path.join(web, f), encoding="utf-8") as h:
                for ref in re.findall(r'(?:src|href)"?[=:] ?"(/?[^"#]+)"', h.read()):
                    self.assertIn("/" + ref.lstrip("/"), s.FILES, f)

    def test_api(self):
        r, b = self.ask("/api/topic/docker")
        self.assertEqual(json.loads(b)["data"], {"line": "docker"})
        self.assertEqual(r.getheader("Cache-Control"), "no-store")
        self.assertIn("cpu", json.loads(self.ask("/api/live")[1]))
        self.assertEqual(json.loads(self.ask("/api/history?range=24h")[1])["range"], "24h")
        self.assertEqual(self.ask("/api/history?range=9y")[0].status, 404)
        self.assertEqual(json.loads(self.ask("/api/topic/ports")[1])["error"], "failed")
        self.assertIn(json.loads(self.ask("/api/state")[1])["level"], ("unknown", "checking"))

    def test_logs(self):
        self.assertEqual(json.loads(self.ask("/api/log?id=svc%3Assh")[1])["data"], {"line": "log svc:ssh"})
        for q in ("", "?id=", "?id=nope", "?id=a%0Asystem", "?id=" + "a" * 500):
            self.assertEqual(self.ask("/api/log" + q)[0].status, 404, q)
        self.assertFalse([c for c in self.reader.calls if "\n" in c or len(c) > 400])

    def test_refusals(self):
        bad = [{}, {"Host": HOST}, {**GOOD, "Tailscale-User-Login": "you@example.com"}, {**GOOD, "Host": "127.0.0.1"}]
        for h in bad:
            for p in ("/", "/api/live", "/nope"):
                r, b = self.ask(p, h)
                self.assertEqual(r.status, 403, (p, h)); self.assertNotIn(b"tail", b)

    def test_two_names_are_refused(self):
        c = socket.create_connection(("127.0.0.1", self.port))
        c.sendall(f"GET / HTTP/1.1\r\nHost: {HOST}\r\nTailscale-User-Login: {OWNER}\r\nTailscale-User-Login: x\r\nConnection: close\r\n\r\n".encode())
        self.assertIn(b" 403 ", c.recv(200)); c.close()

    def test_methods(self):
        for m in ("POST", "PUT", "DELETE", "OPTIONS", "PATCH"):
            self.assertEqual(self.ask("/", method=m)[0].status, 405, m)
            self.assertEqual(self.ask("/", {}, method=m)[0].status, 403, m)
            self.assertEqual(self.ask("/api/live", method=m)[0].status, 405, m)
        for m in ("GET", "PUT", "DELETE"):
            self.assertNotEqual(self.ask("/api/logout", method=m)[0].status, 200, m)
        r, b = self.ask("/", method="HEAD")
        self.assertEqual((r.status, b), (200, b""))

    def test_a_normal_user_with_the_right_name_is_refused(self):
        code = ("import http.client as h,sys;c=h.HTTPConnection('127.0.0.1',%d);"
                "c.putrequest('GET','/api/live',skip_host=True);c.putheader('Host','%s');"
                "c.putheader('Tailscale-User-Login','%s');c.putheader('Cookie','%s');c.endheaders();print(c.getresponse().status)" % (self.port, HOST, OWNER, GOOD["Cookie"]))
        run = lambda **k: subprocess.run([sys.executable, "-c", code], capture_output=True, text=True, cwd="/", **k).stdout.strip()
        self.assertEqual(run(), "200", "root, like tailscaled")
        self.assertEqual(run(user="nobody"), "403", "anybody else")


class SocketReaderTest(unittest.TestCase):
    def serve(self, reply):
        path = os.path.join(tempfile.mkdtemp(), "s"); l = socket.socket(socket.AF_UNIX); l.bind(path); l.listen()
        got = []
        def run():
            with l, l.accept()[0] as c, c.makefile("rb") as f:
                got.append(f.readline()); c.sendall(reply)
        # a thread that still writes to stderr when Python ends makes it crash (exit 134)
        t = threading.Thread(target=run, daemon=True); t.start(); self.addCleanup(t.join, 5)
        return path, got

    def test_asks_and_reads(self):
        path, got = self.serve(b'{"ok":true,"data":[1]}\n')
        self.assertEqual(s.SocketReader(path)("docker"), {"ok": True, "data": [1]})
        self.assertEqual(got, [b"docker\n"])

    def test_bad_answers_raise(self):
        for reply in (b"", b"oops", b"[1]"):
            with self.assertRaises((ValueError, OSError)):
                s.SocketReader(self.serve(reply)[0])("docker")
        with self.assertRaises(OSError):
            s.SocketReader("/nope")("docker")


class CommandTest(unittest.TestCase):
    """what the menu runs"""
    def run_it(self, *a, given=""):
        return subprocess.run([sys.executable, "-I", "-B", s.__file__, *a], input=given, capture_output=True, text=True)

    def test_hash(self):
        out = self.run_it("hash", given="pass word 1\n").stdout.strip()
        self.assertTrue(s.check_password("pass word 1", out))

    def test_sessions_from_stdin(self):
        d = os.path.join(tempfile.mkdtemp(), "sessions"); s.Sessions(d).make("iPhone", "100.1.1.1")
        code = s._read(s.__file__)
        run = lambda *a: subprocess.run([sys.executable, "-I", "-", *a], input=code, capture_output=True, text=True).stdout
        f = run("sessions", d).rstrip("\n").split("\t")
        self.assertEqual((len(f), len(f[0]), f[3], f[4]), (5, 12, "iPhone", "100.1.1.1"))
        run("kick", d, f[0]); self.assertEqual(run("sessions", d), "")
        self.assertEqual(run("sessions", d + "/none"), "")


if __name__ == "__main__":
    r = unittest.main(exit=False, verbosity=0).result
    bad = len(r.failures) + len(r.errors)
    print(f"---- {r.testsRun - bad}/{r.testsRun} passed")
    sys.exit(bad > 0)
