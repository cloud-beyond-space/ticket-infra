"""kubectl get으로 노드, 디플로이먼트, 파드를 읽는다. 전용 접속 파일(kube/)만 쓰고 PC 기본 설정은 건드리지 않는다."""
import os
import re
import time

from . import azure
from .cli import run, run_json
from .config import path_in_root

_token = {"value": None, "at": 0}


token_provider = azure.aks_token  # 라이브러리 방식이면 수집기가 바꿔 끼운다


def _aks_token():
    if not _token["value"] or time.time() - _token["at"] > 1800:
        _token["value"], _token["at"] = token_provider(), time.time()
    return _token["value"]


def _ready(conditions):
    return any(c["type"] == "Ready" and c["status"] == "True" for c in conditions or [])


def node_rows(items):
    """노드마다 이름, Ready 여부, 가용 영역, AKS 노드 풀 종류(system/user)."""
    rows = []
    for n in items:
        labels = n["metadata"].get("labels") or {}
        rows.append({"name": n["metadata"]["name"], "ready": _ready(n["status"].get("conditions")),
                     "zone": labels.get("topology.kubernetes.io/zone", ""),
                     "mode": labels.get("kubernetes.azure.com/mode", "")})
    return rows


def pod_rows(items):
    """파드마다 올라간 노드, 앱 이름, 만들어진 시각, Ready가 된 시각. 끝난 파드는 뺀다."""
    rows = []
    for p in items:
        status = p.get("status") or {}
        if status.get("phase") in ("Succeeded", "Failed"):
            continue
        labels = p["metadata"].get("labels") or {}
        ready_at = next((c.get("lastTransitionTime") for c in status.get("conditions") or []
                         if c["type"] == "Ready" and c["status"] == "True"), None)
        rows.append({"name": p["metadata"]["name"], "node": (p.get("spec") or {}).get("nodeName") or "",
                     "app": labels.get("app") or labels.get("app.kubernetes.io/name") or "",
                     "phase": status.get("phase") or "", "ready": ready_at is not None,
                     "created": p["metadata"].get("creationTimestamp"), "ready_at": ready_at,
                     "restarts": sum(c.get("restartCount", 0) for c in status.get("containerStatuses") or [])})
    return rows


def read(kubeconfig, namespace, token=None):
    path = path_in_root(kubeconfig)
    if not os.path.exists(path):
        raise FileNotFoundError("접속 파일이 없다(python -m drwatch setup-kube)")
    base = ["kubectl", "--kubeconfig", path, "--request-timeout=8s"]
    if token:
        base += ["--token", token]
    nodes = run_json(base + ["get", "nodes", "-o", "json"], timeout=15)["items"]
    node_list = node_rows(nodes)
    ready = sum(1 for n in node_list if n["ready"])
    deploys = run_json(base + ["get", "deployments", "-n", namespace, "-o", "json"], timeout=15)["items"]
    workloads = {d["metadata"]["name"]: {"desired": d["spec"].get("replicas", 0),
                                         "ready": d.get("status", {}).get("readyReplicas", 0) or 0}
                 for d in deploys}
    try:  # 파드 목록을 못 읽어도 노드와 디플로이먼트 숫자는 그대로 보여 준다
        pods = pod_rows(run_json(base + ["get", "pods", "-n", namespace, "-o", "json"], timeout=15)["items"])
        detail = {"nodes": node_list, "pods": pods}
    except Exception:
        detail = None
    return {"nodes": {"ready": ready, "total": len(nodes)}, "workloads": workloads, "detail": detail}


def read_eks(cfg):
    return read(cfg["kubeconfig"], cfg["namespace"])


def read_aks(cfg):
    return read(cfg["kubeconfig"], cfg["namespace"], token=_aks_token())


def setup(cfg):
    """전용 접속 파일 두 개를 만든다. AKS 파일에는 주소와 인증서만 남기고 로그인 정보는 넣지 않는다."""
    a, z = cfg["aws"], cfg["azure"]
    eks_path, aks_path = path_in_root(a["kubeconfig"]), path_in_root(z["kubeconfig"])
    os.makedirs(os.path.dirname(eks_path), exist_ok=True)
    run(["aws", "--profile", a["profile"], "eks", "update-kubeconfig", "--name", a["eks_cluster"],
         "--region", a["region"], "--kubeconfig", eks_path], timeout=60)
    print("EKS 접속 파일:", eks_path)
    run(["az", "aks", "get-credentials", "-g", z["resource_group"], "-n", z["aks_name"],
         "--file", aks_path, "--overwrite-existing"], timeout=60)
    with open(aks_path, encoding="utf-8") as f:
        text = f.read()
    server = re.search(r"server:\s*(\S+)", text).group(1)
    ca = re.search(r"certificate-authority-data:\s*(\S+)", text).group(1)
    with open(aks_path, "w", encoding="utf-8", newline="\n") as f:
        f.write("apiVersion: v1\nkind: Config\nclusters:\n- name: aks\n  cluster:\n"
                f"    server: {server}\n    certificate-authority-data: {ca}\n"
                "contexts:\n- name: aks\n  context: {cluster: aks, user: aks}\n"
                "current-context: aks\nusers:\n- name: aks\n  user: {}\n")
    print("AKS 접속 파일:", aks_path)
