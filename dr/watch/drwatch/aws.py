"""AWS 읽기 조회. aws 명령의 get/list/describe 계열만 부른다."""
import json
from datetime import datetime, timedelta, timezone

from .cli import run_json


def _base(cfg, region=None):
    return ["aws", "--profile", cfg["profile"], "--region", region or cfg["region"], "--output", "json"]


def route53_reports(cfg):
    data = run_json(_base(cfg, "us-east-1") + ["route53", "get-health-check-status",
                                               "--health-check-id", cfg["health_check_id"]])
    return [o["StatusReport"]["Status"] for o in data.get("HealthCheckObservations", [])]


def alb_target_states(cfg):
    groups = run_json(_base(cfg) + ["elbv2", "describe-target-groups"])["TargetGroups"]
    needle = cfg.get("target_group_name_contains", "")
    states = []
    for g in groups:
        if needle in g["TargetGroupName"] and g.get("LoadBalancerArns"):
            health = run_json(_base(cfg) + ["elbv2", "describe-target-health",
                                            "--target-group-arn", g["TargetGroupArn"]])
            states += [t["TargetHealth"]["State"] for t in health["TargetHealthDescriptions"]]
    return states


def rds_status(cfg):
    data = run_json(_base(cfg) + ["rds", "describe-db-instances"])
    for db in data["DBInstances"]:
        if db["DBInstanceIdentifier"] == cfg["rds_instance"]:
            return db["DBInstanceStatus"]
    return None


def _utc(ts):
    """AWS CLI가 주는 시각(2026-12-20T05:00:00+00:00)을 이 프로그램의 모양(…Z)으로."""
    return datetime.fromisoformat(ts.replace("Z", "+00:00")).astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def drtest_metrics(cfg, drtest):
    """DR/Test 지표의 최근 값. 지표가 없으면 빈 dict. 이름이 같고 차원이 다르면 이름표를 붙여 따로 둔다."""
    base = _base(cfg, drtest["region"])
    period = int(drtest.get("period", 60))  # 지표를 1초 단위(고해상도)로 올리면 1로 둔다
    metrics = run_json(base + ["cloudwatch", "list-metrics", "--namespace", drtest["namespace"]])["Metrics"]
    if not metrics:
        return {}
    queries, names = [], {}
    for i, m in enumerate(metrics[:100]):
        dims = ",".join(f"{d['Name']}={d['Value']}" for d in m.get("Dimensions", []))
        names[f"m{i}"] = m["MetricName"] + (f" [{dims}]" if dims else "")
        queries.append({"Id": f"m{i}", "ReturnData": True, "MetricStat": {
            "Metric": {"Namespace": m["Namespace"], "MetricName": m["MetricName"],
                       "Dimensions": m.get("Dimensions", [])},
            "Period": period, "Stat": "Maximum"}})
    end = datetime.now(timezone.utc)
    start = end - timedelta(minutes=10)
    fmt = "%Y-%m-%dT%H:%M:%SZ"
    data = run_json(base + ["cloudwatch", "get-metric-data", "--start-time", start.strftime(fmt),
                            "--end-time", end.strftime(fmt), "--scan-by", "TimestampDescending",
                            "--metric-data-queries", json.dumps(queries)])
    out = {}
    for r in data["MetricDataResults"]:
        if r["Values"]:
            # points는 오래된 것부터. 고해상도일 때 단계가 바뀐 시각을 초 단위로 읽는 데 쓴다
            points = [[_utc(t), v] for t, v in zip(r["Timestamps"], r["Values"])][::-1]
            out[names[r["Id"]]] = {"value": r["Values"][0], "ts": r["Timestamps"][0], "points": points}
    return out


