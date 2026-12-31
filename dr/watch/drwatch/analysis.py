"""끝난 회차의 기록을 Claude API에 보내 분석 글을 받는다.

보내는 것은 회차의 단계 시각, 그 사이의 시간표, 같은 구성의 지난 회차 숫자뿐이다.
키는 설정에 두지 않는다. anthropic SDK가 환경(ANTHROPIC_API_KEY 또는 ant auth login)에서 읽는다.
"""
import json
import re

from . import runs

DEFAULTS = {"model": "claude-opus-5-6", "mask": True}
# 설정에서 이름이나 주소가 들어 있는 자리. 가리기를 켜면 이 값들을 자리 이름으로 바꿔 보낸다.
NAMED = {
    "service": ["host", "azure_ips"],
    "aws": ["health_check_id", "rds_instance", "eks_cluster", "target_group_name_contains"],
    "azure": ["resource_group", "aks_name", "mysql_server", "app_gateway"],
}
IPV4 = re.compile(r"\b\d{1,3}(?:\.\d{1,3}){3}\b")
ACCOUNT = re.compile(r"\b\d{12}\b")

SYSTEM = """너는 재해 복구(DR) 훈련 기록을 읽고 결과를 정리하는 엔지니어다.
티켓 예매 서비스가 AWS 서울 리전에서 운영되고, 장애가 나면 Azure Korea Central의 대기 환경으로 넘어간다.

받는 자료는 한 회차의 기록이다.
- phases: 단계 시각(UTC). T0 장애 주입, T1 감지, T2 전환 선언, T3과 T4는 전환 작업 중간 단계, T5 전환 끝, T6 서비스 복구, T7 기능 확인. FB_START와 FB_END는 페일백 시작과 끝. source가 "수동"이면 사람이 버튼으로 찍은 시각이다.
- computed: 전체 RTO(T6-T0), 기술 RTO(T6-T2), 페일백(FB_END-FB_START). 단위는 초.
- rpo, lost, dup: 사람이 적은 RPO(초), 사라진 예매 수, 이중 예매 수. 비어 있으면 측정하지 않은 것이다.
- events: 회차 동안 감시 화면에서 값이 바뀐 기록(무엇이 어떤 값에서 어떤 값으로).
- previous: 같은 구성의 지난 회차 숫자.

아래 순서로 쓴다. 소제목은 한 줄로 쓰고 그 아래에 글을 쓴다.
요약
구간별 시간
눈에 띄는 점
지난 회차와 비교
다음 회차에서 확인할 것

규칙
- 자료에 있는 숫자와 시각만 쓴다. 구간 시간은 단계 시각의 차로 계산해서 초와 분으로 적는다.
- 기록으로 확인되는 것과 네 추정을 구분한다. 추정에는 "추정"이라고 적는다. 파드 로그나 쿠버네티스 이벤트는 자료에 없으니 원인을 단정하지 않는다.
- 빠진 단계나 비어 있는 값은 없다고 적고, 지어내지 않는다.
- 지난 회차가 없으면 비교할 회차가 없다고 한 줄만 쓴다.
- 꺾쇠로 감싼 이름(<aws.rds_instance> 같은 것)은 가린 자원 이름이다. 그대로 쓴다.
- 마크다운 문법(#, *, 표)을 쓰지 않는다. 문장은 "~다"로 끝내고 짧게 쓴다."""


NO_LOGIN = "API 로그인이 안 되어 있다. ant auth login 을 하거나 ANTHROPIC_API_KEY 를 넣고 프로그램을 다시 켠다."


class AnalysisError(Exception):
    """화면에 그대로 보여 줄 수 있는 실패."""


def settings(cfg):
    return {**DEFAULTS, **(cfg.get("ai") or {})}


def mask(text, cfg):
    """설정에 적힌 자원 이름과 주소, IP, 계정 번호를 가린다."""
    names = []
    for section, keys in NAMED.items():
        for key in keys:
            value = (cfg.get(section) or {}).get(key)
            for v in value if isinstance(value, list) else [value]:
                if isinstance(v, str) and v:
                    names.append((v, f"<{section}.{key}>"))
    for value, label in sorted(names, key=lambda p: -len(p[0])):  # 긴 이름부터. 짧은 이름이 긴 이름의 일부일 수 있다
        text = re.sub(re.escape(value), label, text, flags=re.IGNORECASE)
    return ACCOUNT.sub("<계정>", IPV4.sub("<ip>", text))


def _numbers(run):
    return {"strategy": run["strategy"], "n": run["n"], "started": run["started"], "ended": run["ended"],
            "computed": runs.compute(run), "rpo": run["rpo"], "lost": run["lost"], "dup": run["dup"]}


def build_payload(run, events, all_runs, labels):
    """모델에 보낼 자료. events는 이 회차 시간 안의 시간표 줄(오래된 것부터)."""
    previous = [_numbers(r) for r in all_runs
                if r["id"] != run["id"] and r["strategy"] == run["strategy"] and r.get("ended")]
    return {
        **_numbers(run),
        "note": run.get("note") or "",
        "phases": {p: run["phases"][p] for p in runs.PHASES if p in run["phases"]},
        "phase_labels": labels,
        "events": [{"ts": e["ts"], "what": e["label"], "old": e["old"], "new": e["new"]} for e in events],
        "previous": previous,
    }


def analyze(cfg, payload, client=None):
    """분석 글과 답한 모델 이름을 돌려준다. 실패하면 AnalysisError."""
    conf = settings(cfg)
    body = json.dumps(payload, ensure_ascii=False, indent=1)
    if conf["mask"]:
        body = mask(body, cfg)
    try:
        import anthropic
    except ImportError:
        raise AnalysisError("anthropic 패키지가 없다. pip install anthropic 으로 설치한다.")
    try:
        client = client or anthropic.Anthropic()
        response = client.beta.messages.create(
            model=conf["model"],
            max_tokens=8000,
            output_config={"effort": "medium"},
            betas=["server-side-fallback-2026-07-01"],
            fallbacks="default",  # 모델이 거절하면 같은 요청을 다른 모델로 한 번 더 돌린다
            system=SYSTEM,
            messages=[{"role": "user", "content": "이 회차 기록을 분석한다.\n\n" + body}],
        )
    except anthropic.AuthenticationError:
        raise AnalysisError(NO_LOGIN)
    except TypeError as e:  # 키도 로그인도 없으면 SDK가 요청을 보내기 전에 TypeError를 낸다
        if "authentication" not in str(e):
            raise
        raise AnalysisError(NO_LOGIN)
    except anthropic.APIConnectionError:
        raise AnalysisError("Claude API에 연결하지 못했다. 인터넷 연결을 확인한다.")
    except anthropic.APIStatusError as e:
        raise AnalysisError(f"Claude API 오류 ({e.status_code}): {str(e.message)[:200]}")
    except anthropic.AnthropicError as e:
        raise AnalysisError(f"Claude API를 부르지 못했다: {str(e)[:200]}")
    if response.stop_reason == "refusal":
        raise AnalysisError("모델이 이 요청에 답하지 않았다.")
    text = "\n".join(b.text for b in response.content if b.type == "text").strip()
    if not text:
        raise AnalysisError("빈 답이 왔다. 다시 눌러 본다.")
    if response.stop_reason == "max_tokens":
        text += "\n\n(글이 길어 여기서 잘렸다.)"
    return {"text": text, "model": response.model, "masked": bool(conf["mask"])}
