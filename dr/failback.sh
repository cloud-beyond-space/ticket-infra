#!/usr/bin/env bash
# DR 복귀(Azure → AWS) 실행. 2026-12-19 역방향 복제 단독 시험에서 확정한 순서다
# 단계마다 확인 질문을 하고 시각을 dr/dr-logs/failback.log 에 남긴다(T7a 점검 시작, T7b 복귀 완료)
#
#   ./dr/failback.sh            복귀 시작
#   ./dr/failback.sh status     지금 상태만 본다(dr/failover.sh status 와 같다)
#
# 순서
#   0 복귀 판단(7~11, dr-status.sh --failback) → 사람 승인
#   1 역방향 복제 준비: Azure 복제 계정(mysql-failback-prepare.sh) → RDS 받이 통 → RDS를 Azure 복제본으로(attach)
#     Azure는 아직 서비스 중이다. 미리 따라잡게 한다
#   2 점검 시작(T7a): Azure 앱 0 → App Gateway 점검 화면, Azure read_only ON → Azure 헬스 체크 503
#   3 데이터 확인: 역방향 복제 따라잡음(GTID) + verify-failback.sh --before-promote (데이터 · 스키마 일치)
#   ── 되돌릴 수 없는 지점 ──
#   4 RDS 승격(detach)
#   5 AWS 원복: 장애 주입 해제(훈련), EKS 앱을 전환 전 개수로. 사용자 차단(스위치 DENY)은 유지
#   6 2차 점검: verify-failback.sh --before-switch (aws-origin 으로 시험, 사용자 경로와 분리)
#   7 스위치 ALLOW → Route 53이 AWS로 복귀
#   8 스모크(T7b): 서비스 도메인이 AWS에서 응답
#   9 정리: 받이 통 삭제, RDS · Azure 복제 계정 삭제(Key Vault 비밀번호는 남김), 받이 통 DDL을 Azure에서 미리 건너뛰기,
#     정방향 복제 재연결(GTID 초기화 없이), Azure read_only ON, Azure 앱 평소 상태, 사전 점검
#
# 전제
#   - dr/failover.sh 로 전환한 상태(EKS 앱 0, 스위치 DENY, Azure가 주 DB)
#   - 운영자 PC IP가 Azure Key Vault 허용 목록에 있다(복제 계정 비밀번호를 만들고 읽는다)
#   - RDS 보안 그룹 아웃바운드 → Azure MySQL 3306 (aws/15-vpn/main-dr-failback.tf)
#   - 정방향 재연결용 RDS CA 번들: SOURCE_CA_FILE (기본 ~/dr-work/ap-northeast-2-bundle.pem)
#
# 백업 전략(STRATEGY=backup)은 느린 길이다(덤프에 GTID가 없어 역방향 복제를 붙일 수 없다): dr/backup-strategy/backup-strategy.sh
#   1 RDS 스냅샷 · RDS에만 있는 예매 추출 → 2 점검 시작(같음) → 3 Azure 덤프 → ── 되돌릴 수 없는 지점 ──
#   4 RDS 덮어쓰기 + verify-failback.sh --before-promote(행 수 · 예매 내용) → 5~8 같음 → 9 평소 백업 다시 켬 · 새 덤프 → AKS · App Gateway · MySQL 삭제
#
# 이어서 하기: FROM_STEP=2 ./dr/failback.sh  (1단계 역방향 복제가 이미 붙어 있을 때 2단계 점검 시작부터)
#   FROM_STEP=N 은 N 앞 단계를 모두 건너뛴다(0~9). 멈춘 단계 번호를 넣는다. 예) 5단계에서 멈췄으면 FROM_STEP=5
#   되돌릴 수 없는 지점 질문은 4단계에 붙어 있다(FROM_STEP=4 면 다시 묻는다)
# 입력(환경 변수): YES=1 확인 질문 건너뛰기(되돌릴 수 없는 지점은 YES_PROMOTE=1 이 따로 필요), 나머지는 dr/failover.sh 와 같다
set -Eeuo pipefail   # -E: 함수 안 오류에도 ERR trap 메시지
trap 'echo "오류: ${BASH_SOURCE[0]##*/} ${LINENO}줄에서 멈췄다 (명령: $BASH_COMMAND)" >&2' ERR

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LOG_DIR="$ROOT/dr/dr-logs"; LOG="$LOG_DIR/failback.log"; STATE="$LOG_DIR/failover-state.env"
[ -f "$ROOT/dr/check/dr-check.env" ] && . "$ROOT/dr/check/dr-check.env"
STRATEGY=${STRATEGY:-warm}
KCTX_AWS=${KCTX_AWS:-dr-aws}; KCTX_AZURE=${KCTX_AZURE:-dr-azure}; NS=${APP_NS:-ticketing}
AZ_RG=${AZ_RG:-OverTheUniverse-TicketService-dev-rg-core}
AZ_SERVER=${AZ_SERVER:-otuticket-dev-uhyw-mysql}
KEY_VAULT=${KEY_VAULT:-kv-otuticket-dev-uhyw}
BASH44=${BASH44:-/opt/homebrew/bin/bash}
SCRIPTS="$ROOT/azure/core/modules/data/scripts"
SERVICE=${SERVICE_DOMAIN:-ticket.nyannyanpunch.cloud}
RDS_HOST=${RDS_HOST:-overtheuniverse-ticketservice-db-main.c3aesoy4onid.ap-northeast-2.rds.amazonaws.com}
REPL_SECRET=${REPL_SECRET:-ticketing/dr/replication}
SOURCE_CA_FILE=${SOURCE_CA_FILE:-$HOME/dr-work/ap-northeast-2-bundle.pem}
FB="$ROOT/dr/rds/failback-rds.sh"
BS="$ROOT/dr/backup-strategy/backup-strategy.sh"

