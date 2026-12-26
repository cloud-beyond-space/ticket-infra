#!/usr/bin/env python3
"""DR 트래픽 발생기: 실제 사용자처럼 서비스 도메인에 계속 요청하고, 요청마다 기록한다.

  읽기  매 READ_INTERVAL초  GET /api/version(응답 사이트) · /api/shows?status=ON_SALE
  예매  매 BOOK_INTERVAL초  로그인 → 대기열 → 좌석 1석 선점 → 예매 확정 → 바로 취소

  python3 dr/traffic/traffic.py run [--base URL] [--minutes N]   발생 (Ctrl+C 로 끝)
  python3 dr/traffic/traffic.py summary [로그 폴더]               구간 요약 (첫 실패 · 다시 첫 성공 · 사이트별 구간 · 예매 수)

기록 (dr/traffic/logs/<시작시각>/)
  requests.tsv      요청마다: UTC, KST, 종류, HTTP, 걸린 ms, 응답 사이트, 결과(ok|fail|maint|neterr), 내용
  reservations.tsv  예매 확정 · 취소마다: UTC, 예매 코드, 상태, 응답 사이트
                    → 전환 뒤 Azure DB 와 대조해 사라진 확정 예매 · 이중 예매를 센다

  - DNS 는 매 요청 새로 찾는다(연결 재사용 없음). Route 53 전환을 사용자처럼 따라간다
  - 세션이 끊기면(401) 다시 로그인, 대기열 토큰이 사라지면(Redis 는 복제 안 됨) 다시 줄 선다
  - 점검 화면(503 + "점검")은 maint 로 따로 센다
  - 계정: TRAFFIC_EMAIL(기본 dr-traffic@nyannyanpunch.cloud), 비밀번호 TRAFFIC_PASSWORD(없으면 SMOKE_PASSWORD). 없으면 가입
  - 표준 라이브러리만 쓴다. 운영자 PC 와 다른 PC(또는 서울 밖 VM)에서 돌리는 것을 권한다
"""
import argparse, csv, http.cookiejar, json, os, signal, ssl, sys, threading, time, urllib.error, urllib.request, uuid
from datetime import datetime, timezone, timedelta

KST = timezone(timedelta(hours=9))
HERE = os.path.dirname(os.path.abspath(__file__))
stop = threading.Event()
lock = threading.Lock()
SITE = {"v": "-"}   # 마지막으로 확인한 응답 사이트(읽기 스레드가 갱신, 모든 기록에 씀)


def now():
    t = datetime.now(timezone.utc)
    return t.strftime("%Y-%m-%dT%H:%M:%S.%f")[:-3] + "Z", t.astimezone(KST).strftime("%H:%M:%S")


class Log:
    def __init__(self, d):
        os.makedirs(d, exist_ok=True)
        self.req = open(os.path.join(d, "requests.tsv"), "a", newline="", buffering=1, encoding="utf-8")
        self.res = open(os.path.join(d, "reservations.tsv"), "a", newline="", buffering=1, encoding="utf-8")
        if self.req.tell() == 0:
            self.req.write("utc\tkst\tkind\thttp\tms\tsite\tresult\tdetail\n")
        if self.res.tell() == 0:
            self.res.write("utc\tcode\tstatus\tsite\n")

    def r(self, kind, code, ms, site, result, detail=""):
        u, k = now()
        detail = " ".join(str(detail).split())   # 탭 · 줄바꿈이 섞이면 TSV 가 깨진다(예외 메시지)
        with lock:
            self.req.write(f"{u}\t{k}\t{kind}\t{code}\t{ms}\t{site}\t{result}\t{detail}\n")
        if result != "ok" or kind.startswith("book."):
            print(f"{k} {kind:<14} {code:<4} {result:<6} {site:<10} {detail}", flush=True)

    def b(self, code, status, site):
        u, _ = now()
        with lock:
            self.res.write(f"{u}\t{code}\t{status}\t{site}\n")


