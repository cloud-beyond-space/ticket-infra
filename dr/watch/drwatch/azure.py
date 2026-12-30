"""Azure 읽기 조회. PC의 az 로그인 상태를 그대로 쓰고 show/list 계열만 부른다."""
from .cli import CmdError, run, run_json

AKS_AAD_SERVER_APP = "6dae42f8-4368-4678-94ff-3960e28e3630"  # AKS 공용 로그인 대상 ID(비밀 아님)


def _missing(e):
    text = str(e).lower()
    return "notfound" in text or "not found" in text or "could not be found" in text


def _show(args):
    try:
        return run_json(["az"] + args + ["-o", "json"], timeout=40)
    except CmdError as e:
        if _missing(e):
            return None
        raise


def aks(cfg):
    """AKS가 없으면 None. 있으면 노드 풀 합계와 상태."""
    data = _show(["aks", "show", "-g", cfg["resource_group"], "-n", cfg["aks_name"]])
    if data is None:
        return None
    pools = data.get("agentPoolProfiles") or []
    return {"count": sum(p.get("count") or 0 for p in pools),
            "provisioning": data.get("provisioningState"),
            "power": (data.get("powerState") or {}).get("code", "Running")}


def mysql_state(cfg):
    data = _show(["mysql", "flexible-server", "show", "-g", cfg["resource_group"], "-n", cfg["mysql_server"]])
    return None if data is None else data.get("state")


def app_gateway(cfg):
    gw = _show(["network", "application-gateway", "show", "-g", cfg["resource_group"], "-n", cfg["app_gateway"]])
    if gw is None:
        return None
    state = gw.get("operationalState")
    servers = []
    if state == "Running":
        health = _show(["network", "application-gateway", "show-backend-health",
                        "-g", cfg["resource_group"], "-n", cfg["app_gateway"]]) or {}
        for pool in health.get("backendAddressPools", []):
            for settings in pool.get("backendHttpSettingsCollection", []):
                servers += [s.get("health") for s in settings.get("servers", [])]
    return {"state": state, "servers": servers}


def aks_token():
    """AKS에 보여 줄 로그인 토큰. 메모리에만 두고 파일이나 로그에 쓰지 않는다."""
    return run(["az", "account", "get-access-token", "--resource", AKS_AAD_SERVER_APP,
                "--query", "accessToken", "-o", "tsv"], timeout=40).strip()


PROBE_QUERIES = {
    "success": 'max by (check) (last_over_time(probe_success{job="ticket-remote",dr_source="aks-dev"}[90s]))',
    "code": 'max by (check) (last_over_time(probe_http_status_code{job="ticket-remote",dr_source="aks-dev"}[90s]))',
}


def parse_prom(data):
    """Prometheus 즉시 조회 응답 → {check 이름: 값}."""
    if not data or data.get("status") != "success":
        raise CmdError("Prometheus 응답이 success가 아니다")
    return {r["metric"].get("check", ""): float(r["value"][1]) for r in data["data"]["result"]}


def aks_to_eks_probe(cfg):
    """AKS에서 본 AWS 경로(healthz, readyz)의 성공 여부와 HTTP 코드. Azure 관리형 Prometheus를 읽는다.

    설정: azure.prometheus_query_endpoint (Azure Monitor 작업 영역의 쿼리 주소). 없으면 None.
    표본이 없으면 그 check는 결과에 없다(성공도 실패도 아니다).
    """
    import os
    import tempfile
    from urllib.parse import quote
    endpoint = cfg.get("prometheus_query_endpoint")
    if not endpoint:
        return None
    out = {}
    for key, query in PROBE_QUERIES.items():
        fd, path = tempfile.mkstemp(prefix="drwatch-prom-", suffix=".txt")  # 따옴표·중괄호가 든 식은 파일로 넘긴다
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write("query=" + quote(query, safe=""))
        try:
            data = run_json(["az", "rest", "--method", "post", "--url", endpoint.rstrip("/") + "/api/v1/query",
                             "--resource", "https://prometheus.monitor.azure.com",
                             "--headers", "Content-Type=application/x-www-form-urlencoded",
                             "--body", "@" + path, "-o", "json"], timeout=40)
        finally:
            os.remove(path)
        out[key] = parse_prom(data)
    return out
