"""출처마다 스레드 하나로 주기 수집하고, 5초마다 화면용 스냅샷을 조립한다.

한 출처가 실패하거나 느려도 나머지는 계속 돈다. 실패한 출처의 칸은 "조회 안 됨"이 된다.
"""
import threading
import time

from datetime import datetime, timedelta, timezone

from . import alerts, approval, backends, cost, drcheck, runner, judge, kube, ops, probes, runs, timeline


class Source:
    """interval: 빠른 주기(장애 의심·훈련 중). slow: 평소 주기. slow가 없으면 늘 interval로 돈다.
    fast: 지금 빠른 주기로 돌아야 하는지 알려 주는 함수."""

    def __init__(self, name, fn, interval, when=None, slow=None, fast=None):
        self.name, self.fn, self.interval, self.when = name, fn, interval, when
        self.slow, self.fast = slow, fast
        self.value = None  # {"data":..., "error":..., "at": epoch}

    def pace(self):
        if self.slow is None or self.fast is None or self.fast():
            return self.interval
        return self.slow

    def loop(self):
        while True:
            if self.when and not self.when():  # 꺼져 있는 출처(판단 1~6번은 의심 상태에서만 돈다)
                self.value = None
                time.sleep(2)
                continue
            started = time.time()
            try:
                self.value = {"data": self.fn(), "error": None, "at": time.time()}
            except Exception as e:  # 수집 실패는 칸 하나의 문제로만 남긴다
                self.value = {"data": None, "error": str(e)[:160] or type(e).__name__, "at": time.time()}
            # 1초씩 쉬면서 주기를 다시 본다. 평소 주기로 쉬는 중에 빠른 주기로 바뀌면 바로 따라간다
            time.sleep(1.0)
            while time.time() - started < self.pace():
                time.sleep(1.0)

    def current(self):
        v = self.value
        if v and time.time() - v["at"] > max(60, self.pace() * 4):
            return {"data": None, "error": "값이 오래됐다(수집이 멈춤)", "at": v["at"]}
        return v


