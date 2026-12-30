"""DR팀의 전환·복귀 스크립트(ticket-infra의 dr/failover.sh, dr/failback.sh)를 화면에서 시작한다.

스크립트를 다시 만들지 않고 그대로 실행한다. 한 번에 하나만 돈다. 출력은 화면에 보여 주고 파일로도 남긴다.
승인은 approval.py의 파일 주고받기를 그대로 쓴다. 승인 질문에서 멈추고 싶으면 decline()이 터미널의 'N' 답과 같은 일을 한다.
dr-watch를 끄면 스크립트의 입력이 닫혀서 다음 승인 질문에서 스스로 멈춘다(진행 중이던 단계는 끝까지 간다).
이 화면이 없어도 같은 스크립트를 터미널에서 실행할 수 있다.
"""
import collections
import os
import subprocess
import threading
import time

from . import drcheck
from .cli import NO_WINDOW

# 종류 → (화면 이름, 스크립트, 인자, 추가 환경 변수)
# 장애 주입·해제는 화면에서 이미 확인(로그인, 글자 입력)을 받았으므로 스크립트의 확인 질문은 건너뛴다(YES=1)
KINDS = {"failover": ("전환", "failover.sh", [], {}), "failback": ("복귀", "failback.sh", [], {}),
         "inject": ("장애 주입", "inject.sh", ["apply"], {"YES": "1"}),
         "release": ("장애 주입 해제", "inject.sh", ["release"], {"YES": "1"})}
MIN_REASON = 5
INJECT_WORD = "주입"   # 장애 주입 버튼은 이 글자를 직접 쳐야 열린다


def nacl_id(conf):
    """장애 주입 대상 NACL. 설정(dr_scripts.nacl_id)에 없으면 DR 스크립트 설정 파일(dr-check.env)의 NACL_ID를 읽는다."""
    if conf.get("nacl_id"):
        return conf["nacl_id"]
    path = conf.get("env_file") or (os.path.join(conf["repo_dir"], "dr", "check", "dr-check.env") if conf.get("repo_dir") else None)
    if not path or not os.path.isfile(path):
        return None
    with open(path, encoding="utf-8", errors="replace") as f:
        for line in f:
            key, sep, value = line.strip().partition("=")
            if sep and key.replace("export ", "").strip() == "NACL_ID":
                return value.split("#")[0].strip().strip('"').strip("'") or None
    return None


def gate(kind, snapshot, user, login_needed, running, configured, active_run=None):
    """실행해도 되는지. 돌려주는 값: {"ok", "why", "forceable"}.

    forceable: 사유를 적으면 잠금을 풀 수 있는 경우(훈련처럼 판단 결과와 상관없이 실행할 때).
    로그인하지 않았거나, 이미 도는 중이거나, 스크립트 위치가 없으면 사유를 적어도 실행하지 않는다.
    """
    def out(ok, why, forceable=False):
        return {"ok": ok, "why": why, "forceable": forceable}

    if kind not in KINDS:
        return out(False, "종류가 틀리다")
    if not configured:
        return out(False, "DR 스크립트 위치(dr_scripts.repo_dir)가 설정되지 않았다")
    if not login_needed or not user:
        return out(False, "로그인한 계정만 실행할 수 있다. 계정 만들기: python run.py add-user 이름")
    if running:
        return out(False, "이미 실행 중인 작업이 있다")
    if kind in ("inject", "release"):
        inj = (snapshot or {}).get("inject") or {}
        count = inj.get("count")
        if kind == "release":
            return out(True, "주입 규칙을 지운다" if count else "주입 규칙이 없어도 실행할 수 있다(지울 것이 없으면 그대로 끝난다)")
        # 장애를 만드는 버튼이다. 훈련 회차를 시작했을 때만 열리고, 사유를 적어도 풀 수 없다
        if not active_run:
            return out(False, "훈련 회차를 시작해야 주입할 수 있다(기록 > 회차 기록에서 회차 시작)")
        if count is not None and count >= inj.get("total", 7):
            return out(False, "이미 주입돼 있다")
        return out(True, f"회차 진행 중: {active_run.get('strategy', '')} {active_run.get('n', '')}회차")
    if not snapshot:
        return out(False, "아직 값을 수집하기 전이다", True)
    if kind == "failover":
        pos = snapshot["drcheck"]["position"]
        if pos["key"] == "declare":
            return out(True, "판단 결과: DR 선언 판단")
        return out(False, f"판단 결과가 'DR 선언 판단'이 아니다 (지금: {pos['text']})", True)
    mysql = snapshot["cells"]["mysql"]["text"]
    if mysql == "승격":
        return out(True, "Azure가 승격된 상태다")
    return out(False, f"Azure MySQL이 승격 상태가 아니다 (지금: {mysql})", True)


