"""AWS 읽기 조회(boto3). aws.py와 함수 이름과 돌려주는 값이 같다. 명령을 새로 띄우지 않아서 가볍다.

get/list/describe 계열만 부른다. 로그인은 aws.py와 같은 프로필을 쓴다(키를 코드나 설정에 두지 않는다).
"""
import threading
from datetime import datetime, timedelta, timezone

import boto3
from botocore.config import Config
from botocore.exceptions import BotoCoreError, ClientError

from .aws import INJECT_RULES, _listed, dims_match, inject_count, merge_series, ops_specs
from .cli import CmdError, short_error
from .cost import fetch_range, parse_aws, parse_aws_regions

_CONFIG = Config(connect_timeout=5, read_timeout=20, retries={"max_attempts": 2, "mode": "standard"})
_lock = threading.Lock()
_sessions, _clients = {}, {}
FMT = "%Y-%m-%dT%H:%M:%SZ"


def _client(cfg, service, region=None):
    """프로필·서비스·리전마다 하나씩 만들어 계속 쓴다. 클라이언트는 여러 스레드가 같이 써도 된다."""
    key = (cfg["profile"], service, region or cfg["region"])
    with _lock:
        if key not in _clients:
            if cfg["profile"] not in _sessions:
                _sessions[cfg["profile"]] = boto3.Session(profile_name=cfg["profile"])
            _clients[key] = _sessions[cfg["profile"]].client(service, region_name=key[2], config=_CONFIG)
        return _clients[key]


def _call(cfg, service, operation, region=None, **params):
    try:
        return getattr(_client(cfg, service, region), operation)(**params)
    except ClientError as e:
        err = e.response.get("Error", {})
        raise CmdError(short_error(f"{err.get('Code', '')}: {err.get('Message', '')}"))
    except BotoCoreError as e:
        raise CmdError(short_error(str(e)))


def _iso(ts):
    return ts.astimezone(timezone.utc).strftime(FMT)


def route53_reports(cfg):
    data = _call(cfg, "route53", "get_health_check_status", "us-east-1", HealthCheckId=cfg["health_check_id"])
    return [o["StatusReport"]["Status"] for o in data.get("HealthCheckObservations", [])]


def alb_target_states(cfg):
    groups = _call(cfg, "elbv2", "describe_target_groups")["TargetGroups"]
    needle = cfg.get("target_group_name_contains", "")
    states = []
    for g in groups:
        if needle in g["TargetGroupName"] and g.get("LoadBalancerArns"):
            health = _call(cfg, "elbv2", "describe_target_health", TargetGroupArn=g["TargetGroupArn"])
            states += [t["TargetHealth"]["State"] for t in health["TargetHealthDescriptions"]]
    return states


def rds_status(cfg):
    for db in _call(cfg, "rds", "describe_db_instances")["DBInstances"]:
        if db["DBInstanceIdentifier"] == cfg["rds_instance"]:
            return db["DBInstanceStatus"]
    return None


def _metric_data(cfg, region, queries, minutes, descending=False):
    end = datetime.now(timezone.utc)
    return _call(cfg, "cloudwatch", "get_metric_data", region, MetricDataQueries=queries,
                 StartTime=end - timedelta(minutes=minutes), EndTime=end,
                 ScanBy="TimestampDescending" if descending else "TimestampAscending")["MetricDataResults"]


def drtest_metrics(cfg, drtest):
    """DR/Test 지표의 최근 값. 지표가 없으면 빈 dict. 이름이 같고 차원이 다르면 이름표를 붙여 따로 둔다."""
    period = int(drtest.get("period", 60))
    metrics = _call(cfg, "cloudwatch", "list_metrics", drtest["region"], Namespace=drtest["namespace"])["Metrics"]
    if not metrics:
        return {}
    queries, names = [], {}
    for i, m in enumerate(metrics[:100]):
        dims = ",".join(f"{d['Name']}={d['Value']}" for d in m.get("Dimensions", []))
        names[f"m{i}"] = m["MetricName"] + (f" [{dims}]" if dims else "")
        queries.append({"Id": f"m{i}", "ReturnData": True, "MetricStat": {
            "Metric": {"Namespace": m["Namespace"], "MetricName": m["MetricName"], "Dimensions": m.get("Dimensions", [])},
            "Period": period, "Stat": "Maximum"}})
    out = {}
    for r in _metric_data(cfg, drtest["region"], queries, 10, descending=True):
        if r["Values"]:
            points = [[_iso(t), v] for t, v in zip(r["Timestamps"], r["Values"])][::-1]
            out[names[r["Id"]]] = {"value": r["Values"][0], "ts": _iso(r["Timestamps"][0]), "points": points}
    return out


