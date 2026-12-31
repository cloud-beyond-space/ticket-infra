"""시연 화면에 얹는 운영 지표와 DR 흐름 위치를 만드는 순수 함수.

값마다 출처(basis)가 둘 중 하나로 붙는다.
  - "DR 판단 N번": DR팀 판단 스크립트(dr/check)가 읽는 값
  - "모니터링 확인 순서 N번": 모니터링팀 보고서의 '운영자가 보는 순서'에 든 값
색 기준을 여기서 새로 만들지 않는다. 판단 스크립트의 기준이 있는 값은 그 기준을, 모니터링팀이 경보를 걸어 둔 값은
그 경보의 상태를 색으로 쓴다. 둘 다 없는 값은 색을 칠하지 않는다(plain).
값을 못 읽으면 0이나 정상으로 채우지 않고 gray "조회 안 됨"으로 둔다.
"""
from .judge import GRAY, GREEN, RED, YELLOW

PLAIN = "plain"  # 기준이 없어 값만 보여 주는 칸
DR, MON = "DR 판단 {}번", "모니터링 확인 순서 {}번"

# 판단 스크립트(dr-status.sh)의 판단 힌트와 같은 순서다. 스크립트는 힌트를 글로만 내서 여기에 같은 규칙을 옮겼다
POSITIONS = {
    "none": ("판단 결과 없음", GRAY, None),
    "false_alarm": ("사용자 장애가 아님. 오탐인지 확인하고 종료", GREEN, "1"),
    "rollback": ("직전 배포·변경이 있음. 롤백·원복 먼저 (DR 아님)", YELLOW, "2"),
    "fix_in_aws": ("리전 단위가 아님. AWS 안에서 복구 (HA·재시작)", YELLOW, "3"),
    "hold": ("리전 단위 의심이지만 Azure 준비가 안 됨. 선언 보류", RED, "5"),
    "declare": ("리전 단위 + 선언 마감 도달 + Azure 준비 완료. DR 선언 판단(사람)", RED, "6"),
    "wait": ("리전 단위 의심. 선언 마감까지 대기하면서 1분마다 다시 확인", YELLOW, "6"),
}


def dr_position(groups):
    """판단 1~6번의 결론으로 흐름의 어느 갈림에 있는지 정한다."""
    def c(num):
        g = (groups or {}).get(num) or {}
        return (g.get("conclusion") or {}).get("status")

    if not groups or c("1") is None:
        key = "none"
    elif c("1") == "OK":
        key = "false_alarm"
    elif c("2") == "FAIL":
        key = "rollback"
    elif c("3") != "FAIL":
        key = "fix_in_aws"
    elif c("5") == "FAIL":
        key = "hold"
    elif c("6") == "FAIL":
        key = "declare"
    else:
        key = "wait"
    text, color, at = POSITIONS[key]
    return {"key": key, "text": text, "color": color, "at": at}


def card(key, name, basis, why, text, color, detail="", value=None, **extra):
    return {"key": key, "name": name, "basis": basis, "why": why, "text": text, "color": color,
            "detail": detail, "value": value, **extra}


def _missing(key, name, basis, why, reason):
    return card(key, name, basis, why, "조회 안 됨", GRAY, reason or "")


def _data(src):
    return (src or {}).get("data") if src and not src.get("error") else None


def _reason(src):
    return "아직 수집 전" if src is None else (src.get("error") or "값 없음")


def _metric(metrics, key):
    m = (metrics or {}).get(key)
    return m["value"] if m and m.get("value") is not None else None


def _recent_sum(metrics, key, n=5):
    m = (metrics or {}).get(key)
    return sum(v for _, v in m["points"][-n:]) if m and m.get("points") else None


def alarm_index(alarms):
    """(네임스페이스, 지표) → 그 지표에 걸린 경보들 중 가장 나쁜 상태와 이름."""
    rank = {"ALARM": 2, "INSUFFICIENT_DATA": 1, "OK": 0}
    index = {}
    for a in alarms or []:
        for ns, metric in a.get("metrics") or []:
            cur = index.get((ns, metric))
            if not cur or rank.get(a["state"], 0) > rank.get(cur["state"], 0):
                index[(ns, metric)] = {"state": a["state"], "name": a["name"]}
    return index


