#!/usr/bin/env bash
# DR 스위치(aws-allowed.txt)를 바꾸고, Route 53이 그 값을 읽어 반영할 때까지 기다린다. 운영자가 직접 실행한다
#
#   ./dr/switch.sh status          지금 값과 Route 53 상태 확인 결과만 본다(아무것도 바꾸지 않는다)
#   ./dr/switch.sh deny            DENY로 바꾼다 = AWS가 살아나도 Route 53이 AWS로 보내지 않는다(DR 전환 시작)
#   ./dr/switch.sh allow           ALLOW로 바꾼다 = AWS가 정상이면 Route 53이 AWS로 보낸다(복귀)
#
# 하는 일
#   1. Blob 업로드(az, Entra ID 로그인. 공유 키 안 씀)
#   2. 인터넷에서 curl로 읽어 값이 바뀌었는지 확인. 못 읽으면 멈춘다(못 읽으면 Route 53은 DENY로 본다)
#   3. Route 53 스위치 상태 확인이 새 값을 반영할 때까지 기다린다(보통 1~2분, 30초 간격 3회)
#   4. 시각을 dr-logs/switch.log 에 남긴다(T2 · T7 측정용)
#
# 입력(환경 변수). 비우면 terraform output 에서 읽는다(azure/dr-switch, aws/50-edge 에서 init 되어 있어야 한다)
#   SWITCH_ACCOUNT   스위치 스토리지 계정 이름
#   SWITCH_URL       스위치 파일 주소(https://…/aws-allowed.txt)
#   SWITCH_HC_ID     Route 53 스위치 상태 확인 ID
#   WAIT_SEC         반영을 기다리는 최대 시간. 기본 300
#   YES=1            확인 질문을 건너뛴다
#
# 저장소 루트에서 실행한다. macOS 기본 bash(3.2)에서도 동작한다
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LOG_DIR="$ROOT/dr/dr-logs"
LOG="$LOG_DIR/switch.log"
WAIT_SEC=${WAIT_SEC:-300}
BLOB=aws-allowed.txt

die() { echo "오류: $*" >&2; exit 1; }
now() { date -u +%Y-%m-%dT%H:%M:%SZ; }
kst() { TZ=Asia/Seoul date +%H:%M:%S; }
log() { mkdir -p "$LOG_DIR"; printf '%s\t%s KST\t%s\n' "$(now)" "$(kst)" "$*" | tee -a "$LOG"; }

for c in az aws curl terraform python3; do command -v "$c" >/dev/null 2>&1 || die "$c 명령이 없다"; done

tf_out() { terraform -chdir="$ROOT/$1" output -raw "$2" 2>/dev/null || true; }
SWITCH_ACCOUNT=${SWITCH_ACCOUNT:-$(tf_out azure/dr-switch account_name)}
SWITCH_URL=${SWITCH_URL:-$(tf_out azure/dr-switch switch_url)}
if [ -z "${SWITCH_HC_ID:-}" ]; then
  SWITCH_HC_ID=$(terraform -chdir="$ROOT/aws/50-edge" output -json dr_health_check 2>/dev/null \
    | python3 -c 'import sys,json; print(json.load(sys.stdin).get("switch") or "")' 2>/dev/null || true)
fi
[ -n "$SWITCH_ACCOUNT" ] || die "SWITCH_ACCOUNT 를 알 수 없다(azure/dr-switch 에서 terraform init 했는지 확인)"
[ -n "$SWITCH_URL" ]     || die "SWITCH_URL 를 알 수 없다"
[ -n "$SWITCH_HC_ID" ]   || die "SWITCH_HC_ID 를 알 수 없다(aws/50-edge 에서 terraform init 했는지, dr_switch 를 켰는지 확인)"

read_value() { curl -s --max-time 5 -H 'Cache-Control: no-cache' "$SWITCH_URL?t=$(date +%s)" | tr -d '[:space:]'; }

# 검사 지점 중 Success 비율(%)
hc_success_pct() {
  aws route53 get-health-check-status --health-check-id "$SWITCH_HC_ID" \
    --query 'HealthCheckObservations[].StatusReport.Status' --output text 2>/dev/null \
  | tr '\t' '\n' | awk 'NF{t++} /^Success/{s++} END{if(t==0) print -1; else print int(s*100/t)}'
}

status() {
  local v p
  v=$(read_value); p=$(hc_success_pct)
  echo "스위치 파일: ${v:-읽기 실패}   ($SWITCH_URL)"
  echo "Route 53 스위치 상태 확인: 검사 지점 Success ${p}%   (50 초과 = ALLOW로 판정)"
}

case "${1:-}" in
  status) status; exit 0 ;;
  allow) TARGET=ALLOW ;;
  deny)  TARGET=DENY ;;
  *) die "사용법: $0 status | allow | deny" ;;
esac

echo "--- 바꾸기 전"; status
if [ "${YES:-}" != "1" ]; then
  if [ "$TARGET" = "DENY" ]; then
    echo "DENY 로 바꾸면 AWS가 정상이어도 Route 53이 AWS로 보내지 않는다(Azure 상태 확인을 켜지 않았다면 바로 Azure로 넘어간다)."
  else
    echo "ALLOW 로 바꾸면 AWS가 정상일 때 Route 53이 사용자를 AWS로 보낸다. RDS 쓰기 허용 · EKS 앱 복구가 끝났는지 확인한다."
  fi
  read -r -p "스위치를 $TARGET 로 바꾼다. 계속하려면 yes 입력: " ans
  [ "$ans" = "yes" ] || die "취소했다"
fi

tmp=$(mktemp); printf '%s' "$TARGET" > "$tmp"
az storage blob upload --account-name "$SWITCH_ACCOUNT" -c '$web' -n "$BLOB" -f "$tmp" \
  --content-type text/plain --overwrite --auth-mode login --only-show-errors >/dev/null
rm -f "$tmp"
log "업로드 $TARGET ($SWITCH_ACCOUNT)"

ok=""
for _ in 1 2 3 4 5; do
  [ "$(read_value)" = "$TARGET" ] && { ok=1; break; }
  sleep 2
done
[ -n "$ok" ] || { log "확인 실패: 인터넷에서 $TARGET 로 읽히지 않는다"; die "스위치 파일이 $TARGET 로 읽히지 않는다. 바로 확인한다(못 읽으면 Route 53은 DENY로 본다)"; }
log "확인 curl = $TARGET"

echo "--- Route 53 반영 대기 (최대 ${WAIT_SEC}초)"
start=$(date +%s)
while :; do
  p=$(hc_success_pct); el=$(( $(date +%s) - start ))
  if { [ "$TARGET" = "ALLOW" ] && [ "$p" -gt 50 ]; } || { [ "$TARGET" = "DENY" ] && [ "$p" -ge 0 ] && [ "$p" -le 50 ]; }; then
    log "Route 53 반영 $TARGET (Success ${p}%, ${el}초)"
    break
  fi
  [ "$el" -ge "$WAIT_SEC" ] && { log "반영 대기 시간 초과 (Success ${p}%)"; die "${WAIT_SEC}초 안에 반영되지 않았다. status 로 다시 확인한다"; }
  printf '  %3d초  Success %s%%\n' "$el" "$p"
  sleep 15
done

echo "--- 바꾼 뒤"; status
echo "서비스 DNS: $(dig +short ticket.nyannyanpunch.cloud 2>/dev/null | tr '\n' ' ')"
