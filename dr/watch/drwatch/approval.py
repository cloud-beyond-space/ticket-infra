"""DR 스크립트의 사람 승인을 화면에서 받는다. 주고받는 것은 파일 두 개뿐이다.

스크립트(dr/approval-lib.sh)가 질문에 닿으면 <approval_dir>/pending.env 를 쓴다.
화면에서 승인하면 여기서 <approval_dir>/approved-<ID> 를 쓰고, 스크립트가 그 파일을 보고 진행한다.
dr-watch가 클라우드나 스크립트를 직접 건드리는 일은 없다. 중단은 만들지 않았다(터미널에서 한다).
"""
import os
import re

# 단계 이름 → (화면 이름, 발표 자료의 '승인 4곳'에 드는지)
STEPS = {
    "declare": ("DR 선언", True),
    "fence": ("EKS 앱 0 (AWS 쓰기 차단)", False),
    "create_azure": ("Azure 자원 만들기", False),
    "scale_nodes": ("AKS 노드 풀 증설", False),
    "promote_azure": ("Azure DB 승격", True),
    "smoke1": ("1차 점검 확인", False),
    "fb_start": ("복귀 승인", True),
    "fb_fence_check": ("AWS 쪽 쓰기 없었음 확인", False),
    "fb_maint": ("점검 시작", False),
    "overwrite_rds": ("RDS 덮어쓰기", False),
    "promote_rds": ("RDS 승격", True),
    "fb_data_check": ("데이터 확인", False),
    "fb_inject_release": ("장애 주입 해제", False),
    "fb_switch": ("스위치 ALLOW", False),
    "fb_cleanup": ("정리", False),
}
ID_OK = re.compile(r"^[A-Za-z0-9_-]{1,80}$")


def approval_dir(conf):
    if conf.get("approval_dir"):
        return conf["approval_dir"]
    if conf.get("repo_dir"):
        return os.path.join(conf["repo_dir"], "dr", "dr-logs", "approval")
    return None


def parse_env(text):
    out = {}
    for line in text.splitlines():
        key, sep, value = line.partition("=")
        if sep and key.strip():
            out[key.strip()] = value.strip()
    return out


def pending(conf):
    """지금 기다리는 질문. 없으면 None."""
    d = approval_dir(conf)
    path = os.path.join(d, "pending.env") if d else None
    if not path or not os.path.isfile(path):
        return None
    with open(path, encoding="utf-8", errors="replace") as f:
        p = parse_env(f.read())
    if not ID_OK.match(p.get("ID", "")):
        return None
    step = p.get("STEP", "")
    name, major = STEPS.get(step, (step, False))
    return {"id": p["ID"], "step": step, "name": name, "major": major,
            "irreversible": p.get("IRREVERSIBLE") == "1", "label": p.get("LABEL", ""),
            "script": p.get("SCRIPT", ""), "strategy": p.get("STRATEGY", ""), "asked_at": p.get("ASKED_AT", "")}


def approve(conf, approval_id, who):
    """지금 기다리는 질문과 ID가 같을 때만 승인 파일을 쓴다. 돌려주는 값: 승인한 질문 또는 None."""
    p = pending(conf)
    if not p or p["id"] != approval_id or not ID_OK.match(approval_id):
        return None
    who = re.sub(r"[\r\n\t]", " ", who).strip()[:40]
    path = os.path.join(approval_dir(conf), f"approved-{approval_id}")
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8", newline="\n") as f:
        f.write(who + "\n")
    os.replace(tmp, path)  # 스크립트가 반쯤 쓴 파일을 읽지 않게 한 번에 바꾼다
    return p
