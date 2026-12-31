"""aws, az, kubectl을 읽기 명령으로만 부르는 공통 도구. 명령줄과 출력은 로그에 남기지 않는다."""
import json
import shutil
import subprocess

NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)


class CmdError(Exception):
    pass


def run(args, timeout=25, env=None):
    exe = shutil.which(args[0])
    if not exe:
        raise CmdError(f"{args[0]} 명령이 PC에 없다")
    try:
        p = subprocess.run([exe] + list(args[1:]), capture_output=True, timeout=timeout,
                           env=env, creationflags=NO_WINDOW)
    except subprocess.TimeoutExpired:
        raise CmdError(f"{args[0]} 응답이 {timeout}초를 넘겼다")
    out = p.stdout.decode("utf-8", "replace")
    if p.returncode != 0:
        err = p.stderr.decode("utf-8", "replace").strip()
        raise CmdError(short_error(err or out))
    return out


def run_json(args, timeout=25, env=None):
    out = run(args, timeout, env).strip()
    return json.loads(out) if out else None


def short_error(text):
    """오류 글에서 원인 한 줄만 남긴다."""
    low = text.lower()
    if "forbidden" in low or "does not have access" in low or "authorizationfailed" in low:
        return "읽기 권한 없음"
    if "az login" in low or "expiredtoken" in low or "token has expired" in low or "sso" in low:
        return "로그인이 만료됐다(다시 로그인)"
    if "could not connect" in low or "unable to connect" in low or "no such host" in low or "timeout" in low:
        return "연결 안 됨"
    if "resourcenotfound" in low or "was not found" in low or "could not be found" in low:
        return "자원이 없다(not found)"  # 긴 오류 글이 잘리면 '없음'을 못 알아보므로 먼저 줄인다
    lines = [line.strip() for line in text.splitlines() if line.strip()]
    return (lines[-1] if lines else "알 수 없는 오류")[:160]
