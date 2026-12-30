"""수집한 원본 값을 화면 칸(글자, 색, 설명)으로 바꾸는 순수 함수.

색: green 정상, gray 없음·대기·조회 안 됨, yellow 생성·삭제·변경 중과 복제본, red 비정상.
값을 읽지 못하면 0이나 정상으로 채우지 않고 gray "조회 안 됨"으로 둔다.
원본(src)은 {"data": ..., "error": str|None} 꼴이고, 아직 수집 전이면 None이다.
"""
GREEN, GRAY, YELLOW, RED = "green", "gray", "yellow", "red"


def cell(text, color, detail=""):
    return {"text": text, "color": color, "detail": detail}


def unavailable(reason):
    return cell("조회 안 됨", GRAY, reason or "")


def _broken(src):
    if src is None:
        return unavailable("아직 수집 전")
    if src.get("error"):
        return unavailable(src["error"])
    return None


def service(src, azure_ips, expect_content_type="json"):
    """서비스 헬스 한 줄. 돌려주는 값: status(ok/bad/unknown), responder, color, detail."""
    def out(status, responder, color, detail):
        return {"status": status, "responder": responder, "color": color, "detail": detail,
                "text": {"ok": "정상", "bad": "비정상", "unknown": "판정 불가"}[status]}

    if src is None:
        return out("unknown", "판정 불가", GRAY, "아직 수집 전")
    if src.get("error") and not src.get("data"):
        return out("unknown", "판정 불가", GRAY, src["error"])
    p = src["data"]
    ips = p.get("ips") or []
    code = p.get("code")
    headers = {k.lower(): v for k, v in (p.get("headers") or {}).items()}
    target = "Azure" if any(ip in azure_ips for ip in ips) else ("AWS" if ips else None)
    timing = f"{code} · {p.get('ms')}ms" if code else (p.get("http_error") or "응답 없음")
    if target is None:
        return out("unknown", "판정 불가", GRAY, p.get("dns_error") or "DNS 응답 없음")
    if code is None:
        return out("bad", "응답 없음", RED, f"DNS는 {target} · {timing}")
    if target == "Azure":
        if code == 200:
            return out("ok", "Azure", GREEN, timing)
        return out("bad", "Azure", RED, timing)
    edge_error = "error" in headers.get("x-cache", "").lower()
    wrong_type = bool(expect_content_type) and expect_content_type not in headers.get("content-type", "")
    if edge_error or code >= 500 or (code == 200 and wrong_type):
        return out("bad", "점검 페이지", RED, timing)
    if code == 200:
        return out("ok", "AWS", GREEN, timing)
    return out("bad", "AWS", RED, timing)


def route53(src):
    bad = _broken(src)
    if bad:
        return bad
    reports = src["data"] or []
    if not reports:
        return unavailable("체커 보고 없음")
    ok = sum(1 for r in reports if r.startswith("Success"))
    healthy = ok * 2 > len(reports)
    return cell("정상" if healthy else "비정상", GREEN if healthy else RED,
                f"체커 {ok}/{len(reports)} 성공")


def alb(src):
    bad = _broken(src)
    if bad:
        return bad
    states = src["data"] or []
    if not states:
        return cell("0/0", RED, "등록된 대상 없음")
    healthy = sum(1 for s in states if s == "healthy")
    color = GREEN if healthy == len(states) else (RED if healthy == 0 else YELLOW)
    return cell(f"{healthy}/{len(states)}", color, "healthy/전체")


def rds(src):
    bad = _broken(src)
    if bad:
        return bad
    status = src["data"]
    if status is None:
        return cell("없음", GRAY, "인스턴스를 찾지 못함")
    if status == "available":
        return cell("살아 있음", GREEN, status)
    return cell("응답 없음", RED, status)


def _ratio(ready, total, side):
    if total == 0:
        return GRAY
    if ready == total:
        return GREEN
    if side == "azure":
        return YELLOW
    return RED if ready == 0 else YELLOW


def nodes(src, side):
    bad = _broken(src)
    if bad:
        return bad
    n = (src["data"] or {}).get("nodes")
    if not n or n["total"] == 0:
        return cell("없음", GRAY) if side == "azure" else cell("0/0", RED, "노드 없음")
    return cell(f"{n['ready']}/{n['total']}", _ratio(n["ready"], n["total"], side), "Ready/전체")


