#!/usr/bin/env bash
# 6. 지금 넘겨야 하는가? (장애 경과 시간과 선언 마감 시각)
source "$(dirname "$0")/dr-lib.sh"
section "6. 선언 마감 확인 $(now_utc)"
N="${DECLARE_WAIT_MIN:-5}"   # 기본 5분 (DR 구성 문서 N = 5)

start="${INCIDENT_START:-}"
if [ -z "$start" ]; then
  # Route 53 AWS 헬스 체크 상태가 0으로 이어지고 있는 구간의 시작 시각 (최근 3시간)
  start="$(aws_q cloudwatch get-metric-statistics --region us-east-1 --namespace AWS/Route53 \
            --metric-name HealthCheckStatus --dimensions Name=HealthCheckId,Value="$R53_HC_AWS" \
            --start-time "$(ago_utc 180)" --end-time "$(now_utc)" --period 60 --statistics Minimum --output json |
           python3 -c 'import json,sys
d=sorted(json.load(sys.stdin)["Datapoints"], key=lambda x:x["Timestamp"])
s=""
for p in d:
    if p["Minimum"]<1:
        s=s or p["Timestamp"]
    else:
        s=""
print(s)' 2>/dev/null)"
fi

if [ -z "$start" ]; then
  result OK "6.장애 시작" "현재 비정상 구간 없음"
  result OK "6.결론" "선언할 상황 아님"
  exit 0
fi

read -r elapsed deadline <<<"$(python3 - "$start" "$N" <<'PY'
import sys, datetime
s = sys.argv[1].replace("Z", "+00:00")
t0 = datetime.datetime.fromisoformat(s)
if t0.tzinfo is None:
    t0 = t0.replace(tzinfo=datetime.timezone.utc)
now = datetime.datetime.now(datetime.timezone.utc)
dl = t0 + datetime.timedelta(minutes=int(sys.argv[2]))
print(int((now - t0).total_seconds() // 60), dl.astimezone(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"))
PY
)"
result INFO "6.장애 시작" "$start (경과 ${elapsed}분)"
result INFO "6.선언 마감" "$deadline (= 시작 + N ${N}분)"

c="$(http_code "$APP_URL")"
case "$c" in
  2*|3*) result OK "6.자연 복구" "정상으로 돌아옴 ($c)" ; result OK "6.결론" "복구됨 → 종료" ; exit 0 ;;
  *) result FAIL "6.자연 복구" "계속 실패 ($c)" ;;
esac

echo "        AWS 공지는 직접 확인: https://health.aws.amazon.com/health/status (마감 안에 복구 예정 공지가 있으면 대기)"
if [ "$elapsed" -ge "$N" ]; then result FAIL "6.결론" "선언 마감 도달 → DR 선언 판단 (사람)"
else result WARN "6.결론" "대기 ($((N - elapsed))분 남음). 1분마다 다시 확인"; fi
