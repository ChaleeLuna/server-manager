"""Tests for the website's web process. Runs as root in the test container."""
import re, json, os, socket, subprocess, sys, tempfile, threading, time, unittest
from datetime import datetime, timedelta
from http.client import HTTPConnection

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "../../lib/modules/87-website"))
import server as s

OWNER, HOST = "me@example.com", "box.tail1.ts.net:9001"
GOOD = {"Tailscale-User-Login": OWNER, "Host": HOST}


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
        cls.srv = s.make_server(0, s.Gate(OWNER, HOST), s.TopicCache(cls.reader), sampler, cls.web)
        cls.port = cls.srv.server_address[1]
        threading.Thread(target=cls.srv.serve_forever, daemon=True).start()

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
        r, b = self.ask("/", method="HEAD")
        self.assertEqual((r.status, b), (200, b""))

    def test_a_normal_user_with_the_right_name_is_refused(self):
        code = ("import http.client as h,sys;c=h.HTTPConnection('127.0.0.1',%d);"
                "c.putrequest('GET','/api/live',skip_host=True);c.putheader('Host','%s');"
                "c.putheader('Tailscale-User-Login','%s');c.endheaders();print(c.getresponse().status)" % (self.port, HOST, OWNER))
        run = lambda **k: subprocess.run([sys.executable, "-c", code], capture_output=True, text=True, cwd="/", **k).stdout.strip()
        self.assertEqual(run(), "200", "root, like tailscaled")
        self.assertEqual(run(user="nobody"), "403", "anybody else")


class SocketReaderTest(unittest.TestCase):
    def serve(self, reply):
        path = os.path.join(tempfile.mkdtemp(), "s"); l = socket.socket(socket.AF_UNIX); l.bind(path); l.listen()
        got = []
        def run():
            c, _ = l.accept(); got.append(c.makefile("rb").readline()); c.sendall(reply); c.close()
        threading.Thread(target=run, daemon=True).start()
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


if __name__ == "__main__":
    r = unittest.main(exit=False, verbosity=0).result
    bad = len(r.failures) + len(r.errors)
    print(f"---- {r.testsRun - bad}/{r.testsRun} passed")
    sys.exit(bad > 0)
