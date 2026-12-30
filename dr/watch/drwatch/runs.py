"""회차 계산(순수 함수). 시각은 모두 UTC ISO 문자열(예: 2026-12-18T12:00:00Z)."""
from datetime import datetime, timezone
from statistics import median

PHASES = ["T0", "T1", "T2", "T3", "T4", "T5", "T6", "T7", "FB_START", "FB_END"]
STRATEGIES = ["웜", "파일럿", "백업", "약식"]
COMPARED = ["웜", "파일럿", "백업"]


def now_iso():
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def parse(ts):
    return datetime.strptime(ts, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)


def _gap(phases, start, end):
    a, b = phases.get(start), phases.get(end)
    if not a or not b:
        return None
    return int((parse(b["ts"]) - parse(a["ts"])).total_seconds())


def compute(run):
    """전체 RTO = T6 − T0, 기술 RTO = T6 − T2, 페일백 = FB_END − FB_START (초). 없으면 None."""
    phases = run.get("phases") or {}
    return {
        "rto_total": _gap(phases, "T0", "T6"),
        "rto_tech": _gap(phases, "T2", "T6"),
        "failback": _gap(phases, "FB_START", "FB_END"),
    }


def summarize(runs):
    """구성별 중앙값. 약식 회차와 끝나지 않은 회차는 넣지 않는다."""
    out = {}
    for strategy in COMPARED:
        done = [r for r in runs if r["strategy"] == strategy and r.get("ended")]
        row = {"count": len(done)}
        for field in ("rto_total", "rto_tech", "failback"):
            values = [compute(r)[field] for r in done]
            values = [v for v in values if v is not None]
            row[field] = median(values) if values else None
        rpos = [r["rpo"] for r in done if r.get("rpo") is not None]
        row["rpo"] = median(rpos) if rpos else None
        out[strategy] = row
    return out


def phases_from_points(points, started, known):
    """고해상도 DRPhase 기록에서 아직 안 찍힌 단계와 그 시각을 뽑는다.

    points는 [시각, 값]을 오래된 것부터. 회차 시작 전 값은 지난 회차 것이라 버린다.
    같은 단계가 여러 번 나오면 처음 나온 시각을 쓴다.
    """
    found = {}
    for ts, value in points:
        phase = phase_from_metric(value)
        if phase and ts >= started and phase not in known and phase not in found:
            found[phase] = ts
    return sorted(found.items(), key=lambda p: p[1])


def phase_from_metric(value):
    """DRPhase 지표 값(0~7)을 단계 이름으로."""
    if value is None:
        return None
    n = int(round(value))
    return f"T{n}" if 0 <= n <= 7 else None
