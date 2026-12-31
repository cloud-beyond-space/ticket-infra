"""Azure 읽기 조회(azure-identity + REST). azure.py와 함수 이름과 돌려주는 값이 같다. az 명령을 띄우지 않는다.

로그인은 설정 azure.credential 로 고른다: "cli"(기본, 이 기기의 az 로그인) 또는 "managed"(VM의 관리 ID).
토큰은 메모리에만 두고 파일이나 로그에 쓰지 않는다. 자원을 바꾸는 요청은 보내지 않는다
(POST는 조회용 세 가지뿐이다: App Gateway 백엔드 상태, 비용 조회, Prometheus 조회).
"""
import json
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

from azure.identity import AzureCliCredential, ManagedIdentityCredential

from .azure import AKS_AAD_SERVER_APP, PROBE_QUERIES, parse_prom
from .cli import CmdError, run, short_error

ARM = "https://management.azure.com"
API = {"aks": "2024-02-01", "mysql": "2023-12-30", "network": "2023-11-01", "cost": "2023-11-01"}
_lock = threading.Lock()
_state = {"cred": None, "kind": None, "tokens": {}, "sub": None}


def _token(cfg, scope):
    kind = cfg.get("credential", "cli")
    with _lock:
        if _state["cred"] is None or _state["kind"] != kind:
            _state["cred"] = ManagedIdentityCredential(client_id=cfg.get("managed_identity_client_id")) \
                if kind == "managed" else AzureCliCredential()
            _state["kind"], _state["tokens"] = kind, {}
        cached = _state["tokens"].get(scope)
        if cached and cached[1] - time.time() > 300:
            return cached[0]
        try:
            t = _state["cred"].get_token(scope)
        except Exception as e:  # 로그인 만료 등. 원인 한 줄만 남긴다
            raise CmdError(short_error(str(e)))
        _state["tokens"][scope] = (t.token, t.expires_on)
        return t.token


def _request(cfg, method, url, scope=ARM + "/.default", body=None, content_type="application/json", timeout=30, retry=1):
    """돌려주는 값: (상태 코드, 본문 dict 또는 None, 머리글). 404는 예외가 아니다.

    "요청이 너무 많다"(429)면 Azure가 알려 준 시간만큼(최대 30초) 기다렸다가 한 번 더 한다."""
    headers = {"Authorization": "Bearer " + _token(cfg, scope)}
    data = None
    if body is not None:
        data = body if isinstance(body, bytes) else json.dumps(body).encode()
        headers["Content-Type"] = content_type
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            raw = r.read()
            return r.status, (json.loads(raw) if raw else None), r.headers
    except urllib.error.HTTPError as e:
        if e.code == 404:
            return 404, None, e.headers
        text = e.read().decode("utf-8", "replace")
        if e.code == 429:
            if retry > 0:
                waits = [v for k, v in e.headers.items() if "retry-after" in k.lower() and str(v).strip().isdigit()]
                time.sleep(min(30, max([int(v) for v in waits] or [10])))
                return _request(cfg, method, url, scope, body, content_type, timeout, retry - 1)
            raise CmdError("요청이 너무 많다(429). 잠시 뒤 다시 조회한다")
        raise CmdError(short_error(f"{e.code} {text}"))
    except (urllib.error.URLError, TimeoutError) as e:
        raise CmdError(short_error(f"could not connect: {e}"))


def subscription(cfg):
    """구독 ID. 설정에 없으면 az 로그인 상태에서 한 번만 읽는다."""
    if cfg.get("subscription_id"):
        return cfg["subscription_id"]
    with _lock:
        if not _state["sub"]:
            _state["sub"] = run(["az", "account", "show", "--query", "id", "-o", "tsv"], timeout=40).strip()
        return _state["sub"]


def _resource(cfg, provider, name):
    return (f"{ARM}/subscriptions/{subscription(cfg)}/resourceGroups/{urllib.parse.quote(cfg['resource_group'])}"
            f"/providers/{provider}/{urllib.parse.quote(name)}")