class Client:
    """요청마다 새 연결(새 DNS 조회). 쿠키 · CSRF · 대기열 토큰을 들고 다닌다."""

    def __init__(self, base, log):
        self.base, self.log = base.rstrip("/"), log
        self.jar = http.cookiejar.CookieJar()
        ctx = ssl.create_default_context()
        self.op = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(self.jar),
                                              urllib.request.HTTPSHandler(context=ctx))
        self.csrf = self.qtok = None

    @property
    def site(self):
        return SITE["v"]

    def call(self, kind, method, path, body=None, headers=None, timeout=10):
        h = {"Accept": "application/json", "Connection": "close", "User-Agent": "dr-traffic"}
        if self.csrf and method != "GET":
            h["X-CSRF-Token"] = self.csrf
        if self.qtok:
            h["X-Queue-Token"] = self.qtok
        data = None
        if body is not None:
            data = json.dumps(body).encode()
            h["Content-Type"] = "application/json"
        h.update(headers or {})
        req = urllib.request.Request(self.base + path, data=data, headers=h, method=method)
        t = time.monotonic()
        try:
            with self.op.open(req, timeout=timeout) as resp:
                code, raw = resp.status, resp.read()
        except urllib.error.HTTPError as e:
            code, raw = e.code, e.read()
        except Exception as e:  # DNS, 연결, 시간 초과
            self.log.r(kind, "000", int((time.monotonic() - t) * 1000), self.site, "neterr", type(e).__name__ + ": " + str(e)[:80])
            return 0, None
        ms = int((time.monotonic() - t) * 1000)
        text = raw.decode("utf-8", "replace")
        try:
            js = json.loads(text) if text else {}
        except ValueError:
            js = None
        if code in (502, 503) and "점검" in text:   # 503: CloudFront · ALB 점검 화면, 502: Azure App Gateway 점검 화면
            result, detail = "maint", "점검 화면"
        elif 200 <= code < 300:
            result, detail = "ok", ""
        else:
            result = "fail"
            detail = ((js or {}).get("error") or {}).get("code", "") if isinstance(js, dict) else text[:60].replace("\n", " ")
        self.log.r(kind, str(code), ms, self.site, result, detail)
        return code, js


def reader(c, interval):
    while not stop.is_set():
        code, js = c.call("read.version", "GET", "/api/version")
        if code == 200 and js:
            SITE["v"] = js.get("site", "-")
        c.call("read.shows", "GET", "/api/shows?status=ON_SALE")
        stop.wait(interval)


def booker(c, interval, email, pw, log):
    perf = None
    while not stop.is_set():
        try:
            perf = book_once(c, email, pw, log, perf)
        except Exception as e:
            log.r("book.error", "000", 0, c.site, "fail", type(e).__name__ + ": " + str(e)[:80])
            perf = None
        stop.wait(interval)


def ensure_login(c, email, pw):
    code, js = c.call("book.me", "GET", "/api/auth/me")
    if code >= 500 and code != 500:
        # 502 · 503(점검 화면) 은 사이트가 없는 것이지 세션 문제가 아니다. 쿠키를 그대로 들고 간다
        # (파일럿 3회차: 503 까지 세어 장애 내내 세션을 버려서, 복귀 뒤 세션 500 을 재현하지 못함)
        return False
    if code == 500:
        # 사이트가 바뀐 뒤(전환 · 복귀) 예전 세션 쿠키로 500 이 나는 앱 문제가 있다(2026-12-20 파일럿 2회차 복귀 뒤 확인).
        # 3번 연속이면 사용자가 쿠키를 지운 것처럼 세션을 버리고 새로 시작한다. 그 전까지의 500 은 기록에 남는다
        c.me5xx = getattr(c, "me5xx", 0) + 1
        if c.me5xx >= 3:
            c.jar.clear(); c.csrf = c.qtok = None; c.me5xx = 0
            c.log.r("book.session_reset", "000", 0, c.site, "info", "세션 쿠키 버림(500 3회 연속)") if hasattr(c, "log") else None
        return False
    c.me5xx = 0
    if code != 200 or not js:
        return False
    c.csrf = js.get("csrfToken") or c.csrf
    if js.get("user"):
        return True
    code, js = c.call("book.login", "POST", "/api/auth/login", {"email": email, "password": pw})
    if code != 200:
        code, js = c.call("book.signup", "POST", "/api/auth/signup", {"email": email, "password": pw, "name": "DR 트래픽"})
        if code != 201:
            return False
    c.csrf = js.get("csrfToken")
    return True