def _list_dims(cfg, region, namespace, metric, now):
    key = (region, namespace, metric)
    if key not in _listed or now - _listed[key][0] > 600:
        found = _call(cfg, "cloudwatch", "list_metrics", region, Namespace=namespace, MetricName=metric)["Metrics"]
        _listed[key] = (now, [m.get("Dimensions", []) for m in found])
    return _listed[key][1]


def ops_metrics(cfg, ops, minutes=15):
    """운영 지표의 최근 값과 추이. 지표가 없으면 그 키는 빠진다. 리전마다 조회 한 번."""
    now = datetime.now(timezone.utc).timestamp()
    out, by_region = {}, {}
    for spec in ops_specs(cfg, ops):
        by_region.setdefault(spec[1], []).append(spec)
    for region, specs in by_region.items():
        queries, owner = [], {}
        for key, _, namespace, metric, stat, rule in specs:
            for dims in [d for d in _list_dims(cfg, region, namespace, metric, now) if dims_match(d, rule)][:10]:
                qid = f"q{len(queries)}"
                owner[qid] = (key, stat)
                queries.append({"Id": qid, "ReturnData": True, "MetricStat": {
                    "Metric": {"Namespace": namespace, "MetricName": metric, "Dimensions": dims},
                    "Period": 60, "Stat": stat}})
        if not queries:
            continue
        series = {}
        for r in _metric_data(cfg, region, queries, minutes):
            series.setdefault(owner[r["Id"]], []).append([[_iso(t), v] for t, v in zip(r["Timestamps"], r["Values"])])
        for (key, stat), lines in series.items():
            points = merge_series(lines, stat)
            out[key] = {"value": points[-1][1] if points else None, "points": points}
    return out


def alarms(cfg, conf):
    out = []
    for region in conf.get("regions") or ["us-east-1", cfg["region"]]:
        params = {"AlarmTypes": ["MetricAlarm"]}
        if conf.get("name_prefix"):
            params["AlarmNamePrefix"] = conf["name_prefix"]
        for a in _call(cfg, "cloudwatch", "describe_alarms", region, **params).get("MetricAlarms", []):
            metrics = [(a.get("Namespace"), a.get("MetricName"))] + [
                ((m.get("MetricStat") or {}).get("Metric", {}).get("Namespace"),
                 (m.get("MetricStat") or {}).get("Metric", {}).get("MetricName")) for m in a.get("Metrics") or []]
            out.append({"name": a["AlarmName"], "region": region, "state": a["StateValue"],
                        "metrics": [list(m) for m in metrics if m[1]],
                        "since": _iso(a["StateUpdatedTimestamp"]), "reason": (a.get("StateReason") or "")[:200],
                        "actions": bool(a.get("ActionsEnabled")) and bool(a.get("AlarmActions"))})
    return out


def health_checks(cfg):
    ids = cfg.get("health_checks") or {}
    if not ids:
        return {}
    names = list(ids)
    queries = [{"Id": f"h{i}", "ReturnData": True, "MetricStat": {
        "Metric": {"Namespace": "AWS/Route53", "MetricName": "HealthCheckStatus",
                   "Dimensions": [{"Name": "HealthCheckId", "Value": ids[n]}]},
        "Period": 60, "Stat": "Minimum"}} for i, n in enumerate(names)]
    out = {n: None for n in names}
    for r in _metric_data(cfg, "us-east-1", queries, 5, descending=True):
        if r["Values"]:
            out[names[int(r["Id"][1:])]] = r["Values"][0]
    return out


