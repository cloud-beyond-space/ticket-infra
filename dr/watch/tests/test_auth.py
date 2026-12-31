import json
import threading
import unittest
import urllib.error
import urllib.request
from http.server import ThreadingHTTPServer

from drwatch import auth
from drwatch.server import make_handler
from drwatch.store import Store

# 테스트에서만 쓰는 값이다. 실제 계정이 아니다
NAME, PASSWORD = "tester", "test-only-value-1"


class Password(unittest.TestCase):
    def test_해시와_확인(self):
        salt, digest = auth.hash_password(PASSWORD)
        self.assertNotIn(PASSWORD, salt + digest)
        self.assertTrue(auth.verify(PASSWORD, salt, digest))
        self.assertFalse(auth.verify(PASSWORD + "x", salt, digest))
        self.assertNotEqual(auth.hash_password(PASSWORD)[1], digest)  # 소금이 매번 다르다

    def test_세션은_시간이_지나면_끝난다(self):
        now = [1000.0]
        s = auth.Sessions(hours=1, clock=lambda: now[0])
        token = s.create(NAME)
        self.assertEqual(s.user(token), NAME)
        self.assertIsNone(s.user("없는 값"))
        now[0] += 3601
        self.assertIsNone(s.user(token))

    def test_연달아_틀리면_잠깐_막는다(self):
        now = [0.0]
        t = auth.Throttle(limit=2, wait=30, clock=lambda: now[0])
        t.fail("a"); self.assertFalse(t.blocked("a"))
        t.fail("a"); self.assertTrue(t.blocked("a"))
        self.assertFalse(t.blocked("b"))
        now[0] += 31
        self.assertFalse(t.blocked("a"))

    def test_쿠키_읽기(self):
        self.assertEqual(auth.cookie_token(f"x=1; {auth.COOKIE}=abc; y=2"), "abc")
        self.assertIsNone(auth.cookie_token("x=1"))
        self.assertIsNone(auth.cookie_token(None))


class FakeCollector:
    snapshot = None
    judge_manual = False


class Server(unittest.TestCase):
    def setUp(self):
        self.store = Store(":memory:")
        cfg = {"port": 0, "phase_labels": {}, "links": {}, "service": {"host": "x"},
               "dr_scripts": {"repo_dir": "없는 폴더"}}
        self.httpd = ThreadingHTTPServer(("127.0.0.1", 0), make_handler(cfg, self.store, FakeCollector()))
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()
        self.base = f"http://127.0.0.1:{self.httpd.server_address[1]}"
        self.addCleanup(self.httpd.server_close)
        self.addCleanup(self.httpd.shutdown)

    def call(self, path, body=None, cookie=None):
        headers = {"X-DRWatch": "1", "Content-Type": "application/json"}
        if cookie:
            headers["Cookie"] = cookie
        req = urllib.request.Request(self.base + path, data=None if body is None else json.dumps(body).encode(),
                                     headers=headers, method="GET" if body is None else "POST")
        try:
            with urllib.request.urlopen(req, timeout=5) as r:
                return r.status, json.loads(r.read()), r.headers.get("Set-Cookie")
        except urllib.error.HTTPError as e:
            return e.code, json.loads(e.read()), None

    def test_계정이_없으면_로그인_없이_열린다(self):
        self.assertEqual(self.call("/api/session")[1], {"required": False, "user": None})
        self.assertEqual(self.call("/api/state")[0], 200)

    def test_계정이_있으면_로그인해야_한다(self):
        self.store.save_user(NAME, *auth.hash_password(PASSWORD))
        self.assertEqual(self.call("/api/session")[1], {"required": True, "user": None})
        self.assertEqual(self.call("/api/state")[0], 401)
        self.assertEqual(self.call("/api/judge", {"on": True})[0], 401)
        self.assertEqual(self.call("/api/login", {"name": NAME, "password": "틀린 값"})[0], 401)
        code, body, cookie = self.call("/api/login", {"name": NAME, "password": PASSWORD})
        self.assertEqual((code, body["user"]), (200, NAME))
        self.assertIn("HttpOnly", cookie)
        self.assertIn("SameSite=Strict", cookie)
        token = cookie.split(";")[0]
        self.assertEqual(self.call("/api/state", cookie=token)[0], 200)
        self.assertEqual(self.call("/api/session", cookie=token)[1]["user"], NAME)
        self.call("/api/logout", {}, cookie=token)
        self.assertEqual(self.call("/api/state", cookie=token)[0], 401)

    def test_전환_시작은_로그인해야_하고_잠금을_지킨다(self):
        code, body, _ = self.call("/api/run", {"kind": "failover"})          # 계정이 없으면 실행할 수 없다
        self.assertEqual(code, 409)
        self.assertIn("로그인", body["error"])
        code, body, _ = self.call("/api/run", {"kind": "failover", "force": True, "reason": "사유를 적어도"})
        self.assertEqual(code, 409)                                           # 설정이 없거나 로그인이 없으면 못 푼다
        self.store.save_user(NAME, *auth.hash_password(PASSWORD))
        self.assertEqual(self.call("/api/run", {"kind": "failover"})[0], 401)  # 계정이 있으면 로그인부터
        token = self.call("/api/login", {"name": NAME, "password": PASSWORD})[2].split(";")[0]
        gates = self.call("/api/run", cookie=token)[1]["gates"]
        self.assertFalse(gates["failover"]["ok"])
        self.assertEqual(self.store.launches(), [])

    def test_확인한_사람은_로그인한_계정으로_남는다(self):
        self.store.save_user(NAME, *auth.hash_password(PASSWORD))
        alert = self.store.add_alert("2026-12-29T03:00:00Z", "region-down", "us-east-1", "")
        token = self.call("/api/login", {"name": NAME, "password": PASSWORD})[2].split(";")[0]
        self.assertEqual(self.call(f"/api/alerts/{alert}/ack", {"who": "다른 이름"}, cookie=token)[0], 200)
        self.assertEqual(self.store.alerts()[0]["acked_by"], NAME)
        self.assertEqual(self.call(f"/api/alerts/{alert}/ack", {}, cookie=token)[0], 409)  # 두 번 확인은 안 된다


if __name__ == "__main__":
    unittest.main()
