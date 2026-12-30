"""설정 읽기. 키나 비밀번호는 설정에 넣지 않는다(프로필 이름과 자원 이름만)."""
import json
import os

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
REQUIRED = {
    "service": ["host", "path", "azure_ips"],
    "aws": ["profile", "region", "health_check_id", "rds_instance", "eks_cluster",
            "kubeconfig", "namespace", "workloads"],
    "azure": ["resource_group", "aks_name", "mysql_server", "app_gateway",
              "kubeconfig", "namespace", "workloads"],
}


def validate(cfg):
    problems = []
    for section, keys in REQUIRED.items():
        if section not in cfg:
            problems.append(f"'{section}' 항목이 없다")
            continue
        for key in keys:
            if key not in cfg[section]:
                problems.append(f"'{section}.{key}' 값이 없다")
    return problems


def path_in_root(rel):
    return rel if os.path.isabs(rel) else os.path.join(ROOT, rel)


def scripts_repo():
    """dr-watch가 ticket-infra의 dr/watch/ 안에 있으면 그 저장소 위치. 아니면 None."""
    dr = os.path.dirname(ROOT)
    if os.path.isfile(os.path.join(dr, "failover.sh")) and os.path.isdir(os.path.join(dr, "check")):
        return os.path.dirname(dr)
    return None


def load(path=None):
    path = path or os.environ.get("DRWATCH_CONFIG") or os.path.join(ROOT, "config.json")
    if not os.path.exists(path):
        raise SystemExit(f"{path} 가 없다. config.example.json을 config.json으로 복사해 고친다.")
    with open(path, encoding="utf-8") as f:
        cfg = json.load(f)
    problems = validate(cfg)
    if problems:
        raise SystemExit("config.json 문제: " + "; ".join(problems))
    cfg.setdefault("port", 8787)
    if os.environ.get("DRWATCH_PORT") or os.environ.get("PORT"):  # 같은 기기에서 하나 더 띄울 때
        cfg["port"] = int(os.environ.get("DRWATCH_PORT") or os.environ["PORT"])
    cfg.setdefault("drtest", {"namespace": "DR/Test", "region": "us-east-1"})
    cfg.setdefault("links", {})
    cfg.setdefault("phase_labels", {})
    # 아래는 없어도 화면이 뜬다. 값이 없는 기능의 칸은 "조회 안 됨"이 된다
    cfg.setdefault("dr_scripts", {})      # repo_dir(ticket-infra 폴더), bash, env_file, precheck_sec, judge_sec
    ds = cfg["dr_scripts"]
    if ds.get("repo_dir"):                # 상대 경로는 dr-watch 폴더 기준
        ds["repo_dir"] = os.path.normpath(path_in_root(ds["repo_dir"]))
    elif scripts_repo():                  # 같은 저장소 안에 있으면 적지 않아도 된다
        ds["repo_dir"] = scripts_repo()
    cfg.setdefault("ops", {})             # rds_cpu_max, rds_conn_max, cross_namespace
    cfg.setdefault("alarms", {})          # regions(기본 us-east-1과 서울), name_prefix
    cfg.setdefault("cost", {})            # azure_resource_groups, refresh_hours
    cfg.setdefault("bind", "127.0.0.1")
    return cfg