class Runner:
    def __init__(self, conf, store, env_extra=None, now=None, on_line=None):
        self.conf, self.store, self.env_extra = conf, store, env_extra or {}
        self.on_line = on_line   # 스크립트가 한 줄을 낼 때마다 부른다(주입 시각 T0를 회차에 찍는 데 쓴다)
        self.now = now or (lambda: time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()))
        self.lock = threading.Lock()
        self.proc, self.job = None, None
        self.lines = collections.deque(maxlen=400)

    def running(self):
        return self.proc is not None and self.proc.poll() is None

    def start(self, kind, who, forced=False, reason="", from_step=None):
        """스크립트를 시작하고 실행 기록 번호를 돌려준다. 이미 도는 중이면 RuntimeError."""
        label, script, args, kind_env = KINDS[kind]
        repo = self.conf.get("repo_dir") or ""
        path = os.path.join(repo, "dr", script)
        if not os.path.isfile(path):
            raise RuntimeError(f"{script} 가 없다")
        bash = drcheck.find_bash(self.conf)
        if not bash:
            raise RuntimeError("bash 명령이 없다")
        with self.lock:
            if self.running():
                raise RuntimeError("이미 실행 중인 작업이 있다")
            env = dict(os.environ, **self.env_extra, **kind_env)
            if kind in ("inject", "release") and nacl_id(self.conf):
                env.setdefault("NACL_ID", nacl_id(self.conf))   # 화면이 세는 NACL. 스크립트는 직접 찾고 이 값과 다르면 경고한다
            env.setdefault("BASH44", bash.replace("\\", "/"))  # 팀 스크립트가 쓰는 bash. 설정 파일에 있으면 그 값이 이긴다
            if from_step not in (None, ""):
                env["FROM_STEP"] = str(int(from_step))
            started = self.now()
            log_dir = os.path.join(repo, "dr", "dr-logs")
            os.makedirs(log_dir, exist_ok=True)
            log_path = os.path.join(log_dir, f"drwatch-{kind}-{started.replace(':', '').replace('-', '')}.log")
            self.lines.clear()
            self.proc = subprocess.Popen([bash, path.replace("\\", "/")] + args, cwd=repo, env=env, stdin=subprocess.PIPE,
                                         stdout=subprocess.PIPE, stderr=subprocess.STDOUT, creationflags=NO_WINDOW)
            launch_id = self.store.add_launch(kind, started, who, forced, reason, log_path)
            self.job = {"id": launch_id, "kind": kind, "label": label, "script": script, "started_at": started,
                        "started_by": who, "forced": bool(forced), "reason": reason, "from_step": from_step,
                        "ended_at": None, "exit_code": None, "log_path": log_path}
            self._note(f"[dr-watch] {who} 이(가) {label}({script})을 시작했다" + (f" (잠금을 풀고 실행: {reason})" if forced else ""))
            threading.Thread(target=self._pump, args=(self.proc, self.job), name="runner", daemon=True).start()
            return launch_id

    def _note(self, text):
        self.lines.append({"ts": self.now(), "text": text})

    def _pump(self, proc, job):
        with open(job["log_path"], "a", encoding="utf-8", newline="\n") as f:
            f.write(f"# {job['started_at']} {job['started_by']} {job['script']}\n")
            for raw in proc.stdout:
                text = raw.decode("utf-8", "replace").rstrip("\r\n")
                stamp = self.now()
                self.lines.append({"ts": stamp, "text": text})
                if self.on_line:
                    try:
                        self.on_line(job, text, stamp)
                    except Exception:
                        pass
                f.write(text + "\n")
                f.flush()
            code = proc.wait()
            job["ended_at"], job["exit_code"] = self.now(), code
            f.write(f"# 끝 {job['ended_at']} 종료 코드 {code}\n")
        try:
            proc.stdin.close()
        except OSError:
            pass
        self._note(f"[dr-watch] {job['label']} 스크립트가 끝났다 (종료 코드 {code})")
        self.store.end_launch(job["id"], job["ended_at"], code)

    def decline(self):
        """승인 질문에서 멈춘다. 터미널에서 yes가 아닌 답을 친 것과 같다. 질문을 기다리는 중이 아니면 다음 질문에서 적용된다."""
        if not self.running():
            return False
        try:
            self.proc.stdin.write(b"n\n")
            self.proc.stdin.flush()
        except OSError:
            return False
        self._note("[dr-watch] 승인하지 않고 멈춤을 보냈다")
        return True

    def status(self, tail=60):
        job = dict(self.job) if self.job else None
        return {"running": self.running(), "job": job, "lines": list(self.lines)[-tail:]}
