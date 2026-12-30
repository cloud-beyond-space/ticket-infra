"""이 기기 안에서만 여는 웹 서버(127.0.0.1). 화면 파일과 /api/* 를 준다.

쓰기는 로컬 SQLite와 승인 파일(approval.py)뿐이다. 클라우드 자원을 바꾸는 경로는 없다."""
import csv
import io
import json
import os
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

from datetime import datetime, timedelta, timezone

from . import analysis, approval, auth, cost, runner as runner_mod, runs
from .config import ROOT

WEB = os.path.join(ROOT, "web")                      # 예전 화면. /classic/ 으로 연다
REACT = os.path.join(ROOT, "web-react", "dist")      # 구성도 화면(npm run build 결과). 있으면 이쪽이 첫 화면이다
TYPES = {".html": "text/html; charset=utf-8", ".js": "text/javascript; charset=utf-8",
         ".css": "text/css; charset=utf-8", ".svg": "image/svg+xml"}


def static_path(url_path):
    """주소를 화면 파일 경로로 바꾼다. 폴더 밖이거나 없는 파일이면 None."""
    root, name = WEB, url_path.lstrip("/")
    if name == "classic" or name.startswith("classic/"):
        name = name[len("classic"):].lstrip("/")
    elif os.path.isfile(os.path.join(REACT, "index.html")):
        root = REACT
    path = os.path.normpath(os.path.join(root, name or "index.html"))
    if not path.startswith(root + os.sep) or not os.path.isfile(path):
        return None
    return path


def runs_payload(store):
    all_runs = store.runs()
    for r in all_runs:
        r["computed"] = runs.compute(r)
    return {"runs": all_runs, "summary": runs.summarize(all_runs)}


def runs_csv(store):
    buf = io.StringIO()
    w = csv.writer(buf)
    w.writerow(["id", "구성", "회차", "시작(UTC)", "끝(UTC)"] + runs.PHASES +
               ["전체RTO(초)", "기술RTO(초)", "페일백(초)", "RPO(초)", "사라진예매", "이중예매", "메모"])
    for r in store.runs():
        c = runs.compute(r)
        w.writerow([r["id"], r["strategy"], r["n"], r["started"], r["ended"] or ""] +
                   [(r["phases"].get(p) or {}).get("ts", "") for p in runs.PHASES] +
                   [c["rto_total"], c["rto_tech"], c["failback"], r["rpo"], r["lost"], r["dup"], r["note"]])
    return "\ufeff" + buf.getvalue()