# 운영 지표. 넣는 기준: 값이 나빠지면 DR 판단의 갈림(DR / 롤백 / AWS 안에서 복구 / 선언 보류)이 바뀌는 것만.
# (키, 리전, 네임스페이스, 지표, 통계, 차원 조건)  차원 조건: "only:이름" = 그 차원 하나뿐인 것, "eq:이름" = 값이 설정과 같은 것
def ops_specs(cfg, ops):
    seoul, cross = cfg["region"], ops.get("cross_namespace", "TicketService/DR/EksToAks")
    rds = "eq:DBInstanceIdentifier=" + cfg["rds_instance"]
    return [
        ("alb_req", seoul, "AWS/ApplicationELB", "RequestCount", "Sum", "only:LoadBalancer"),
        ("alb_elb5xx", seoul, "AWS/ApplicationELB", "HTTPCode_ELB_5XX_Count", "Sum", "only:LoadBalancer"),
        ("alb_target5xx", seoul, "AWS/ApplicationELB", "HTTPCode_Target_5XX_Count", "Sum", "only:LoadBalancer"),
        ("alb_p95", seoul, "AWS/ApplicationELB", "TargetResponseTime", "p95", "only:LoadBalancer"),
        ("rds_cpu", seoul, "AWS/RDS", "CPUUtilization", "Average", rds),
        ("rds_conn", seoul, "AWS/RDS", "DatabaseConnections", "Average", rds),
        ("cross_fail", seoul, cross, "healthzFailures", "Sum", ""),
        ("cf_5xx", "us-east-1", "AWS/CloudFront", "5xxErrorRate", "Average", ""),
        ("cf_4xx", "us-east-1", "AWS/CloudFront", "4xxErrorRate", "Average", ""),
        ("cf_req", "us-east-1", "AWS/CloudFront", "Requests", "Sum", ""),
    ]


def dims_match(dims, rule):
    """차원 목록이 조건에 맞는지. 조건이 비어 있으면 모두 맞는다."""
    if not rule:
        return True
    kind, _, rest = rule.partition(":")
    if kind == "only":
        return [d["Name"] for d in dims] == [rest]
    name, _, value = rest.partition("=")
    return any(d["Name"] == name and d["Value"] == value for d in dims)


def merge_series(series, stat):
    """차원이 다른 같은 지표 여러 줄을 시각별로 하나로. Sum은 더하고 나머지는 큰 값을 쓴다."""
    by_ts = {}
    for points in series:
        for ts, v in points:
            by_ts[ts] = by_ts.get(ts, 0) + v if stat == "Sum" else max(by_ts.get(ts, v), v)
    return [[ts, by_ts[ts]] for ts in sorted(by_ts)]


_listed = {}  # (리전, 네임스페이스, 지표) → (읽은 시각, 차원 목록들). list-metrics를 매분 부르지 않으려고 10분 둔다


def _list_dims(cfg, region, namespace, metric, now):
    key = (region, namespace, metric)
    if key not in _listed or now - _listed[key][0] > 600:
        found = run_json(_base(cfg, region) + ["cloudwatch", "list-metrics", "--namespace", namespace,
                                               "--metric-name", metric])["Metrics"]
        _listed[key] = (now, [m.get("Dimensions", []) for m in found])
    return _listed[key][1]


def ops_metrics(cfg, ops, minutes=15):
    """운영 지표의 최근 값과 추이. 지표가 없으면 그 키는 빠진다. 리전마다 get-metric-data 한 번."""
    end = datetime.now(timezone.utc)
    start, fmt = end - timedelta(minutes=minutes), "%Y-%m-%dT%H:%M:%SZ"
    out, by_region = {}, {}
    for spec in ops_specs(cfg, ops):
        by_region.setdefault(spec[1], []).append(spec)
    for region, specs in by_region.items():
        queries, owner = [], {}
        for key, _, namespace, metric, stat, rule in specs:
            for dims in [d for d in _list_dims(cfg, region, namespace, metric, end.timestamp())
                         if dims_match(d, rule)][:10]:
                qid = f"q{len(queries)}"
                owner[qid] = (key, stat)
                queries.append({"Id": qid, "ReturnData": True, "MetricStat": {
                    "Metric": {"Namespace": namespace, "MetricName": metric, "Dimensions": dims},
                    "Period": 60, "Stat": stat}})
        if not queries:
            continue
        data = run_json(_base(cfg, region) + [
            "cloudwatch", "get-metric-data", "--start-time", start.strftime(fmt), "--end-time", end.strftime(fmt),
            "--scan-by", "TimestampAscending", "--metric-data-queries", json.dumps(queries)])
        series = {}
        for r in data["MetricDataResults"]:
            key, stat = owner[r["Id"]]
            series.setdefault((key, stat), []).append([[_utc(t), v] for t, v in zip(r["Timestamps"], r["Values"])])
        for (key, stat), lines in series.items():
            points = merge_series(lines, stat)
            out[key] = {"value": points[-1][1] if points else None, "points": points}
    return out


