#!/usr/bin/env bash
# 6. 지금 넘겨야 하는가? (장애 경과 시간과 선언 마감 시각)
source "$(dirname "$0")/dr-lib.sh"
section "6. 선언 마감 확인 $(now_utc)"
N="${DECLARE_WAIT_MIN:-5}"   # 기본 5분 (DR 구성 문서 N = 5, 리전 장애 알람이 울린 시각부터)

start="${INCIDENT_START:-}"
src="직접 지정(INCIDENT_START)"
ALARM_NAME="${REGION_DOWN_ALARM:-overtheuniverse-ticketservice-alarm-region-down}"

# Route 53 AWS 헬스 체크가 0으로 이어지고 있는 구간의 시작 시각 (최근 3시간)
r53_start() {
  aws_q cloudwatch get-metric-statistics --region us-east-1 --namespace AWS/Route53 \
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
print(s)' 2>/dev/null
}

if [ -z "$start" ]; then
  # 기준: 리전 장애 알람(us-east-1)이 ALARM 으로 바뀐 시각부터 N분 (담당자가 알림을 받은 뒤 판단할 시간을 온전히 N분 준다)
  state="$(aws_q cloudwatch describe-alarms --region us-east-1 --alarm-names "$ALARM_NAME" \
             --query 'MetricAlarms[0].StateValue' --output text)"
  case "$state" in
    ALARM)
      start="$(aws_q cloudwatch describe-alarm-history --region us-east-1 --alarm-name "$ALARM_NAME" \
                 --history-item-type StateUpdate --start-date "$(ago_utc 180)" --end-date "$(now_utc)" \
                 --max-records 50 --output json |
               python3 -c 'import json,sys
items=json.load(sys.stdin).get("AlarmHistoryItems",[])
t=""
for i in sorted(items, key=lambda x:x["Timestamp"]):
    try:
        new=json.loads(i["HistoryData"])["newState"]["stateValue"]
    except Exception:
        continue
    if new=="ALARM":
        t=i["Timestamp"]
print(t)' 2>/dev/null)"
      src="리전 장애 알람 ($ALARM_NAME)"
      ;;
    OK|INSUFFICIENT_DATA)
      r="$(r53_start)"
      if [ -n "$r" ]; then
        result INFO "6.Route 53 판정" "$r 부터 비정상, 알람은 아직 $state"
        result WARN "6.결론" "알람 전: N은 알람이 울린 뒤부터 센다. 1분마다 다시 확인"
        exit 0
      fi
      ;;
  esac
  # 알람 상태 · 이력을 못 읽으면(권한 · 네트워크) Route 53 판정 시각으로 대신한다 (선언 마감이 알람 기준보다 1 ~ 2분 이르다)
  if [ -z "$start" ] && [ "$state" != "OK" ] && [ "$state" != "INSUFFICIENT_DATA" ]; then
    start="$(r53_start)"
    [ -n "$start" ] && { src="Route 53 판정 (알람 이력을 못 읽어 대신함)"; result WARN "6.알람 조회" "$ALARM_NAME 상태 · 이력에서 시각을 못 찾음(권한 · 네트워크 · 3시간 넘음) → Route 53 판정 시각 사용"; }
  fi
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
result INFO "6.N 시작" "$start (경과 ${elapsed}분, 기준: $src)"
result INFO "6.선언 마감" "$deadline (= 시작 + N ${N}분)"

c="$(http_code "$APP_URL")"
case "$c" in
  2*|3*) result OK "6.자연 복구" "정상으로 돌아옴 ($c)" ; result OK "6.결론" "복구됨 → 종료" ; exit 0 ;;
  *) result FAIL "6.자연 복구" "계속 실패 ($c)" ;;
esac

echo "        AWS 공지는 직접 확인: https://health.aws.amazon.com/health/status (마감 안에 복구 예정 공지가 있으면 대기)"
if [ "$elapsed" -ge "$N" ]; then result FAIL "6.결론" "선언 마감 도달 → DR 선언 판단 (사람)"
else result WARN "6.결론" "대기 ($((N - elapsed))분 남음). 1분마다 다시 확인"; fi