def pods(src, side, workloads, remembered_target=0):
    """앱 파드 칸과 기억할 목표 수를 돌려준다. 목표가 0으로 내려가도 직전 목표를 분모로 쓴다."""
    bad = _broken(src)
    if bad:
        return bad, remembered_target
    found = (src["data"] or {}).get("workloads") or {}
    picked = {w: found[w] for w in workloads if w in found}
    ready = sum(v["ready"] for v in picked.values())
    desired = sum(v["desired"] for v in picked.values())
    target = desired if desired > 0 else remembered_target
    detail = ", ".join(f"{w} {v['ready']}/{v['desired']}" for w, v in picked.items()) or "배포 없음"
    if target == 0:
        return cell("없음", GRAY, detail), 0
    return cell(f"{ready}/{target}", _ratio(ready, target, side), detail), target


# Azure가 알려 주는 작업 상태를 화면 글로. 만드는 중과 지우는 중을 섞어 부르지 않는다
_WORK = {"creating": ("생성 중", YELLOW), "starting": ("켜는 중", YELLOW),
         "deleting": ("삭제 중", YELLOW), "dropping": ("삭제 중", YELLOW),
         "updating": ("변경 중", YELLOW), "upgrading": ("변경 중", YELLOW),
         "stopping": ("끄는 중", YELLOW), "stopped": ("꺼짐", GRAY), "disabled": ("꺼짐", GRAY),
         "failed": ("실패", RED), "canceled": ("취소됨", RED)}


def work_state(state):
    """(글, 색). 모르는 상태는 Azure가 준 이름을 그대로 보여 준다."""
    return _WORK.get(str(state).lower(), (f"작업 중 ({state})", YELLOW))


def aks_nodes(arm_src, kube_src):
    """AKS 노드. 쿠버네티스 조회가 되면 Ready 수, 안 되면 Azure 관리 API의 노드 풀 상태."""
    bad = _broken(arm_src)
    if bad:
        return bad
    arm = arm_src["data"]
    if arm is None:
        return cell("없음", GRAY, "AKS가 없다")
    if kube_src and not kube_src.get("error") and (kube_src.get("data") or {}).get("nodes"):
        return nodes(kube_src, "azure")
    count = arm["count"]
    if arm["power"] != "Running":
        return cell("없음", GRAY, f"AKS {arm['power']}")
    if arm["provisioning"] != "Succeeded":
        text, color = work_state(arm["provisioning"])
        return cell(f"{text} (목표 {count})", color, f"AKS {arm['provisioning']}")
    return cell(f"{count}/{count}", GREEN, "Azure 관리 API 기준(쿠버네티스 Ready 수는 권한이 없어 못 봄)")


def aks_pods(arm_src, kube_src, workloads, remembered_target=0):
    bad = _broken(arm_src)
    if bad:
        return bad, remembered_target
    if arm_src["data"] is None or arm_src["data"]["power"] != "Running":
        return cell("없음", GRAY, "AKS가 없다"), remembered_target
    return pods(kube_src, "azure", workloads, remembered_target)


def mysql(src, replica_running=None):
    """Azure MySQL. 역할은 DR/Test ReplicaRunning 지표가 있을 때만 말한다."""
    bad = _broken(src)
    if bad:
        return bad
    state = src["data"]
    if state is None:
        return cell("없음", GRAY, "서버가 없다")
    if state != "Ready":
        return cell(*work_state(state), state)
    if replica_running is None:
        return cell("Ready · 역할 확인 불가", GRAY, "복제 상태 지표(DR/Test ReplicaRunning)가 없다")
    if replica_running >= 1:
        return cell("복제본", YELLOW, "복제 실행 중")
    return cell("승격", GREEN, "복제 멈춤(ReplicaRunning 0)")


def appgw(src):
    bad = _broken(src)
    if bad:
        return bad
    data = src["data"]
    if data is None:
        return cell("없음", GRAY, "App Gateway가 없다")
    servers = data.get("servers") or []
    healthy = sum(1 for s in servers if s == "Healthy")
    if data.get("state") != "Running":
        return cell("대기", GRAY, f"상태 {data.get('state')}")
    if servers and healthy == len(servers):
        return cell("정상", GREEN, f"백엔드 {healthy}/{len(servers)} Healthy")
    return cell("대기", GRAY, f"백엔드 {healthy}/{len(servers)} Healthy")