die() { echo "오류: $*" >&2; exit 1; }
now() { date -u +%Y-%m-%dT%H:%M:%SZ; }
kst() { TZ=Asia/Seoul date +%H:%M:%S; }
log() { mkdir -p "$LOG_DIR"; printf '%s\t%s KST\t[%s]\t%s\n' "$(now)" "$(kst)" "$STRATEGY" "$*" | tee -a "$LOG"; }
step() { echo; echo "== $*"; }
# shellcheck disable=SC1091
. "$ROOT/dr/approval-lib.sh"   # confirm: 터미널 yes 또는 dr-watch 화면 승인
ask() { [ "${YES:-}" = 1 ] && return 0; confirm "$1" 0 "$2 계속할까?" || die "중단했다 (여기까지의 기록: $LOG)"; }
ka() { kubectl --context "$KCTX_AWS" -n "$NS" --request-timeout=10s "$@"; }
kz() { kubectl --context "$KCTX_AZURE" -n "$NS" --request-timeout=20s "$@"; }
ro() { az mysql flexible-server parameter set -g "$AZ_RG" -s "$AZ_SERVER" -n read_only --value "$1" -o none; }
team() { ( kubectl config use-context "$KCTX_AZURE" >/dev/null
           cd "$SCRIPTS" && RG="$AZ_RG" SERVER="$AZ_SERVER" KUBE_POD=mysql-toolbox KEY_VAULT="$KEY_VAULT" "$BASH44" "./$1" ); }
for c in kubectl az aws curl; do command -v "$c" >/dev/null 2>&1 || die "$c 명령이 없다"; done
[ -x "$BASH44" ] || die "bash 4.4 이상이 필요하다(BASH44=$BASH44)"