def make_handler(cfg, store, collector, runner=None):
    sessions, throttle = auth.Sessions(), auth.Throttle()
    def on_line(job, text, stamp):
        # 장애 주입이 끝난 시각을 진행 중인 회차의 T0로 찍는다(스크립트가 "T0 주입 완료"를 낸 순간)
        if job["kind"] == "inject" and "T0 주입 완료" in text:
            active = store.active_run()
            if active and "T0" not in active["phases"]:
                store.set_phase(active["id"], "T0", stamp, "주입 버튼")
                store.add_events([{"ts": stamp, "key": "phase", "label": "단계", "old": "-", "new": "T0 (주입 버튼)"}])

    runner = runner or runner_mod.Runner(cfg["dr_scripts"], store, getattr(collector, "script_env", {}), on_line=on_line)
    collector.script_running = runner.running   # 스크립트가 도는 동안에는 조회를 빠른 주기로 돌린다

    def gates(user, login_needed):
        configured = bool(cfg["dr_scripts"].get("repo_dir"))
        return {k: runner_mod.gate(k, collector.snapshot, user, login_needed, runner.running(), configured,
                                   store.active_run()) for k in runner_mod.KINDS}

    hosts = {"127.0.0.1", "localhost"} | set(cfg.get("allowed_hosts") or [])

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def _send(self, code, body, ctype="application/json; charset=utf-8", extra=None):
            data = body if isinstance(body, bytes) else body.encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", "no-store")
            for k, v in (extra or {}).items():
                self.send_header(k, v)
            self.end_headers()
            self.wfile.write(data)

        def _json(self, obj, code=200):
            self._send(code, json.dumps(obj, ensure_ascii=False))

        def _local(self):
            host = (self.headers.get("Host") or "").split(":")[0]
            return host in hosts

        def _user(self):
            """요청한 사람. 로그인 방식을 바꿀 때는 이 함수만 바꾼다(지금: 자체 계정의 세션 쿠키)."""
            return sessions.user(auth.cookie_token(self.headers.get("Cookie")))

        def _login_needed(self):
            return bool(store.user_names())

        def _blocked(self):
            """로그인이 필요한데 안 했으면 401을 보내고 True."""
            if self._login_needed() and not self._user():
                self._json({"error": "로그인이 필요하다"}, 401)
                return True
            return False

        def do_GET(self):
            if not self._local():
                return self._json({"error": "이 PC에서만 연다"}, 403)
            url = urlparse(self.path)
            if url.path == "/api/session":
                return self._json({"required": self._login_needed(), "user": self._user()})
            if url.path.startswith("/api/") and self._blocked():
                return None
            if url.path == "/api/state":
                return self._json({"snapshot": collector.snapshot, "active_run": store.active_run(),
                                   "backend": getattr(collector, "backend", "cli"),
                                   "phases": runs.PHASES, "phase_labels": cfg["phase_labels"],
                                   "strategies": runs.STRATEGIES, "links": cfg["links"],
                                   "host": cfg["service"]["host"]})
            if url.path == "/api/events":
                limit = int(parse_qs(url.query).get("limit", ["300"])[0])
                return self._json(store.events(min(limit, 2000)))
            if url.path == "/api/runs":
                return self._json(runs_payload(store))
            if url.path == "/api/samples":
                hours = min(24.0, float(parse_qs(url.query).get("hours", ["1"])[0]))
                since = datetime.now(timezone.utc) - timedelta(hours=hours)
                return self._json(store.samples(since.strftime("%Y-%m-%dT%H:%M:%SZ")))
            if url.path == "/api/approvals":
                return self._json(store.approvals())
            if url.path == "/api/alerts":
                return self._json(store.alerts())
            if url.path == "/api/run":
                return self._json({**runner.status(), "gates": gates(self._user(), self._login_needed()),
                                   "launches": store.launches(5)})
            if url.path == "/api/costs":
                months = store.cost_months()
                month = parse_qs(url.query).get("month", [None])[0]
                if month not in months:
                    month = None
                all_costs, all_groups = store.costs("0000"), store.cost_groups("0000")
                since = "0000"
                view = cost.overview(all_costs, all_groups, runs.now_iso()[:10], cfg["cost"],
                                     store.settings().get("cost_forecast"), month, store.cost_regions("0000"))
                view["months"] = months
                view["azure_filter"] = cfg["cost"].get("azure_resource_groups_contain") or []
                view["monthly"] = cost.monthly(all_costs, cfg["cost"])
                view["unused"] = cost.unused_view(store.settings().get("cost_unused"))
                return self._json({**view, "status": store.settings().get("cost_status", {}),
                                   "refresh_hours": collector.cost_hours})
            if url.path == "/api/runs.csv":
                return self._send(200, runs_csv(store), "text/csv; charset=utf-8",
                                  {"Content-Disposition": "attachment; filename=dr-runs.csv"})
            parts = url.path.strip("/").split("/")
            if len(parts) == 4 and parts[:2] == ["api", "runs"] and parts[3] == "analysis" and parts[2].isdigit():
                conf = analysis.settings(cfg)
                return self._json({"analysis": store.analysis(int(parts[2])),
                                   "model": conf["model"], "mask": bool(conf["mask"])})
            if url.path == "/classic":  # 끝에 /가 없으면 예전 화면이 제 파일을 못 찾는다
                return self._send(302, "", extra={"Location": "/classic/"})
            path = static_path(url.path)
            if not path:
                return self._json({"error": "없음"}, 404)
            with open(path, "rb") as f:
                self._send(200, f.read(), TYPES.get(os.path.splitext(path)[1], "application/octet-stream"))

        def _write_allowed(self):
            # 다른 웹사이트가 몰래 요청을 보내지 못하게, 이 화면만 붙이는 머리글을 확인한다.
            return self._local() and self.headers.get("X-DRWatch") == "1"

        def _body(self):
            n = int(self.headers.get("Content-Length") or 0)
            return json.loads(self.rfile.read(n) or b"{}")

        def do_POST(self):
            if not self._write_allowed():
                return self._json({"error": "거부"}, 403)
            parts = urlparse(self.path).path.strip("/").split("/")
            body = self._body()
            if parts == ["api", "login"]:
                peer = self.client_address[0]
                if throttle.blocked(peer):
                    return self._json({"error": "여러 번 틀렸다. 30초 뒤에 다시 한다"}, 429)
                name = str(body.get("name") or "").strip()
                row = store.user(name)
                if not row or not auth.verify(str(body.get("password") or ""), row["salt"], row["hash"]):
                    throttle.fail(peer)
                    return self._json({"error": "이름이나 비밀번호가 틀렸다"}, 401)
                throttle.ok(peer)
                cookie = f"{auth.COOKIE}={sessions.create(name)}; HttpOnly; SameSite=Strict; Path=/; Max-Age={auth.SESSION_HOURS * 3600}"
                return self._send(200, json.dumps({"ok": True, "user": name}), extra={"Set-Cookie": cookie})
            if parts == ["api", "logout"]:
                sessions.drop(auth.cookie_token(self.headers.get("Cookie")))
                return self._send(200, json.dumps({"ok": True}),
                                  extra={"Set-Cookie": f"{auth.COOKIE}=; HttpOnly; SameSite=Strict; Path=/; Max-Age=0"})
            if self._blocked():
                return None
            user = self._user()
            if parts == ["api", "run"]:  # 전환·복귀 스크립트를 시작한다. 로그인한 계정만, 잠금 조건을 지켜서
                kind, force = body.get("kind"), bool(body.get("force"))
                reason = str(body.get("reason") or "").strip()[:200]
                g = runner_mod.gate(kind, collector.snapshot, user, self._login_needed(), runner.running(),
                                    bool(cfg["dr_scripts"].get("repo_dir")), store.active_run())
                if kind == "inject" and g["ok"] and str(body.get("confirm") or "").strip() != runner_mod.INJECT_WORD:
                    return self._json({"error": f"'{runner_mod.INJECT_WORD}'이라고 직접 입력해야 한다"}, 400)
                if not g["ok"]:
                    if not (force and g["forceable"]):
                        return self._json({"error": g["why"]}, 409)
                    if len(reason) < runner_mod.MIN_REASON:
                        return self._json({"error": "잠금을 풀고 실행하려면 사유를 적는다"}, 400)
                step = body.get("from_step")
                if step not in (None, "") and not str(step).isdigit():
                    return self._json({"error": "이어서 할 단계는 숫자"}, 400)
                try:
                    launch_id = runner.start(kind, user, forced=not g["ok"], reason=reason if not g["ok"] else "",
                                             from_step=step)
                except (RuntimeError, OSError) as e:
                    return self._json({"error": str(e)[:200]}, 409)
                label = runner_mod.KINDS[kind][0]
                store.add_events([{"ts": runs.now_iso(), "key": "launch", "label": "실행", "old": "-",
                                   "new": f"{label} 시작 ({user}{', 잠금 풀고' if not g['ok'] else ''})"}])
                return self._json({"ok": True, "id": launch_id})
            if parts == ["api", "run", "decline"]:
                if not user:
                    return self._json({"error": "로그인한 계정만 멈출 수 있다"}, 403)
                if not runner.decline():
                    return self._json({"error": "실행 중인 작업이 없다"}, 409)
                store.add_events([{"ts": runs.now_iso(), "key": "launch", "label": "실행", "old": "-",
                                   "new": f"승인하지 않고 멈춤 ({user})"}])
                return self._json({"ok": True})
            if parts == ["api", "costs", "refresh"]:  # AWS는 조회마다 요금이 붙어서 1분 안에 다시 부르지 못하게 한다
                if not collector.cost_refresh(force=True):
                    return self._json({"error": "방금 조회했다. 1분 뒤에 다시 한다"}, 429)
                return self._json({"ok": True, "status": store.settings().get("cost_status", {})})
            if parts == ["api", "judge"]:  # 판단 1~6번 반복을 손으로 켜고 끈다
                collector.judge_manual = bool(body.get("on"))
                return self._json({"ok": True, "on": collector.judge_manual})
            if parts == ["api", "settings"]:
                targets = {}
                for step, minutes in (body.get("approval_targets") or {}).items():
                    if step in approval.STEPS and minutes not in (None, ""):
                        try:
                            targets[step] = max(0.0, min(600.0, float(minutes)))
                        except (TypeError, ValueError):
                            return self._json({"error": "목표 시간은 분 단위 숫자"}, 400)
                store.set_setting("approval_targets", targets)
                return self._json({"ok": True, "approval_targets": targets})
            if len(parts) == 4 and parts[:2] == ["api", "approval"] and parts[3] == "approve":
                who = user or str(body.get("who") or "").strip()  # 로그인했으면 적은 이름 대신 계정 이름을 남긴다
                if not who:
                    return self._json({"error": "승인자 이름을 적는다"}, 400)
                try:
                    done = approval.approve(cfg["dr_scripts"], parts[2], who)
                except OSError as e:
                    return self._json({"error": f"승인 파일을 못 썼다: {type(e).__name__}"}, 500)
                if not done:
                    return self._json({"error": "기다리는 질문이 없거나 이미 지나갔다"}, 409)
                now = runs.now_iso()
                target = store.settings().get("approval_targets", {}).get(done["step"])
                store.add_approval(done, now, who, target)
                store.add_events([{"ts": now, "key": "approval", "label": "승인",
                                   "old": done["name"], "new": f"{who} (화면)"}])
                return self._json({"ok": True})
            if len(parts) == 4 and parts[:2] == ["api", "alerts"] and parts[3] == "ack" and parts[2].isdigit():
                who = user or str(body.get("who") or "").strip()[:40]
                if not store.ack_alert(int(parts[2]), runs.now_iso(), who):
                    return self._json({"error": "없거나 이미 확인한 경보"}, 409)
                return self._json({"ok": True})
            if parts == ["api", "runs"]:
                if store.active_run():
                    return self._json({"error": "진행 중인 회차가 있다"}, 409)
                if body.get("strategy") not in runs.STRATEGIES:
                    return self._json({"error": "구성 이름이 틀리다"}, 400)
                run_id = store.start_run(body["strategy"], int(body.get("n") or 1), runs.now_iso())
                return self._json({"id": run_id})
            if len(parts) == 4 and parts[:2] == ["api", "runs"]:
                run_id, action = int(parts[2]), parts[3]
                if not store.run(run_id):
                    return self._json({"error": "회차가 없다"}, 404)
                if action == "phase":
                    if body.get("phase") not in runs.PHASES:
                        return self._json({"error": "단계 이름이 틀리다"}, 400)
                    ts = body.get("ts", runs.now_iso())
                    if ts:
                        try:
                            runs.parse(ts)
                        except ValueError:
                            return self._json({"error": "시각 형식은 2026-12-18T14:00:00Z"}, 400)
                    store.set_phase(run_id, body["phase"], ts, "수동")
                    return self._json({"ok": True})
                if action == "end":
                    store.update_run(run_id, {"ended": runs.now_iso()})
                    return self._json({"ok": True})
                if action == "analyze":
                    run = store.run(run_id)
                    if not run["ended"]:
                        return self._json({"error": "끝난 회차만 분석한다"}, 409)
                    payload = analysis.build_payload(run, store.events_between(run["started"], run["ended"]),
                                                     store.runs(), cfg["phase_labels"])
                    try:
                        result = analysis.analyze(cfg, payload)
                    except analysis.AnalysisError as e:
                        return self._json({"error": str(e)}, 502)
                    store.save_analysis(run_id, runs.now_iso(), result)
                    return self._json({"analysis": store.analysis(run_id)})
                if action == "update":
                    store.update_run(run_id, body)
                    return self._json({"ok": True})
            return self._json({"error": "없음"}, 404)

        def do_DELETE(self):
            if not self._write_allowed():
                return self._json({"error": "거부"}, 403)
            if self._blocked():
                return None
            parts = urlparse(self.path).path.strip("/").split("/")
            if len(parts) == 3 and parts[:2] == ["api", "runs"]:
                store.delete_run(int(parts[2]))
                return self._json({"ok": True})
            return self._json({"error": "없음"}, 404)

    return Handler