def aks(cfg):
    """AKS가 없으면 None. 있으면 노드 풀 합계와 상태."""
    code, data, _ = _request(cfg, "GET", _resource(cfg, "Microsoft.ContainerService/managedClusters", cfg["aks_name"])
                             + "?api-version=" + API["aks"])
    if code == 404:
        return None
    props = data.get("properties") or {}
    pools = props.get("agentPoolProfiles") or []
    return {"count": sum(p.get("count") or 0 for p in pools), "provisioning": props.get("provisioningState"),
            "power": (props.get("powerState") or {}).get("code", "Running")}


def mysql_state(cfg):
    code, data, _ = _request(cfg, "GET", _resource(cfg, "Microsoft.DBforMySQL/flexibleServers", cfg["mysql_server"])
                             + "?api-version=" + API["mysql"])
    return None if code == 404 else (data.get("properties") or {}).get("state")


def app_gateway(cfg):
    base = _resource(cfg, "Microsoft.Network/applicationGateways", cfg["app_gateway"])
    code, gw, _ = _request(cfg, "GET", base + "?api-version=" + API["network"])
    if code == 404:
        return None
    state = (gw.get("properties") or {}).get("operationalState")
    servers = []
    if state == "Running":
        # 백엔드 상태는 요청을 넣고 결과 주소를 다시 읽는 방식이다(조회용 POST)
        code, health, headers = _request(cfg, "POST", base + "/backendhealth?api-version=" + API["network"], body=b"",
                                         content_type="application/json")
        where = headers.get("Location") or headers.get("Azure-AsyncOperation")
        for _ in range(15):
            if code == 200 or not where:
                break
            time.sleep(2)
            code, health, _h = _request(cfg, "GET", where)
        for pool in (health or {}).get("backendAddressPools", []):
            for settings in pool.get("backendHttpSettingsCollection", []):
                servers += [s.get("health") for s in settings.get("servers", [])]
    return {"state": state, "servers": servers}


def aks_token(cfg=None):
    """AKS에 보여 줄 로그인 토큰. 메모리에만 둔다."""
    return _token(cfg or {}, AKS_AAD_SERVER_APP + "/.default")


def aks_to_eks_probe(cfg):
    endpoint = cfg.get("prometheus_query_endpoint")
    if not endpoint:
        return None
    out = {}
    for key, query in PROBE_QUERIES.items():
        code, data, _ = _request(cfg, "POST", endpoint.rstrip("/") + "/api/v1/query",
                                 scope="https://prometheus.monitor.azure.com/.default",
                                 body=("query=" + urllib.parse.quote(query, safe="")).encode(),
                                 content_type="application/x-www-form-urlencoded")
        if code == 404:
            raise CmdError("Prometheus 쿼리 주소가 없다(not found)")
        out[key] = parse_prom(data)
    return out


def fetch_cost(conf, cfg, months_back=1):
    """비용(우리 리소스 그룹만)."""
    from .cost import azure_query, azure_region_query, parse_azure, parse_azure_groups, parse_azure_regions
    code, data, _ = _request(cfg, "POST", f"{ARM}/subscriptions/{subscription(cfg)}/providers/Microsoft.CostManagement/query"
                             f"?api-version={API['cost']}", body=azure_query(months_back=months_back), timeout=90)
    if code == 404:
        raise CmdError("비용 조회 주소가 없다(not found)")
    needles = conf.get("azure_resource_groups_contain") or []
    out = {"rows": parse_azure(data, needles), "groups": parse_azure_groups(data, needles)}
    try:   # 리전별은 한 번 더 물어야 한다. 실패하면 리전별만 이전 값을 남긴다
        code, by_region, _ = _request(cfg, "POST", f"{ARM}/subscriptions/{subscription(cfg)}/providers/Microsoft.CostManagement/query"
                                      f"?api-version={API['cost']}", body=azure_region_query(months_back=months_back), timeout=90)
        if code == 200:
            out["regions"] = parse_azure_regions(by_region, needles)
    except (CmdError, ValueError):
        pass
    return out


