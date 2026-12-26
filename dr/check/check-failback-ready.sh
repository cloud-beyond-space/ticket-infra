#!/usr/bin/env bash
# 7~11. 복귀 판단 (Azure → AWS): 돌아와도 되는가. 읽기만 하고 아무것도 바꾸지 않는다
# 복귀는 급하지 않다. Azure에서 서비스가 돌고 있으므로 AWS가 확실히 안정된 것을 보고 계획된 점검 시간에 돌아온다
# 사람만 판단할 수 있는 항목(7 AWS 공지, 11 점검 시간 · 담당자)은 질문으로 확인한다. FAILBACK_ASK=0 이면 묻지 않고 PENDING
#   7  AWS가 장애 해결을 공지했나 (훈련: 장애 주입 해제가 공지를 대신한다)
#   8  원인이었던 기능이 일정 시간 계속 정상인가 (두 AZ VPC DNS · RDS 연결, ALB 원본, 서울 API)
#   9  AWS가 사용자 없이 대기 중인가 (스위치 DENY = 사용자 차단, EKS 앱 0 = RDS 쓰기 차단)
#   10 데이터를 손실 없이 옮길 수 있나 (RDS에만 있는 거래 0건, 역방향 복제 경로 · binlog 보관)
#   11 점검 시간 · 담당자가 확보됐나
source "$(dirname "$0")/dr-lib.sh"
section "7~11. 복귀 판단 [전략: $STRATEGY] $(now_utc)"
ROOT="$(cd "$DR_DIR/../.." && pwd)"
ask() { # ask <항목> <질문>
  if [ "${FAILBACK_ASK:-1}" = 0 ] || [ ! -t 0 ]; then result PENDING "$1" "사람 확인 필요: $2"; return; fi
  printf '%s [y/N] ' "$2"; read -r a
  case "$a" in y|Y|yes) result OK "$1" "확인함" ;; *) result FAIL "$1" "아님: $2" ;; esac
}

# 7. AWS 공지 / 훈련에서는 주입 해제
n="$(bash "$ROOT/dr/inject.sh" status 2>/dev/null | sed -n 's/.*주입 규칙 수: *\([0-9]\) *\/ *7.*/\1/p' | head -1)"
if [ "${n:-x}" = 0 ]; then result OK "7.장애 주입" "해제됨 (0/7)"
elif [ -n "$n" ]; then result FAIL "7.장애 주입" "아직 ${n}/7 남음 (훈련이면 inject.sh release)"
else result PENDING "7.장애 주입" "조회 실패"; fi
ask "7.AWS 공지" "실제 장애라면 AWS Health 공개 페이지에서 서울 리전 이벤트가 Resolved 인가? (훈련이면 y)"

# 8. 원인 기능이 계속 정상인가
if aws_q sts get-caller-identity --region "$AWS_REGION" >/dev/null; then result OK "8.서울 API" "응답"; else result FAIL "8.서울 API" "응답 없음"; fi
c="$(http_code "${ALB_URL:-x}")"
[ "$c" = 200 ] && result OK "8.ALB 원본" "200 ($ALB_URL)" || result INFO "8.ALB 원본" "$c (EKS 앱 0이면 503이 정상. 9번 참고)"
pods="$(kq "$KCTX_AWS" -n "$DIAG_NS" get pods -l "$DIAG_LABEL" --field-selector=status.phase=Running -o name)"
if [ -z "$pods" ]; then result PENDING "8.두 AZ 진단" "진단 DaemonSet 없음 (VPC DNS · RDS 연결을 AZ별로 확인할 수 없음)"
else
  bad=0; for p in $pods; do
    kq "$KCTX_AWS" -n "$DIAG_NS" exec "${p#pod/}" -- dig +short +time=2 +tries=1 @"$VPC_DNS" "$RDS_HOST" | grep -q . || bad=$((bad+1))
    kq "$KCTX_AWS" -n "$DIAG_NS" exec "${p#pod/}" -- nc -z -w 3 "$RDS_HOST" 3306 >/dev/null || bad=$((bad+1))
  done
  [ "$bad" = 0 ] && result OK "8.두 AZ 진단" "VPC DNS · RDS 3306 정상" || result FAIL "8.두 AZ 진단" "실패 ${bad}건 (정상 유지 시간을 처음부터 다시 센다)"
fi
result INFO "8.안정 시간" "${FAILBACK_STABLE_MIN:-30}분 동안 8번이 계속 OK여야 한다. 1분마다 다시 실행해 dr-logs 로 확인"

# 9. 사용자 차단 · 쓰기 차단
s="$(http_body "$SWITCH_URL" | tr -d '[:space:]')"
[ "$s" = DENY ] && result OK "9.사용자 차단" "스위치 DENY" || result FAIL "9.사용자 차단" "스위치 ${s:-읽기 실패} (DENY 여야 사용자가 AWS로 오지 않는다)"
rep="$(kq "$KCTX_AWS" -n "$APP_NS" get deploy backend -o jsonpath='{.spec.replicas}')"
[ "$rep" = 0 ] && result OK "9.RDS 쓰기 차단" "EKS backend 0" || result FAIL "9.RDS 쓰기 차단" "EKS backend ${rep:-조회 실패} (RDS를 붙이기 전에는 0. RDS read_only 는 파라미터 그룹이라 쓰지 않는다)"

# 10. 데이터
if kq "$KCTX_AWS" -n "$APP_NS" get pod rds-toolbox >/dev/null; then
  out="$(bash "$ROOT/dr/rds/failback-rds.sh" check 2>&1)"
  echo "$out" | grep -q 'RDS에만 있는 거래: 0건' && result OK "10.RDS에만 있는 거래" "0건 → 같은 RDS를 GTID로 다시 붙인다(빠른 길)" \
    || result FAIL "10.RDS에만 있는 거래" "$(echo "$out" | sed -n 's/.*RDS에만 있는 거래: //p' | head -1) → RDS 스냅샷 · 거래 추출 후 덤프로 다시 채운다(느린 길)"
  echo "$out" | grep -q '연결$' && result OK "10.역방향 경로" "RDS 쪽 → Azure MySQL 3306" || result FAIL "10.역방향 경로" "연결 실패"
  echo "$out" | grep -q 'Azure 승격됨' && result OK "10.Azure 상태" "승격됨" || result WARN "10.Azure 상태" "아직 RDS의 복제본(DR 중이 아님?)"
else result PENDING "10.데이터" "rds-toolbox 없음 (./dr/rds/rds-toolbox.sh up)"; fi

# 11. 사람
ask "11.점검 시간" "사용자가 적은 시간이고 점검 공지를 했나?"
ask "11.담당자" "승인자 · 실행자 · 확인자가 대기 중인가?"

f="$(count_status 7 FAIL)$(count_status 8 FAIL)$(count_status 9 FAIL)$(count_status 10 FAIL)$(count_status 11 FAIL)"
p="$(( $(count_status 7 PENDING) + $(count_status 8 PENDING) + $(count_status 10 PENDING) + $(count_status 11 PENDING) ))"
if [ "$f" != 00000 ]; then result FAIL "7~11.결론" "복귀 보류. FAIL 항목을 해결한다"
elif [ "$p" -gt 0 ]; then result WARN "7~11.결론" "PENDING ${p}건을 사람이 확인한 뒤 복귀 승인 요청"
else result OK "7~11.결론" "복귀 승인 요청 가능 (사람이 승인하면 failback 시작)"; fi