failback() {
  FROM_STEP=${FROM_STEP:-0}
  [ "$FROM_STEP" -gt 0 ] && echo "FROM_STEP=$FROM_STEP: 0~$((FROM_STEP-1))단계는 이미 했다고 보고 건너뛴다"
  if [ "$FROM_STEP" -le 0 ]; then
  step "0. 복귀 판단 (7~11)"
  bash "$ROOT/dr/check/dr-status.sh" --failback || true
  ask fb_start "복귀 판단 결과를 보고 사람이 복귀를 승인했다."
  log "복귀 승인"
  fi
  if grep -q '^FENCE_FAILED=' "$STATE" 2>/dev/null; then
    echo "주의: 전환 때 AWS 펜싱을 못 했다($(grep '^FENCE_FAILED=' "$STATE" | tail -1 | cut -d= -f2)). DR 기간에 AWS 앱이 RDS에 썼을 수 있다" >&2
    echo "  EKS 앱을 0으로 맞추고, RDS gtid_executed 가 failover.log 의 'RPO 기준'보다 늘지 않았는지(AWS 쪽 쓰기 없음) 확인한다" >&2
    ask fb_fence_check "AWS 쪽 쓰기가 없었음을 확인했다."
  fi
  # 5단계부터는 EKS 앱을 되살린 뒤라 이 확인을 하지 않는다
  if [ "$FROM_STEP" -le 4 ]; then
    [ "$(ka get deploy backend -o jsonpath='{.spec.replicas}' 2>/dev/null)" = 0 ] || die "EKS backend가 0이 아니다. RDS에 앱이 쓰는 상태로는 RDS를 복제본으로 붙일 수 없다"
  fi
  if [ "$FROM_STEP" -le 1 ]; then

  step "1. 역방향 복제 준비 (Azure → RDS)"
  echo "AKS 앱 개수(평소 상태로 되돌릴 때 쓴다): $(kz get deploy -o jsonpath='{range .items[*]}{.metadata.name}={.spec.replicas} {end}')"
  kz get deploy -o jsonpath='{range .items[*]}{.metadata.name}={.spec.replicas}{"\n"}{end}' | sed 's/^/AKS_DR_/; s/-/_/g' >> "$STATE"
  [ "$(az mysql flexible-server parameter show -g "$AZ_RG" -s "$AZ_SERVER" -n read_only --query value -o tsv)" = OFF ] || die "Azure read_only 가 OFF 가 아니다(Azure가 주 DB인 상태여야 한다)"
  if [ "$STRATEGY" = backup ]; then
  # 느린 길: 역방향 복제 대신 RDS 스냅샷(되돌아갈 지점)과 RDS에만 있는 예매(덤프 시각 뒤) 추출
  "$ROOT/dr/rds/rds-toolbox.sh" up
  YES=1 bash "$BS" rds-snapshot
  bash "$BS" rds-extract
  log "느린 길 준비: RDS 스냅샷, RDS에만 있는 예매 추출"
  else
  YES=1 team mysql-failback-prepare.sh
  "$ROOT/dr/rds/rds-toolbox.sh" up
  "$FB" check
  YES=1 "$FB" prepare
  YES=1 "$FB" attach
  log "역방향 복제 시작"
  fi
  fi

  if [ "$FROM_STEP" -le 2 ]; then
  step "2. 점검 시작 (T7a): Azure 앱 0, Azure read_only ON"
  ask fb_maint "사용자에게 점검 화면이 나가고 Azure 쓰기가 멈춘다."
  # Azure도 내려가면 Route 53 주 · 보조가 둘 다 비정상 → 주(AWS)로 보낸다. AWS 입구(ALB)에서도 점검 화면을 준다
  bash "$ROOT/dr/maintenance/alb.sh" on || echo "경고: ALB 점검 규칙을 넣지 못했다. 사용자가 ALB 503 또는 점검 전 AWS 를 볼 수 있다" >&2
  kz scale deploy --all --replicas=0 >/dev/null
  ro ON
  log "T7a 점검 시작 (Azure 앱 0, read_only ON)"
  echo "점검 화면: $(curl -s -o /dev/null -w '%{http_code}' --max-time 5 --resolve "$SERVICE:443:${AZURE_RESOLVE##*:}" "https://$SERVICE/" || true) (App Gateway 502 + 점검 페이지)"

  fi

  if [ "$FROM_STEP" -le 3 ]; then
  if [ "$STRATEGY" = backup ]; then
  step "3. Azure 덤프 [backup] (쓰기가 멈춘 Azure 전체, 세션 테이블 제외)"
  bash "$BS" azure-dump
  log "Azure 덤프 (복귀용)"
  else
  step "3. 데이터 확인"
  for i in $(seq 1 30); do "$FB" skip-session >/dev/null || die "세션 외 복제 오류. failback-rds.sh status 로 확인"; "$FB" status | grep -q '^OK    따라잡음' && break; echo "따라잡는 중... ($i/30)"; sleep 10; done
  "$FB" status
  "$FB" status | grep -q '^OK    따라잡음' || die "5분 안에 따라잡지 못했다. failback-rds.sh status 로 오류 확인"
  bash "$ROOT/dr/verify/verify-failback.sh" --before-promote || true
  log "역방향 복제 따라잡음, 데이터 확인"
  fi

  fi

  if [ "$FROM_STEP" -le 4 ]; then
  step "── 되돌릴 수 없는 지점: RDS를 다시 주 DB로 ──"
  if [ "$STRATEGY" = backup ]; then
    [ "${YES_PROMOTE:-}" = 1 ] || confirm overwrite_rds 1 'RDS 앱 테이블을 Azure 덤프로 덮어쓸까? (돌아갈 지점: RDS 스냅샷)' || die "중단했다. RDS는 그대로다(Azure 서비스로 되돌리려면 Azure read_only OFF, 앱 증설)"
  else
  [ "${YES_PROMOTE:-}" = 1 ] || confirm promote_rds 1 'RDS 승격(복제 해제)을 진행할까?' || die "중단했다. RDS는 Azure의 복제본으로 붙어 있다(Azure 서비스로 되돌리려면 Azure read_only OFF, 앱 증설)"
  fi

  if [ "$STRATEGY" = backup ]; then
  step "4. RDS 덮어쓰기 [backup] → 데이터 확인"
  YES_REFILL=1 bash "$BS" rds-refill
  log "RDS 덮어쓰기 (Azure 덤프)"
  bash "$ROOT/dr/verify/verify-failback.sh" --before-promote || true
  ask fb_data_check "데이터 확인(B3 · B4: Azure와 RDS 행 수 · 예매 내용)을 봤다. FAIL 이면 여기서 멈추고 조치한다(돌아갈 지점: RDS 스냅샷)."
  log "RDS = Azure 데이터 확인"
  else
  step "4. RDS 승격"
  YES=1 "$FB" detach
  log "RDS 승격 (복제 해제)"
  fi

  fi

  if [ "$FROM_STEP" -le 5 ]; then
  step "5. AWS 원복 (사용자 차단 = 스위치 DENY 유지)"
  # 훈련: 주입이 남아 있으면 해제한다(확인 질문). 출력을 먼저 받아 두고 본다
  # (status | grep -q 로 이으면 grep 이 먼저 끝날 때 pipefail 이 실패로 읽어, 규칙이 0개인데도 release 를 부른다. 12-26 훈련에서 RDS 승격 직후 여기서 멈췄다)
  inj=$(bash "$ROOT/dr/inject.sh" status 2>/dev/null || true)
  case "$inj" in
    *'주입 규칙 수: 0 / 7'*) echo "장애 주입: 해제됨 (0/7)" ;;
    *) # 질문은 여기서 confirm 으로 받는다. inject.sh 가 직접 물으면 dr-watch 화면에 뜨지 않아 RDS 승격 직후에 멈춘다
       ask fb_inject_release "장애 주입 규칙이 남아 있거나 조회하지 못했다. 주입 규칙(80~83, 90~92)을 지운다."
       YES=1 bash "$ROOT/dr/inject.sh" release ;;
  esac
  for d in backend frontend; do
    n=$(sed -n "s/^EKS_${d}=//p" "$STATE" 2>/dev/null | tail -1); n=${n:-2}
    ka scale deploy "$d" --replicas="$n" >/dev/null; echo "EKS $d → $n"
  done
  # ka 의 --request-timeout=10s 는 watch 를 10초에 끊는다(파드가 10초 안에 안 뜨면 실패하고, RDS 승격 뒤라 중간 상태로 멈춘다).
  # failover.sh 7단계와 같이 rollout status 는 --timeout 만 쓴다
  kubectl --context "$KCTX_AWS" -n "$NS" rollout status deploy/backend --timeout=300s
  kubectl --context "$KCTX_AWS" -n dr-diag --request-timeout=10s scale deploy/dr-probe --replicas=1 >/dev/null 2>&1 && echo "dr-probe(heartbeat) 1"
  log "EKS 앱 복구, dr-probe 1"

  fi

  if [ "$FROM_STEP" -le 6 ]; then
  step "6. 2차 점검 (aws-origin, 사용자 경로와 분리. 서비스 도메인은 ALB 점검 규칙으로 점검 화면)"
  bash "$ROOT/dr/verify/verify-failback.sh" --before-switch || true
  ask fb_switch "2차 점검 결과를 확인했다. FAIL 이 있으면 여기서 멈추고 조치한다. 스위치를 ALLOW 로 바꾼다."

  fi

  if [ "$FROM_STEP" -le 7 ]; then
  step "7. 스위치 ALLOW"
  YES=1 "$ROOT/dr/switch.sh" allow
  log "스위치 ALLOW"
  bash "$ROOT/dr/maintenance/alb.sh" off || echo "경고: ALB 점검 규칙을 빼지 못했다. ./dr/maintenance/alb.sh off 를 직접 실행한다" >&2
  log "ALB 점검 규칙 뺌 (사용자가 AWS 서비스를 받기 시작)"

  fi

  if [ "$FROM_STEP" -le 8 ]; then
  step "8. 스모크 (T7b)"
  for i in $(seq 1 12); do
    v=$(curl -s --max-time 5 "https://$SERVICE/api/version" || true)
    echo "$v" | grep -q aws && break; echo "아직 Azure 또는 캐시 응답: ${v:-없음} ($i/12)"; sleep 10
  done
  w=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "https://$SERVICE/api/health/writable" || true)
  echo "서비스 응답: $v, writable $w"
  echo "$v" | grep -q aws && [ "$w" = 200 ] && log "T7b 복귀 완료 (AWS 응답, writable 200)" || log "스모크 미통과: $v / $w (DNS 캐시 TTL 60초. 다시 확인)"

  fi

  if [ "$FROM_STEP" -le 9 ]; then
  if [ "$STRATEGY" = backup ]; then
  step "9. 정리 [backup]: 평소 백업 다시 켬 · 새 덤프 → AKS · App Gateway · MySQL 삭제 (백업 평소 상태)"
  ask fb_cleanup "카톡방에 공지했다. Azure 자원을 지워 백업 평소 상태로 돌린다."
  YES=1 bash "$BS" cleanup
  bash "$ROOT/dr/check/dr-status.sh" --precheck || true
  else
  step "9. 정리: 정방향 복제 재연결, Azure 평소 상태"
  ask fb_cleanup "Azure 쪽 정리를 한다(앱은 0, 잠깐 read_only OFF 로 계정 삭제 · 건너뛰기 → 정방향 재연결 → read_only ON)."
  YES=1 "$FB" cleanup
  echo "DROP USER IF EXISTS 'failback_repl'@'10.0.0.0/255.255.0.0';" | "$FB" rds-sql
  # 준비물은 Azure read_only 를 끄기 전에 확인한다. 끈 뒤에 멈추면 Azure 가 쓰기 가능한 채로 남는다
  [ -r "$SOURCE_CA_FILE" ] || die "RDS CA 번들이 없다: $SOURCE_CA_FILE (curl -so ~/dr-work/ap-northeast-2-bundle.pem https://truststore.pki.rds.amazonaws.com/ap-northeast-2/ap-northeast-2-bundle.pem)"
  SOURCE_PASSWORD=$(aws secretsmanager get-secret-value --secret-id "$REPL_SECRET" --query SecretString --output text |
    python3 -c 'import json,sys;print(json.load(sys.stdin)["password"])')
  [ -n "$SOURCE_PASSWORD" ] || die "복제 계정 암호를 읽지 못했다: $REPL_SECRET"
  # 여기부터 read_only ON 으로 되돌릴 때까지 어디서 멈추든 read_only 를 다시 켠다
  trap 'echo "정리 도중 멈췄다. Azure read_only 를 다시 켠다" >&2; ro ON || echo "경고: read_only ON 실패. 직접 켠다: az mysql flexible-server parameter set -g $AZ_RG -s $AZ_SERVER -n read_only --value ON" >&2' EXIT
  ro OFF   # Azure 앱 0 이라 쓰는 곳이 없다. 계정 삭제 · 건너뛰기에 필요
  echo "DROP USER IF EXISTS 'failback_repl'@'10.0.0.0/255.255.0.0';" | "$FB" az-sql
  YES=1 "$FB" azure-skip
  ( export SOURCE_PASSWORD; kubectl config use-context "$KCTX_AZURE" >/dev/null; cd "$SCRIPTS"
    RG="$AZ_RG" SERVER="$AZ_SERVER" KUBE_POD=mysql-toolbox SOURCE_HOST="$RDS_HOST" SOURCE_USER=repl_azure \
    SOURCE_CA_FILE="$SOURCE_CA_FILE" SKIP_GTID_RESET=1 YES=1 "$BASH44" ./mysql-replication-start.sh )
  unset SOURCE_PASSWORD
  ro ON
  trap - EXIT
  log "정방향 복제 재연결, Azure read_only ON"
  bash "$ROOT/dr/monitor/alarms.sh" on    # 복제가 다시 돌므로 us-east-1 DR 복제 경보 알림을 켠다
  # Azure 앱 평소 상태: 전환 전 값으로 되돌린다. frontend 기본 2, backend 기본 1
  # (웜 스탠바이: 대기 overlay aks-standby 가 backend 1. read_only ON 을 켠 뒤라 backend 가 떠도 쓰지 못한다)
  # 파일럿은 바로 아래에서 AKS 를 지우므로 backend 를 올리지 않는다
  n=$(sed -n 's/^AKS_frontend=//p' "$STATE" 2>/dev/null | head -1); kz scale deploy frontend --replicas="${n:-2}" >/dev/null || true
  if [ "$STRATEGY" != pilot ]; then
    n=$(sed -n 's/^AKS_backend=//p' "$STATE" 2>/dev/null | head -1); kz scale deploy backend --replicas="${n:-1}" >/dev/null || true
    echo "Azure backend → ${n:-1} (평소 상태)"
  fi
  if [ "$STRATEGY" = pilot ]; then
    # 파일럿 평소 상태: AKS · App Gateway 를 지운다. 사전 점검은 EKS rds-toolbox → VPN 경로로 Azure MySQL 을 본다
    step "10. 파일럿 평소 상태로 (AKS · App Gateway 삭제)"
    kz delete pod mysql-toolbox --ignore-not-found >/dev/null 2>&1 || true
    bash "$ROOT/dr/pilot/pilot.sh" down
    bash "$ROOT/dr/check/dr-status.sh" --precheck || true
    "$ROOT/dr/rds/rds-toolbox.sh" down
  else
    "$ROOT/dr/rds/rds-toolbox.sh" down
    bash "$ROOT/dr/check/dr-status.sh" --precheck || true
  fi
  fi
  fi
  log "복귀 정리 완료"
  echo; echo "기록: $LOG"
}

case "${1:-}" in
  status) bash "$ROOT/dr/failover.sh" status ;;
  "") failback ;;
  *) sed -n '2,7p' "$0"; exit 2 ;;
esac