def serve(cfg, store, collector):
    # 화면에서 승인을 누를 수 있다. 이 기기 밖으로 열 때는 로그인 계정이 있어야 한다
    bind = cfg.get("bind", "127.0.0.1")
    if bind != "127.0.0.1" and not store.user_names():
        raise SystemExit("bind가 127.0.0.1이 아니면 로그인 계정이 있어야 한다(python run.py add-user 이름).")
    # Windows는 같은 포트를 두 프로그램이 동시에 열 수 있다. 그러면 예전에 켜 둔 화면이 대신 답한다. 그렇게 되지 않게 막는다
    ThreadingHTTPServer.allow_reuse_address = sys.platform != "win32"
    try:
        httpd = ThreadingHTTPServer((bind, cfg["port"]), make_handler(cfg, store, collector))
    except OSError:
        raise SystemExit(f"{cfg['port']} 포트를 이미 다른 프로그램이 쓰고 있다. 먼저 켜 둔 dr-watch를 끄거나 DRWATCH_PORT로 다른 포트를 준다.")
    login = "로그인 필요" if store.user_names() else "로그인 없음(계정을 만들면 켜진다)"
    print(f"DR Control Plane: http://{bind}:{cfg['port']}  {login}  (끄려면 Ctrl+C)")
    httpd.serve_forever()