def by_alarm(index, ns, metric):
    """경보 상태를 색과 설명으로. 걸린 경보가 없으면 색을 칠하지 않는다."""
    a = index.get((ns, metric))
    if not a:
        return PLAIN, "걸린 경보 없음"
    color = {"ALARM": RED, "OK": GREEN}.get(a["state"], GRAY)
    word = {"ALARM": "울림", "OK": "정상", "INSUFFICIENT_DATA": "데이터 부족"}.get(a["state"], a["state"])
    return color, f"경보 {a['name']}: {word}"


def response(src):
    args = ("svc_ms", "서비스 응답", DR.format(1), "외부에서 직접 호출한 결과. 사용자 영향의 가장 빠른 신호")
    p = _data(src)
    if not p or p.get("ms") is None:
        return _missing(*args, (p or {}).get("http_error") or (p or {}).get("dns_error") or _reason(src))
    return card(*args, f"{p['ms']}ms", PLAIN, f"응답 코드 {p.get('code')}", p["ms"])


def route53_pct(src):
    args = ("r53_pct", "Route 53 정상 비율", DR.format(1), "서울 밖 여러 곳에서 본 서비스 상태. 리전 장애 경보의 원본")
    reports = _data(src)
    if not reports:
        return _missing(*args, _reason(src) if reports is None else "체커 보고 없음")
    ok = sum(1 for r in reports if r.startswith("Success"))
    pct = round(ok * 100 / len(reports))
    # 판단 1번은 18% 이하를 실패로 본다. 사전 점검은 50%를 기준으로 쓴다
    return card(*args, f"{pct}%", RED if pct <= 18 else YELLOW if pct <= 50 else GREEN,
                f"체커 {ok}/{len(reports)} 성공. 기준: 18% 이하 실패(판단 1번), 50% 이하 비정상(사전 점검)", pct)


def cloudfront_errors(src):
    args = ("cf_5xx", "CloudFront 오류율", MON.format(1), "영향 규모. 서울이 죽어도 보이는 값. 요청 수와 같이 본다")
    m = _data(src)
    v = _metric(m, "cf_5xx")
    if v is None:
        return _missing(*args, _reason(src) if m is None else "지표 없음")
    req, v4 = _recent_sum(m, "cf_req"), _metric(m, "cf_4xx")
    detail = f"5xx {round(v, 1)}%" + (f", 4xx {round(v4, 1)}%" if v4 is not None else "") + \
        (f", 최근 5분 요청 {int(req)}건" if req is not None else "")
    text = f"{round(v, 1)}%" + (f" (요청 {int(req)})" if req is not None else "")
    return card(*args, text, PLAIN, detail, round(v, 1))


def alb_errors(src):
    args = ("alb_5xx_pct", "로드밸런서 5xx", MON.format(1), "ELB 5xx와 Target 5xx를 나눠 본다. 요청이 적으면 한 건도 비율이 크다")
    m = _data(src)
    req = _recent_sum(m, "alb_req")
    if m is None or req is None:
        return _missing(*args, _reason(src) if m is None else "요청 지표 없음")
    elb, target = _recent_sum(m, "alb_elb5xx") or 0, _recent_sum(m, "alb_target5xx") or 0
    pct = round((elb + target) * 100 / req, 1) if req else 0.0
    return card(*args, f"{pct}% ({int(elb + target)}/{int(req)})", PLAIN,
                f"최근 5분 요청 {int(req)}건, ELB 5xx {int(elb)}건, Target 5xx {int(target)}건", pct)


def alb_latency(src):
    args = ("alb_p95", "로드밸런서 p95", MON.format(1), "대상 응답 시간의 추세를 본다")
    v = _metric(_data(src), "alb_p95")
    if v is None:
        return _missing(*args, _reason(src) if _data(src) is None else "지표 없음")
    return card(*args, f"{round(v * 1000)}ms", PLAIN, "TargetResponseTime p95, 1분", round(v * 1000))


