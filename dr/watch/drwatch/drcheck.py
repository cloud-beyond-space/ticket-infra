"""DR팀 판단 스크립트(ticket-infra의 dr/check/*.sh)를 그대로 불러 결과 TSV를 읽는다.

판단 기준을 여기서 다시 만들지 않는다. 화면에 보이는 값이 DR팀 스크립트의 판단과 항상 같게 하려는 것이다.
스크립트는 읽기만 한다(dr/check/dr-lib.sh 첫 줄 참고).
"""
import os
import shutil
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor

from .cli import NO_WINDOW, CmdError

PRECHECK = ["dr-precheck"]
JUDGE = ["check-user-impact", "check-recent-change", "check-region-scope",
         "check-ha-recovery", "check-azure-ready", "check-declare-deadline"]
STATUSES = ("OK", "WARN", "FAIL", "INFO", "SKIP", "PENDING")


def parse_tsv(text):
    """한 줄 = 시각<탭>상태<탭>항목<탭>설명. 모양이 다른 줄은 버린다."""
    rows = []
    for line in text.splitlines():
        parts = line.rstrip("\r").split("\t", 3)
        if len(parts) == 4 and parts[1] in STATUSES:
            rows.append({"ts": parts[0], "status": parts[1], "item": parts[2], "detail": parts[3]})
    return rows


def group(rows):
    """항목 이름의 번호(0.~11.)로 묶는다. 같은 항목이 두 번 나오면 뒤의 것이 이긴다. '결론' 줄은 따로 뺀다."""
    groups = {}
    for r in rows:
        num, _, name = r["item"].partition(".")
        if not num.replace("~", "").isdigit():
            continue
        g = groups.setdefault(num, {"conclusion": None, "items": []})
        entry = {"name": name, "status": r["status"], "detail": r["detail"]}
        if name == "결론":
            g["conclusion"] = entry
        else:
            g["items"] = [i for i in g["items"] if i["name"] != name] + [entry]
    return groups


def find_bash(conf):
    """Windows에서는 System32의 WSL bash가 먼저 잡힐 수 있어서 Git Bash를 먼저 찾는다."""
    if conf.get("bash"):
        return conf["bash"]
    if sys.platform == "win32":
        for p in (r"C:\Program Files\Git\bin\bash.exe", r"C:\Program Files (x86)\Git\bin\bash.exe"):
            if os.path.isfile(p):
                return p
    return shutil.which("bash")


def _run_one(bash, script, conf, env_extra, timeout):
    fd, tmp = tempfile.mkstemp(prefix="drwatch-", suffix=".tsv")
    os.close(fd)
    env = dict(os.environ, RESULT_FILE=tmp.replace("\\", "/"), **env_extra)
    if conf.get("env_file"):
        env["DR_ENV_FILE"] = conf["env_file"].replace("\\", "/")
    try:
        try:
            p = subprocess.run([bash, script], capture_output=True, timeout=timeout, env=env,
                               stdin=subprocess.DEVNULL, creationflags=NO_WINDOW)
        except subprocess.TimeoutExpired:
            raise CmdError(f"{os.path.basename(script)} 가 {timeout}초를 넘겼다")
        with open(tmp, encoding="utf-8", errors="replace") as f:
            rows = parse_tsv(f.read())
        if not rows:  # 결과를 한 줄도 못 남겼으면 실행 자체가 안 된 것이다
            err = (p.stderr or p.stdout).decode("utf-8", "replace").strip().splitlines()
            raise CmdError((err[-1] if err else f"{os.path.basename(script)} 결과 없음")[:160])
        return rows
    finally:
        try:
            os.remove(tmp)
        except OSError:
            pass


def run(conf, names, env_extra=None, timeout=120):
    """스크립트 여러 개를 동시에 돌리고 묶은 결과를 돌려준다. 설정이 없으면 CmdError."""
    repo = conf.get("repo_dir")
    if not repo:
        raise CmdError("dr_scripts.repo_dir 설정이 없다")
    check_dir = os.path.join(repo, "dr", "check")
    if not os.path.isdir(check_dir):
        raise CmdError("판단 스크립트 폴더가 없다(dr/check)")
    bash = find_bash(conf)
    if not bash:
        raise CmdError("bash 명령이 없다")
    scripts = [os.path.join(check_dir, n + ".sh").replace("\\", "/") for n in names]
    rows, errors = [], []
    with ThreadPoolExecutor(max_workers=len(scripts)) as pool:
        futures = [pool.submit(_run_one, bash, s, conf, env_extra or {}, timeout) for s in scripts]
        for name, f in zip(names, futures):
            try:
                rows += f.result()
            except CmdError as e:
                errors.append(f"{name}: {e}")
    if not rows:
        raise CmdError("; ".join(errors)[:300] or "결과 없음")
    return {"groups": group(rows), "errors": errors}


def precheck(conf, env_extra=None):
    return run(conf, PRECHECK, env_extra)


def judge(conf, env_extra=None):
    return run(conf, JUDGE, env_extra)