class Collector:
    def __init__(self, cfg, store):
        self.cfg, self.store = cfg, store
        a, z, d = cfg["aws"], cfg["azure"], cfg["drtest"]
        aws, azure, self.backend = backends.pick(cfg)   # 라이브러리 방식(sdk) 또는 명령 방식(cli)
        self.aws, self.azure = aws, azure
        if self.backend == "sdk":
            kube.token_provider = lambda: azure.aks_token(z)
        self.sources = {s.name: s for s in [
            # 앞 숫자는 빠른 주기(장애 의심·훈련 중), slow는 평소 주기. 원본이 갱신되는 간격보다 자주 묻지 않는다
            Source("service", lambda: probes.probe_service(cfg["service"]), 5, slow=15, fast=self.is_fast),
            Source("eks", lambda: kube.read_eks(a), 5, slow=30, fast=self.is_fast),
            Source("aks_kube", lambda: kube.read_aks(z), 5, slow=30, fast=self.is_fast),
            Source("r53", lambda: aws.route53_reports(a), 15, slow=30, fast=self.is_fast),
            Source("alb", lambda: aws.alb_target_states(a), 15, slow=30, fast=self.is_fast),
            Source("rds", lambda: aws.rds_status(a), 15, slow=60, fast=self.is_fast),
            Source("aks_arm", lambda: azure.aks(z), 15, slow=60, fast=self.is_fast),
            Source("mysql", lambda: azure.mysql_state(z), 15, slow=60, fast=self.is_fast),
            Source("appgw", lambda: azure.app_gateway(z), 15, slow=60, fast=self.is_fast),
            # 지표가 올라온 뒤 우리가 물어볼 때까지 기다리는 시간이 그대로 지연이 된다. 그래서 10초마다 묻는다
            Source("drtest", lambda: aws.drtest_metrics(a, d), 10, slow=60, fast=self.is_fast),
            Source("opsmetrics", lambda: aws.ops_metrics(a, cfg["ops"]), 60),
            Source("cert", lambda: probes.cert_days(cfg["service"]["host"]), 3600),
            Source("alarms", lambda: aws.alarms(a, cfg["alarms"]), 15, slow=30, fast=self.is_fast),
            Source("hc", lambda: aws.health_checks(a), 30),
            Source("inject", lambda: aws.inject_status(a, runner.nacl_id(cfg["dr_scripts"])), 15, slow=30, fast=self.is_fast),
            Source("prom", lambda: azure.aks_to_eks_probe(z), 30),
            # 판단 값은 DR팀 스크립트를 그대로 불러 읽는다. 0번은 평소에, 1~6번은 장애가 의심될 때만 돈다
            Source("precheck", lambda: drcheck.precheck(cfg["dr_scripts"], self.script_env),
                   int(cfg["dr_scripts"].get("precheck_sec", 300)), when=lambda: bool(cfg["dr_scripts"].get("repo_dir"))),
            Source("judge16", lambda: drcheck.judge(cfg["dr_scripts"], self.script_env),
                   int(cfg["dr_scripts"].get("judge_sec", 60)), when=self.judge_wanted),
        ]}
        self.script_env = {"AWS_PROFILE": a["profile"]}
        self.judge_manual = False   # 화면의 "판단 시작" 버튼
        self.always_fast = cfg.get("pace") == "fast"   # 예전처럼 늘 빠른 주기로 돌리고 싶을 때
        self.script_running = lambda: False            # 서버가 실행기의 상태 함수를 끼운다
        self.fast_reason, self.fast_until = "", 0.0
        self.suspect = {"on": False, "reason": ""}
        self.bad_streak = 0
        self.alarm_states = {}
        self.last_sample = 0
        self.cost_hours = float(cfg["cost"].get("refresh_hours", 24))
        self.cost_lock = threading.Lock()
        self.cost_tried = 0
        self.targets = {"aws": 0, "azure": 0}
        self.debounce = timeline.Debouncer()
        self.prev_flat = {}
        self.snapshot = None
        self.last_phase = None

    def start(self):
        for s in self.sources.values():
            threading.Thread(target=s.loop, name=s.name, daemon=True).start()
        threading.Thread(target=self._assemble_loop, name="assemble", daemon=True).start()
        threading.Thread(target=self._cost_loop, name="cost", daemon=True).start()

    def _inject(self, src):
        """장애 주입 상태. NACL을 모르거나 조회가 안 되면 count는 None(0으로 채우지 않는다)."""
        data = None if not src or src.get("error") else src.get("data")
        return {"count": data["count"] if data else None, "total": data["total"] if data else len(self.aws.INJECT_RULES),
                "configured": bool(runner.nacl_id(self.cfg["dr_scripts"])),
                "error": None if src is None else src.get("error")}

    def is_fast(self):
        return self.always_fast or time.time() < self.fast_until

    def _update_pace(self, pending):
        """빠른 주기로 돌 이유가 있는지 5초마다 본다. 이유가 사라져도 5분은 빠른 주기를 유지한다."""
        inj = (self.sources["inject"].current() or {}).get("data") or {}
        reason = ops.fast_reason(self.suspect, self.store.active_run(), self.script_running(), pending, self.judge_manual,
                                 injected=bool(inj.get("count")))
        if reason:
            self.fast_reason, self.fast_until = reason, time.time() + ops.FAST_HOLD
        fast = self.is_fast()
        return {"fast": fast, "reason": "늘 빠른 주기(설정)" if self.always_fast else (self.fast_reason if fast else ""),
                "holding": bool(fast and not reason and not self.always_fast)}

    def cost_refresh(self, force=False):
        """비용을 조회해 저장한다. 조회를 했으면 True. 요금이 붙는 조회라 간격을 지킨다."""
        with self.cost_lock:
            gap = 60 if force else self.cost_hours * 3600
            if time.time() - self.cost_tried < gap:
                return False
            self.cost_tried = time.time()
            back = self._cost_months_back()
            status = cost.refresh(self.cfg, self.store, runs.now_iso(), self._cost_fetchers(back),
                                  self._cost_forecasters(), back)
            # 길게 받는 데 성공한 클라우드만 적어 둔다. 실패한 쪽은 다음에 다시 길게 받는다
            done = self.store.settings().get("cost_history_done") or {}
            for cloud, n in back.items():
                if n > 1 and not (status.get(cloud) or {}).get("error"):
                    done[cloud] = cost.fetch_range(months_back=n)[0][:7]
            self.store.set_setting("cost_history_done", done)
            self._unused_refresh()
            self._spike_alerts()
            return True

    def _unused_refresh(self):
        """삭제 뒤 남은 자원. 라이브러리 방식에서만 읽는다. 한쪽이 실패하면 그쪽은 실패 이유만 남긴다."""
        if self.backend != "sdk":
            return
        raw = {"at": runs.now_iso()}
        for cloud, fn in (("aws", lambda: self.aws.fetch_unused(self.cfg["aws"])),
                          ("azure", lambda: self.azure.fetch_unused(self.cfg["cost"], self.cfg["azure"]))):
            try:
                raw[cloud] = fn()
            except Exception as e:
                raw[cloud] = {"error": str(e)[:200] or type(e).__name__, "kinds": []}
        self.store.set_setting("cost_unused", raw)

    def _spike_alerts(self):
        """비용이 평소보다 많이 나온 날을 경보 팝업으로 알린다. 같은 날을 두 번 알리지 않는다."""
        today = runs.now_iso()[:10]
        view = cost.overview(self.store.costs("0000"), None, today, self.cfg["cost"])
        seen = self.store.settings().get("cost_spike_alerted") or []
        for key, name, reason in cost.new_spikes(view, today, set(seen)):
            self.store.add_alert(runs.now_iso(), name, "비용", reason)
            seen.append(key)
        self.store.set_setting("cost_spike_alerted", seen[-60:])

    def _cost_months_back(self):
        """클라우드마다 몇 달 전부터 받을지. 지난 달들은 값이 바뀌지 않으므로 처음 한 번만 길게(cost.history_months) 받고,
        그 뒤로는 지난달과 이번 달만 받는다."""
        history = int(self.cfg["cost"].get("history_months", 3))
        oldest = cost.fetch_range(months_back=history)[0][:7]
        done = self.store.settings().get("cost_history_done") or {}
        done = done if isinstance(done, dict) else {}
        return {cloud: 1 if done.get(cloud) == oldest else history for cloud in ("aws", "azure")}

    def _cost_fetchers(self, back):
        if self.backend != "sdk":
            return None
        return {"aws": lambda: self.aws.fetch_cost(self.cfg["aws"], back["aws"]),
                "azure": lambda: self.azure.fetch_cost(self.cfg["cost"], self.cfg["azure"], back["azure"])}

    def _cost_forecasters(self):
        """클라우드의 공식 예측. 라이브러리 방식에서만 부른다. 명령 방식이면 월말 예상을 보여 주지 않는다."""
        if self.backend != "sdk":
            return None

        def azure_forecast():
            if not (self.cfg["cost"].get("azure_resource_groups_contain") or []):
                return self.azure.fetch_forecast(self.cfg["azure"])   # 구독 전체
            since = runs.now_iso()[:7] + "-01"
            groups = {g["grp"] for g in self.store.cost_groups(since) if g["cloud"] == "azure"}
            return self.azure.fetch_forecast(self.cfg["azure"], groups)
        return {"aws": lambda: self.aws.fetch_forecast(self.cfg["aws"]), "azure": azure_forecast}

    def _cost_loop(self):
        if self.cost_hours <= 0:  # 0이면 자동 조회를 끄고 화면의 "지금 갱신"으로만 조회한다
            return
        status = self.store.settings().get("cost_status", {})
        last = max([runs.parse(s["at"]).timestamp() for s in status.values() if s.get("at")] or [0])
        self.cost_tried = last  # 프로그램을 다시 켰다고 바로 조회하지 않는다
        while True:
            try:
                self.cost_refresh()
            except Exception as e:
                print("비용 조회 실패:", type(e).__name__, e)
            time.sleep(300)

    def judge_wanted(self):
        return bool(self.cfg["dr_scripts"].get("repo_dir")) and (self.judge_manual or self.suspect["on"])

    def _drcheck(self, cur):
        def part(src):
            data = (src or {}).get("data") or {}
            return {"groups": data.get("groups") or {}, "errors": data.get("errors") or [],
                    "error": None if src is None else src.get("error"),
                    "at": None if src is None else datetime.fromtimestamp(src["at"], timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")}
        judge16 = part(cur["judge16"])
        return {"configured": bool(self.cfg["dr_scripts"].get("repo_dir")), "precheck": part(cur["precheck"]),
                "judge": judge16, "judge_on": self.judge_wanted(), "manual": self.judge_manual,
                "position": ops.dr_position(judge16["groups"])}

    def _approval(self):
        try:
            p = approval.pending(self.cfg["dr_scripts"])
        except OSError:
            p = None
        targets = self.store.settings().get("approval_targets", {})
        if p:
            p["target_min"] = targets.get(p["step"])
        return {"pending": p, "targets": targets,
                "steps": [{"step": k, "name": n, "major": m} for k, (n, m) in approval.STEPS.items()]}

    def _metric_entry(self, name):
        src = self.sources["drtest"].current()
        for key, v in ((src or {}).get("data") or {}).items():
            if key == name or key.startswith(name + " ["):
                return v
        return None

    def _metric(self, name):
        entry = self._metric_entry(name)
        return entry["value"] if entry else None

    def build(self):
        cur = {name: s.current() for name, s in self.sources.items()}
        a, z = self.cfg["aws"], self.cfg["azure"]
        svc = judge.service(cur["service"], self.cfg["service"]["azure_ips"],
                            self.cfg["service"].get("expect_content_type", "json"))
        svc["ips"] = ((cur["service"] or {}).get("data") or {}).get("ips", [])
        eks_pods, self.targets["aws"] = judge.pods(cur["eks"], "aws", a["workloads"], self.targets["aws"])
        aks_pods, self.targets["azure"] = judge.aks_pods(cur["aks_arm"], cur["aks_kube"], z["workloads"],
                                                         self.targets["azure"])
        cells = {
            "r53": judge.route53(cur["r53"]), "alb": judge.alb(cur["alb"]),
            "eks_nodes": judge.nodes(cur["eks"], "aws"), "eks_pods": eks_pods, "rds": judge.rds(cur["rds"]),
            "aks_nodes": judge.aks_nodes(cur["aks_arm"], cur["aks_kube"]), "aks_pods": aks_pods,
            "mysql": judge.mysql(cur["mysql"], self._metric("ReplicaRunning")),
            "appgw": judge.appgw(cur["appgw"]),
        }
        drtest = cur["drtest"] or {}
        # 구성도 화면이 노드별 파드를 그릴 때 쓴다. 조회가 안 되면 None이다.
        kube_detail = {side: ((cur[name] or {}).get("data") or {}).get("detail")
                       for side, name in (("aws", "eks"), ("azure", "aks_kube"))}
        self.bad_streak = self.bad_streak + 1 if svc["status"] == "bad" else 0
        alarm_src = cur["alarms"] or {}
        firing = alerts.firing(alarm_src.get("data"))
        self.suspect = ops.suspicious(svc["status"], self.bad_streak, firing)
        approval_view = self._approval()
        return {"ts": runs.now_iso(), "service": svc, "cells": cells, "kube": kube_detail,
                "drtest": {"metrics": drtest.get("data") or {}, "error": drtest.get("error")},
                "ops": ops.cards(cur, self.cfg["ops"]), "drcheck": self._drcheck(cur),
                "approval": approval_view, "suspect": self.suspect,
                "pace": self._update_pace(approval_view["pending"]),
                "inject": self._inject(cur["inject"]),
                "alarms": {"list": alarm_src.get("data") or [], "firing": firing, "error": alarm_src.get("error"),
                           "streak": self.bad_streak}}

    def _record_alarms(self, ts):
        """경보가 ALARM으로 바뀌면 기록한다. 화면이 확인하지 않은 기록을 팝업으로 띄운다."""
        src = self.sources["alarms"].current()
        data = None if not src or src.get("error") else src.get("data")
        fresh, self.alarm_states = alerts.newly_firing(self.alarm_states, data)
        for a in fresh:
            self.store.add_alert(ts, a["name"], a["region"], a["reason"])
            self.store.add_events([{"ts": ts, "key": "alarm", "label": "경보", "old": "-", "new": a["name"]}])

    def _record_samples(self, snap):
        """숫자 지표를 1분마다 저장하고 24시간 지난 것은 지운다."""
        if time.time() - self.last_sample < 60:
            return
        self.last_sample = time.time()
        values = {c["key"]: c["value"] for c in snap["ops"] if c.get("value") is not None}
        cutoff = (datetime.now(timezone.utc) - timedelta(hours=24)).strftime("%Y-%m-%dT%H:%M:%SZ")
        self.store.add_samples(snap["ts"], values, cutoff)

    def _assemble_loop(self):
        while True:
            try:
                snap = self.build()
                flat = self.debounce.settle(timeline.flatten(snap))
                # "조회 안 됨", "판정 불가"와 오가는 것은 상태 변화가 아니므로 시간표에 넣지 않는다.
                events = [e for e in timeline.diff(self.prev_flat, flat, snap["ts"])
                          if not any(w in e["old"] + e["new"] for w in ("조회 안 됨", "판정 불가"))]
                self.store.add_events(events)
                self.prev_flat = flat
                self._auto_phase(snap["ts"])
                self._record_alarms(snap["ts"])
                self._record_samples(snap)
                self.snapshot = snap
            except Exception as e:
                print("스냅샷 조립 실패:", type(e).__name__, e)
            time.sleep(5)

    def _auto_phase(self, ts):
        if int(self.cfg["drtest"].get("period", 60)) < 60:
            return self._auto_phase_exact()
        # 1분 단위 지표는 시각이 분으로 잘려 있다. 그래서 값이 바뀐 것을 알아챈 시각으로 찍는다
        phase = runs.phase_from_metric(self._metric("DRPhase"))
        if phase and phase != self.last_phase:
            active = self.store.active_run()
            if active and phase not in active["phases"]:
                self.store.set_phase(active["id"], phase, ts, "자동")
                self.store.add_events([{"ts": ts, "key": "phase", "label": "단계",
                                        "old": self.last_phase or "-", "new": f"{phase} (자동)"}])
        self.last_phase = phase or self.last_phase

    def _auto_phase_exact(self):
        """고해상도 지표는 단계가 바뀐 시각이 초 단위로 남아 있다. 그 시각을 그대로 찍는다."""
        entry, active = self._metric_entry("DRPhase"), self.store.active_run()
        if not entry or not active:
            return
        for phase, ts in runs.phases_from_points(entry.get("points") or [], active["started"], active["phases"]):
            self.store.set_phase(active["id"], phase, ts, "자동")
            self.store.add_events([{"ts": ts, "key": "phase", "label": "단계", "old": "-", "new": f"{phase} (자동)"}])