def cross_probe(src, aks_kube, index, namespace):
    args = ("cross_fail", "EKS → AKS 실패", MON.format(3), "반대 방향 결과와 비교해 한쪽 경로 문제를 좁힌다")
    m = _data(src)
    v = _recent_sum(m, "cross_fail")
    if v is None:
        return _missing(*args, _reason(src) if m is None else "지표 없음")
    backend = (((_data(aks_kube) or {}).get("workloads") or {}).get("backend") or {}).get("desired")
    if backend == 0 and v > 0:  # 평소에는 AKS backend가 0개라 실패가 정상이다
        return card(*args, f"{int(v)}회 (예상됨)", PLAIN, "AKS backend 목표가 0개라 평소에는 실패가 예상된다", v, expected=True)
    color, note = by_alarm(index, namespace, "healthzFailures")
    return card(*args, f"{int(v)}회", color, f"최근 5분 실패 수. {note}", v)


def reverse_probe(src):
    """AKS에서 본 AWS 경로. 표본이 없으면 성공도 실패도 아니다."""
    args = ("aks_to_eks", "AKS → EKS", MON.format(3), "Azure에서 본 AWS 응답. 서울 밖에서 본 또 하나의 눈")
    if src is not None and not src.get("error") and src.get("data") is None:
        return _missing(*args, "설정 없음(azure.prometheus_query_endpoint)")
    p = _data(src)
    if p is None:
        return _missing(*args, _reason(src))
    success, code = p.get("success") or {}, p.get("code") or {}
    if not success:
        return card(*args, "표본 없음", GRAY, "최근 90초 표본이 없다. 수집기와 전송 경로를 확인한다")
    ok = all(v >= 1 for v in success.values())
    parts = ", ".join(f"{k} {'성공' if success[k] >= 1 else '실패'} {int(code.get(k, 0))}" for k in sorted(success))
    return card(*args, "정상" if ok else "실패", GREEN if ok else RED, f"{parts}. 기준: probe_success 0이면 실패(Azure 경보)",
                1 if ok else 0)


def health_checks(src):
    """Route 53의 Origin, Switch, 계산된 Gate. 외부 쓰기 경로와 전환 허용 조건을 구분해 본다."""
    args = ("r53_checks", "Origin · Switch · Gate", MON.format(2), "외부 쓰기 경로와 전환 허용 조건을 구분한다")
    p = _data(src)
    if p is None:
        return _missing(*args, _reason(src))
    if not p:
        return _missing(*args, "설정 없음(aws.health_checks)")
    word = lambda v: "표본 없음" if v is None else ("정상" if v >= 1 else "비정상")  # noqa: E731
    states = {n: word(v) for n, v in p.items()}
    color = GRAY if all(v is None for v in p.values()) else GREEN if all(v is not None and v >= 1 for v in p.values()) else YELLOW
    return card(*args, " · ".join(f"{n} {s}" for n, s in states.items()), color,
                "HealthCheckStatus 최솟값, 1분", None, states=states)


def restarts(src):
    args = ("restarts", "EKS 파드 재시작", MON.format(4), "Running만으로 요청 처리 여부를 판정하지 않는다. 배포·앱 문제면 롤백")
    detail = (_data(src) or {}).get("detail")
    if not detail:
        return _missing(*args, _reason(src) if _data(src) is None else "파드 목록 조회 안 됨")
    pods = detail["pods"]
    total = sum(p.get("restarts", 0) for p in pods)
    not_ready = sum(1 for p in pods if not p["ready"])
    worst = max(pods, key=lambda p: p.get("restarts", 0), default=None)
    note = f"가장 많은 파드 {worst['name']} {worst.get('restarts', 0)}회" if worst and worst.get("restarts") else "재시작한 파드 없음"
    return card(*args, f"{total}회", PLAIN, f"Ready 아님 {not_ready}/{len(pods)}, {note}", total)


def zones(src):
    args = ("az_nodes", "AZ별 노드 Ready", DR.format(3), "한 AZ만이면 AWS 안에서 복구, 둘 다면 리전 단위")
    detail = (_data(src) or {}).get("detail")
    if not detail:
        return _missing(*args, _reason(src) if _data(src) is None else "노드 목록 조회 안 됨")
    by_zone = {}
    for n in detail["nodes"]:
        ready, total = by_zone.get(n["zone"] or "?", (0, 0))
        by_zone[n["zone"] or "?"] = (ready + (1 if n["ready"] else 0), total + 1)
    dead = [z for z, (ready, _) in by_zone.items() if ready == 0]
    color = RED if not by_zone or len(dead) == len(by_zone) else YELLOW if dead else GREEN
    text = ", ".join(f"{z[-1] if len(z) > 1 else z} {r}/{t}" for z, (r, t) in sorted(by_zone.items())) or "노드 없음"
    return card(*args, text, color, "Ready/전체. 기준: AZ 하나가 0이면 주의, 모두 0이면 실패(판단 3번)")