def fetch_cost(cfg, months_back=1):
    """비용. 조회 한 번(쪽)마다 0.01달러가 든다."""
    start, end = fetch_range(months_back=months_back)
    params = {"TimePeriod": {"Start": start, "End": end}, "Granularity": "DAILY", "Metrics": ["UnblendedCost"],
              "GroupBy": [{"Type": "DIMENSION", "Key": "SERVICE"}, {"Type": "DIMENSION", "Key": "REGION"}]}
    pages, token = [], None
    for _ in range(10):
        data = _call(cfg, "ce", "get_cost_and_usage", "us-east-1", **params, **({"NextPageToken": token} if token else {}))
        pages.append(data)
        token = data.get("NextPageToken")
        if not token:
            break
    return {"rows": parse_aws(pages), "regions": parse_aws_regions(pages)}


def fetch_forecast(cfg, now=None):
    """이번 달 말 예상 비용. AWS Cost Explorer의 비용 예측(GetCostForecast)이 내주는 값 그대로다. 조회 한 번에 0.01달러.

    월 단위로 물으면 이번 달 전체(지금까지 + 남은 날)의 예측이 온다. 자료가 모자라면 AWS가 오류를 준다.
    """
    now = now or datetime.now(timezone.utc)
    start = now.strftime("%Y-%m-%d")
    end = (now.replace(day=1) + timedelta(days=32)).replace(day=1).strftime("%Y-%m-%d")
    data = _call(cfg, "ce", "get_cost_forecast", "us-east-1", TimePeriod={"Start": start, "End": end},
                 Metric="UNBLENDED_COST", Granularity="MONTHLY")
    return {"amount": float(data["Total"]["Amount"]), "currency": data["Total"]["Unit"], "source": "AWS Cost Explorer 비용 예측"}


def inject_status(cfg, nacl_id):
    """장애 주입 상태. NACL ID(여러 개면 공백이나 쉼표로)를 모르면 None. 돌려주는 값: {"count", "total"}."""
    ids = (nacl_id or "").replace(",", " ").split()
    if not ids:
        return None
    acls = _call(cfg, "ec2", "describe_network_acls", NetworkAclIds=ids).get("NetworkAcls") or []
    return {"count": inject_count(acls), "total": len(INJECT_RULES)}


def fetch_unused(cfg):
    """삭제 뒤 남은 자원: 어디에도 붙지 않은 볼륨, 연결 안 된 고정 IP, 대상이 없는 로드밸런서. 서울과 버지니아 북부를 본다."""
    vols, ips, idle = [], [], []
    for region in dict.fromkeys([cfg.get("region"), "us-east-1"]):
        if not region:
            continue
        for v in _call(cfg, "ec2", "describe_volumes", region, Filters=[{"Name": "status", "Values": ["available"]}])["Volumes"]:
            vols.append(f'{v["VolumeId"]} ({v["Size"]}GB {v["VolumeType"]}, {region})')
        for a in _call(cfg, "ec2", "describe_addresses", region)["Addresses"]:
            if not a.get("AssociationId"):
                ips.append(f'{a.get("AllocationId", "")} ({region})')
        for lb in _call(cfg, "elbv2", "describe_load_balancers", region)["LoadBalancers"]:
            groups = _call(cfg, "elbv2", "describe_target_groups", region, LoadBalancerArn=lb["LoadBalancerArn"])["TargetGroups"]
            targets = sum(len(_call(cfg, "elbv2", "describe_target_health", region,
                                    TargetGroupArn=g["TargetGroupArn"])["TargetHealthDescriptions"]) for g in groups)
            if targets == 0:
                idle.append(f'{lb["LoadBalancerName"]} ({region})')
    return {"kinds": [{"kind": "EBS 볼륨", "what": "어디에도 붙지 않음", "items": vols},
                      {"kind": "고정 IP", "what": "연결된 곳 없음", "items": ips},
                      {"kind": "로드밸런서", "what": "대상이 하나도 없음", "items": idle}]}