def alarms(cfg, conf):
    """CloudWatch 경보의 지금 상태. 리전 장애 경보는 us-east-1에 있어서 두 리전을 읽는다."""
    out = []
    for region in conf.get("regions") or ["us-east-1", cfg["region"]]:
        args = _base(cfg, region) + ["cloudwatch", "describe-alarms", "--alarm-types", "MetricAlarm"]
        if conf.get("name_prefix"):
            args += ["--alarm-name-prefix", conf["name_prefix"]]
        for a in run_json(args).get("MetricAlarms", []):
            # 식으로 만든 경보는 지표가 Metrics 안에 있다. 화면이 값과 경보를 짝지을 때 쓴다
            metrics = [(a.get("Namespace"), a.get("MetricName"))] + [
                ((m.get("MetricStat") or {}).get("Metric", {}).get("Namespace"),
                 (m.get("MetricStat") or {}).get("Metric", {}).get("MetricName")) for m in a.get("Metrics") or []]
            out.append({"name": a["AlarmName"], "region": region, "state": a["StateValue"],
                        "metrics": [list(m) for m in metrics if m[1]],
                        "since": _utc(a["StateUpdatedTimestamp"]), "reason": (a.get("StateReason") or "")[:200],
                        "actions": bool(a.get("ActionsEnabled")) and bool(a.get("AlarmActions"))})
    return out


def health_checks(cfg):
    """Route 53 헬스 체크 여러 개의 최근 상태(1 정상, 0 비정상). 계산형(Gate)은 상태 조회 API가 안 돼서 지표로 읽는다.

    설정: aws.health_checks = {"origin": ID, "switch": ID, "gate": ID}. 없으면 빈 dict.
    """
    ids = cfg.get("health_checks") or {}
    if not ids:
        return {}
    names = list(ids)
    queries = [{"Id": f"h{i}", "ReturnData": True, "MetricStat": {
        "Metric": {"Namespace": "AWS/Route53", "MetricName": "HealthCheckStatus",
                   "Dimensions": [{"Name": "HealthCheckId", "Value": ids[n]}]},
        "Period": 60, "Stat": "Minimum"}} for i, n in enumerate(names)]
    end = datetime.now(timezone.utc)
    fmt = "%Y-%m-%dT%H:%M:%SZ"
    data = run_json(_base(cfg, "us-east-1") + [
        "cloudwatch", "get-metric-data", "--start-time", (end - timedelta(minutes=5)).strftime(fmt),
        "--end-time", end.strftime(fmt), "--scan-by", "TimestampDescending", "--metric-data-queries", json.dumps(queries)])
    out = {n: None for n in names}
    for r in data["MetricDataResults"]:
        if r["Values"]:
            out[names[int(r["Id"][1:])]] = r["Values"][0]
    return out


INJECT_RULES = (80, 81, 82, 83, 90, 91, 92)  # dr/inject.sh 가 넣는 인바운드 규칙 번호


def count_inject(entries):
    """NACL 인바운드 규칙 중 장애 주입 규칙이 몇 개 들어 있는지."""
    return sum(1 for e in entries if not e.get("Egress") and e.get("RuleNumber") in INJECT_RULES)


def inject_count(acls):
    """ALB용(public)과 DB용(db) NACL이 나뉘어 있으면 규칙도 나뉘어 들어간다. 번호가 겹치지 않아 더하면 된다."""
    return sum(count_inject(a.get("Entries", [])) for a in acls)


def inject_status(cfg, nacl_id):
    """장애 주입 상태. NACL ID(여러 개면 공백이나 쉼표로)를 모르면 None. 돌려주는 값: {"count", "total"}."""
    ids = (nacl_id or "").replace(",", " ").split()
    if not ids:
        return None
    data = run_json(_base(cfg) + ["ec2", "describe-network-acls", "--network-acl-ids"] + ids)
    return {"count": inject_count(data.get("NetworkAcls") or []), "total": len(INJECT_RULES)}