def rds_load(src, index):
    why = "DB 연결 오류와 DB 자체 문제를 대조한다. DB 과부하면 AWS 안에서 해결"
    m = _data(src)
    out = []
    for key, name, unit, metric in (("rds_cpu", "RDS CPU", "%", "CPUUtilization"),
                                    ("rds_conn", "RDS 연결 수", "개", "DatabaseConnections")):
        v = _metric(m, key)
        if v is None:
            out.append(_missing(key, name, MON.format(5), why, _reason(src) if m is None else "지표 없음"))
        else:
            color, note = by_alarm(index, "AWS/RDS", metric)
            out.append(card(key, name, MON.format(5), why, f"{round(v)}{unit}", color, note, round(v, 1)))
    return out


def replication(drtest):
    """복제 지연과 heartbeat. 판단 5번과 사전 점검이 읽는 값과 같은 지표다."""
    metrics = (drtest or {}).get("data") or {}
    reason = "아직 수집 전" if drtest is None else (drtest.get("error") or "지표 없음(감시 작업 확인)")

    def one(key, name, metric, limit, why):
        entry = next((v for k, v in metrics.items() if k == metric or k.startswith(metric + " [")), None)
        if not entry:
            return _missing(key, name, DR.format(5), why, reason)
        v = entry["value"]
        return card(key, name, DR.format(5), why, f"{round(v)}초", GREEN if v <= limit else YELLOW,
                    f"기준 {limit}초 이하(사전 점검)", round(v, 1))

    return [one("repl_lag", "복제 지연", "ReplicationLagSeconds", 30, "지금 넘어가면 잃는 데이터 양 (RPO)"),
            one("hb_age", "heartbeat 나이", "HeartbeatAgeSeconds", 60, "Azure에 마지막으로 도착한 쓰기 시각 (RPO)")]


def certificate(src):
    args = ("cert_days", "인증서 남은 기간", DR.format(2), "만료는 DR이 아니라 원복 대상")
    days = _data(src)
    if days is None:
        return _missing(*args, _reason(src))
    return card(*args, f"{days}일", RED if days <= 0 else PLAIN, "기준: 만료면 실패(판단 2번)", days)


def cards(cur, conf):
    """cur: 출처 이름 → Source.current() 값."""
    index = alarm_index(_data(cur.get("alarms")))
    metrics = cur.get("opsmetrics")
    cross_ns = conf.get("cross_namespace", "TicketService/DR/EksToAks")
    return ([response(cur.get("service")), route53_pct(cur.get("r53")), health_checks(cur.get("hc")),
             cloudfront_errors(metrics), alb_errors(metrics), alb_latency(metrics),
             cross_probe(metrics, cur.get("aks_kube"), index, cross_ns), reverse_probe(cur.get("prom")),
             restarts(cur.get("eks")), certificate(cur.get("cert")), zones(cur.get("eks"))]
            + rds_load(metrics, index) + replication(cur.get("drtest")))


FAST_HOLD = 300  # 빠른 주기로 돌 이유가 사라진 뒤에도 이만큼(초)은 빠른 주기를 유지한다


def fast_reason(suspect, active_run, script_running, pending, manual, injected=False):
    """조회를 빠른 주기로 돌려야 하는 이유. 없으면 빈 글자(평소 주기)."""
    if injected:
        return "장애 주입 중"
    if suspect and suspect.get("on"):
        return "장애 의심"
    if script_running:
        return "전환·복귀 스크립트 실행 중"
    if pending:
        return "승인 대기 중"
    if active_run:
        return "회차 진행 중"
    if manual:
        return "판단 1~6번을 돌리는 중"
    return ""


def suspicious(service_status, streak, open_alarms):
    """판단 1~6번을 돌려야 하는 상태인지. 경보가 울렸거나 서비스 확인이 연속으로 실패했을 때."""
    if open_alarms:
        return {"on": True, "reason": f"경보 {len(open_alarms)}개가 울림"}
    if service_status == "bad" and streak >= 2:
        return {"on": True, "reason": f"서비스 확인 {streak}회 연속 실패"}
    return {"on": False, "reason": ""}