def fetch_forecast(cfg, groups=None, now=None):
    """이번 달 말 예상 비용. Azure 포털의 비용 분석이 보여 주는 예측과 같은 방식이다:
    이번 달 1일부터 말일까지를 물어, 지난 날의 실제 비용과 남은 날의 예측을 Azure가 내준 그대로 더한다.

    groups: 이 리소스 그룹들만 볼 때 그 이름들. None이면 구독 전체(포털과 같은 범위).
    """
    from datetime import datetime, timedelta, timezone
    if groups is not None and not groups:
        return None
    now = now or datetime.now(timezone.utc)
    last = ((now.replace(day=1) + timedelta(days=32)).replace(day=1) - timedelta(days=1)).strftime("%Y-%m-%d")
    dataset = {"granularity": "Daily", "aggregation": {"totalCost": {"name": "Cost", "function": "Sum"}}}
    if groups is not None:
        dataset["filter"] = {"dimensions": {"name": "ResourceGroupName", "operator": "In", "values": sorted(groups)}}
    body = {"type": "ActualCost", "timeframe": "Custom",
            "timePeriod": {"from": now.strftime("%Y-%m-01") + "T00:00:00Z", "to": last + "T23:59:59Z"},
            "dataset": dataset, "includeActualCost": True, "includeFreshPartialCost": True}
    code, data, _ = _request(cfg, "POST", f"{ARM}/subscriptions/{subscription(cfg)}/providers/Microsoft.CostManagement/forecast"
                             f"?api-version={API['cost']}", body=body, timeout=60)
    props = (data or {}).get("properties") or {}
    cols = [c["name"] for c in props.get("columns", [])]
    if code == 404 or "Cost" not in cols or not props.get("rows"):
        return None
    i, cur = cols.index("Cost"), cols.index("Currency") if "Currency" in cols else None
    if "CostStatus" in cols and not any(r[cols.index("CostStatus")] == "Forecast" for r in props["rows"]):
        return None   # 예측 줄이 없으면 월말 예상이 아니다
    return {"amount": sum(float(r[i]) for r in props["rows"]), "currency": props["rows"][0][cur] if cur is not None else "KRW",
            "source": "Azure Cost Management 예측 (포털의 비용 분석과 같은 값)"}


def _group_of(resource_id):
    parts = (resource_id or "").split("/")
    low = [p.lower() for p in parts]
    return parts[low.index("resourcegroups") + 1] if "resourcegroups" in low and low.index("resourcegroups") + 1 < len(parts) else ""


def _list(cfg, url):
    out = []
    while url:
        code, data, _ = _request(cfg, "GET", url, timeout=60)
        if code == 404 or not data:
            break
        out += data.get("value", [])
        url = data.get("nextLink")
    return out


def fetch_unused(conf, cfg):
    """삭제 뒤 남은 자원(우리 리소스 그룹만): 어디에도 붙지 않은 디스크, 연결 안 된 공인 IP."""
    from .cost import ours
    needles = conf.get("azure_resource_groups_contain") or []
    base = f"{ARM}/subscriptions/{subscription(cfg)}/providers"
    disks = [f'{d.get("name")} ({(d.get("properties") or {}).get("diskSizeGB")}GB, {_group_of(d.get("id"))})'
             for d in _list(cfg, f"{base}/Microsoft.Compute/disks?api-version=2023-10-02")
             if ours(_group_of(d.get("id")), needles) and (d.get("properties") or {}).get("diskState") == "Unattached"]
    ips = []
    for a in _list(cfg, f"{base}/Microsoft.Network/publicIPAddresses?api-version=2023-09-01"):
        p = a.get("properties") or {}
        if ours(_group_of(a.get("id")), needles) and not p.get("ipConfiguration") and not p.get("natGateway"):
            ips.append(f'{a.get("name", "")} ({_group_of(a.get("id"))})')
    return {"kinds": [{"kind": "디스크", "what": "어디에도 붙지 않음", "items": disks},
                      {"kind": "공인 IP", "what": "연결된 곳 없음", "items": ips}]}