def find_perf(c):
    code, js = c.call("book.shows", "GET", "/api/shows?status=ON_SALE")
    for s in (js or {}).get("shows", [])[:5] if code == 200 else []:
        code, d = c.call("book.show", "GET", f"/api/shows/{s['id']}")
        for p in (d or {}).get("performances", []) if code == 200 else []:
            if p.get("status") == "ON_SALE":
                return p["id"]
    return None


def book_once(c, email, pw, log, perf):
    if not ensure_login(c, email, pw):
        return perf
    perf = perf or find_perf(c)
    if not perf:
        return None
    st = None
    if c.qtok:
        code, js = c.call("book.status", "GET", "/api/queue/status")
        if code == 200:
            st = js.get("status")
        else:
            c.qtok = None   # 토큰이 사라졌다(예매로 소진, Redis 초기화, 다른 사이트). 바로 다시 줄 선다
    if not c.qtok:
        code, js = c.call("book.enter", "POST", "/api/queue/enter", {"performanceId": perf})
        if code == 409:
            return None     # NOT_ON_SALE 등: 고른 회차의 판매가 끝났다. 다음 차례에 판매 중인 회차를 다시 고른다
        if code != 200:
            return perf
        c.qtok, st = js.get("queueToken"), js.get("status")
    end = time.monotonic() + 120
    while st != "ADMITTED":
        code, js = c.call("book.status", "GET", "/api/queue/status")
        if code != 200:
            c.qtok = None   # 토큰이 사라졌다(Redis 초기화 · 다른 사이트). 다음에 다시 줄 선다
            return perf
        st = js.get("status")
        if st == "ADMITTED" or time.monotonic() > end or stop.is_set():
            break
        time.sleep(max(1, js.get("pollAfterSeconds", 2)))
    if st != "ADMITTED":
        return perf
    code, js = c.call("book.seats", "GET", f"/api/performances/{perf}/seats")
    if code != 200:
        c.qtok = None
        return perf
    free = [s["id"] for s in js.get("seats", []) if s.get("status") == "AVAILABLE"]
    if not free:
        return None
    code, js = c.call("book.hold", "POST", f"/api/performances/{perf}/holds", {"seatIds": [free[-1]]})
    if code != 201:
        return perf
    code, js = c.call("book.confirm", "POST", "/api/reservations", {"holdId": js["holdId"]},
                      {"Idempotency-Key": str(uuid.uuid4())})
    if code != 201:
        return perf
    rc = js["code"]
    c.qtok = None   # 예매 확정으로 입장 토큰이 소진된다. 다음 회차는 새로 줄 선다
    log.b(rc, "CONFIRMED", c.site)
    code, js = c.call("book.cancel", "POST", f"/api/me/reservations/{rc}/cancel")
    if code == 200:
        log.b(rc, "CANCELLED", c.site)
    return perf


def run(a):
    pw = os.environ.get("TRAFFIC_PASSWORD") or os.environ.get("SMOKE_PASSWORD")
    if not pw:
        sys.exit("TRAFFIC_PASSWORD(또는 SMOKE_PASSWORD) 환경 변수가 없다")
    email = os.environ.get("TRAFFIC_EMAIL", "dr-traffic@nyannyanpunch.cloud")
    d = os.path.join(HERE, "logs", datetime.now(KST).strftime("%Y%m%d-%H%M%S"))
    log = Log(d)
    print(f"기록: {d}\n대상: {a.base}  읽기 {a.read_interval}초 · 예매 {a.book_interval}초 간격  (Ctrl+C 로 끝)", flush=True)
    signal.signal(signal.SIGINT, lambda *_: stop.set())
    signal.signal(signal.SIGTERM, lambda *_: stop.set())
    rc, bc = Client(a.base, log), Client(a.base, log)
    ts = [threading.Thread(target=reader, args=(rc, a.read_interval), daemon=True),
          threading.Thread(target=booker, args=(bc, a.book_interval, email, pw, log), daemon=True)]
    for t in ts:
        t.start()
    end = time.monotonic() + a.minutes * 60 if a.minutes else None
    while not stop.is_set() and (end is None or time.monotonic() < end):
        time.sleep(0.5)
    stop.set()
    if bc.qtok:
        bc.call("book.leave", "DELETE", "/api/queue")
    for t in ts:
        t.join(timeout=15)
    print("\n" + summarize(d))


def summarize(d):
    rows = [r for r in csv.DictReader(open(os.path.join(d, "requests.tsv"), encoding="utf-8"), delimiter="\t", quoting=csv.QUOTE_NONE)
            if r.get("kind") and r.get("result")]   # 깨진 줄은 건너뛴다
    res = [r for r in csv.DictReader(open(os.path.join(d, "reservations.tsv"), encoding="utf-8"), delimiter="\t", quoting=csv.QUOTE_NONE)
           if r.get("code") and r.get("status")]
    reads = [r for r in rows if r["kind"].startswith("read.")]
    out = [f"== 요약 {d}", f"요청 {len(rows)}건 (읽기 {len(reads)}건)", "  결과    전체  읽기"]
    for k in ("ok", "fail", "maint", "neterr"):
        out.append(f"  {k:<6} {sum(1 for r in rows if r['result'] == k):>5} {sum(1 for r in reads if r['result'] == k):>5}")
    # 사용자 장애 구간: 읽기 기준 첫 실패 → 그 뒤 다시 첫 성공
    first_bad = next((r for r in reads if r["result"] != "ok"), None)
    if first_bad:
        i = reads.index(first_bad)
        back = next((r for r in reads[i:] if r["result"] == "ok"), None)
        out.append(f"첫 실패     {first_bad['kst']} KST ({first_bad['result']} {first_bad['http']} {first_bad['site']})")
        out.append(f"다시 첫 성공 {back['kst'] + ' KST (' + back['site'] + ')' if back else '없음'}")
    else:
        out.append("실패 없음")
    # 응답 사이트가 바뀐 시각
    prev = None
    for r in reads:
        if r["result"] == "ok" and r["site"] != "-" and r["site"] != prev:
            out.append(f"사이트 {r['site']:<10} 부터 {r['kst']} KST")
            prev = r["site"]
    conf = [x for x in res if x["status"] == "CONFIRMED"]
    canc = {x["code"] for x in res if x["status"] == "CANCELLED"}
    out.append(f"예매 확정 {len(conf)}건, 취소 {len(canc)}건, 확정 뒤 취소 못 한 것 {len([x for x in conf if x['code'] not in canc])}건")
    by = {}
    for x in conf:
        by[x["site"]] = by.get(x["site"], 0) + 1
    if by:
        out.append("  사이트별 확정 " + ", ".join(f"{k} {v}" for k, v in by.items()))
    return "\n".join(out)


def main():
    p = argparse.ArgumentParser()
    s = p.add_subparsers(dest="cmd", required=True)
    r = s.add_parser("run")
    r.add_argument("--base", default=os.environ.get("TRAFFIC_BASE", "https://ticket.nyannyanpunch.cloud"))
    r.add_argument("--read-interval", type=float, default=1.0)
    r.add_argument("--book-interval", type=float, default=15.0)
    r.add_argument("--minutes", type=float, default=0, help="0 이면 Ctrl+C 까지")
    m = s.add_parser("summary")
    m.add_argument("dir", nargs="?")
    a = p.parse_args()
    if a.cmd == "run":
        run(a)
    else:
        d = a.dir or max((os.path.join(HERE, "logs", x) for x in os.listdir(os.path.join(HERE, "logs"))), key=os.path.getmtime)
        print(summarize(d))


if __name__ == "__main__":
    main()
