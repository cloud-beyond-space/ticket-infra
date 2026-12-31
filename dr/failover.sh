#!/usr/bin/env bash
# DR 전환(AWS → Azure) 실행. 판단 스크립트(dr/check)로 근거를 모으고 사람이 DR을 선언한 뒤 실행한다
# 단계마다 확인 질문을 하고 시각을 dr/dr-logs/failover.log 에 남긴다(T2 · T3 · T4 · T5 · T6)
#
#   ./dr/failover.sh            전환 시작 (STRATEGY 는 dr/check/dr-check.env 값, 기본 warm)
#   ./dr/failover.sh status     지금 상태만 본다(바꾸지 않는다)
#   FROM_STEP=7 ./dr/failover.sh  중간에 멈췄을 때 그 단계부터 이어서(앞 단계 건너뜀, EKS 원래 값 기록은 유지)
#                               FROM_STEP=6 이면 승격 질문을 다시 한다
#
# 순서 (전략 공통 + 두 곳만 분기)
#   1 선언 확인(T2) → 2 AWS 쓰기 차단(EKS 앱 0) → 3 스위치 DENY
#   4 [전략별] Azure 준비   warm: 노드 확인(AZ_USER_NODES 를 주면 늘림)   pilot: dr/pilot/pilot.sh up (AKS · App Gateway 재생성)
#                           backup: dr/backup-strategy/backup-strategy.sh up (MySQL 재생성 → pilot.sh up)
#   5 [전략별] 데이터       warm · pilot: 복제 따라잡기 확인 → 복제 중지   backup: 덤프 받기 → Azure MySQL 복원 (RPO 기준 = 덤프 시각)
#   ── 되돌릴 수 없는 지점 ──
#   6 Azure read_only OFF(T4) → 7 Azure backend 증설(T3) → 8 1차 점검(verify-failover.sh)
#   9 Route 53 전환 대기(T5): Azure 헬스 체크(/api/health/writable)가 정상이 되면 자동 전환
#   10 2차 스모크(T6): 서비스 도메인이 Azure에서 응답
#
# 전제
#   - kubectl 컨텍스트 dr-aws · dr-azure, Azure mysql-toolbox Pod
#   - 팀 스크립트는 bash 4.4 이상이 필요하다(BASH44, 기본 /opt/homebrew/bin/bash)
#   - 실제 리전 장애면 EKS API가 응답하지 않을 수 있다. 그때 2번은 건너뛰고(장애 주입이 앱 → RDS를 막고 있다) 복구 뒤 0으로 맞춘다
#
# 입력(환경 변수)
#   AZ_BACKEND_REPLICAS  Azure backend 개수. 기본 2
#   AZ_USER_NODES        웜에서 AKS user 노드 풀을 이 수로 늘린다. 비우면 그대로
#   AZ_RG, AZ_SERVER, AZ_AKS, AZ_NODEPOOL   기본: dev 리소스 이름
#   YES=1                확인 질문을 건너뛴다(되돌릴 수 없는 지점은 YES_PROMOTE=1 이 따로 필요)
#
# 저장소 루트 어디서든 실행한다. macOS 기본 bash(3.2)에서도 동작한다
set -Eeuo pipefail   # -E: 함수 안 오류에도 ERR trap 메시지
trap 'echo "오류: ${BASH_SOURCE[0]##*/} ${LINENO}줄에서 멈췄다 (명령: $BASH_COMMAND)" >&2' ERR

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LOG_DIR="$ROOT/dr/dr-logs"; LOG="$LOG_DIR/failover.log"; STATE="$LOG_DIR/failover-state.env"
[ -f "$ROOT/dr/check/dr-check.env" ] && . "$ROOT/dr/check/dr-check.env"
STRATEGY=${STRATEGY:-warm}
KCTX_AWS=${KCTX_AWS:-dr-aws}; KCTX_AZURE=${KCTX_AZURE:-dr-azure}; NS=${APP_NS:-ticketing}
AZ_RG=${AZ_RG:-OverTheUniverse-TicketService-dev-rg-core}
AZ_SERVER=${AZ_SERVER:-otuticket-dev-uhyw-mysql}
AZ_AKS=${AZ_AKS:-OverTheUniverse-TicketService-dev-aks-main}
AZ_NODEPOOL=${AZ_NODEPOOL:-user}
AZ_BACKEND_REPLICAS=${AZ_BACKEND_REPLICAS:-2}
BASH44=${BASH44:-/opt/homebrew/bin/bash}
SCRIPTS="$ROOT/azure/core/modules/data/scripts"
SERVICE=${SERVICE_DOMAIN:-ticket.nyannyanpunch.cloud}
R53_HC_AZURE=${R53_HC_AZURE:-}

die() { echo "오류: $*" >&2; exit 1; }
now() { date -u +%Y-%m-%dT%H:%M:%SZ; }
kst() { TZ=Asia/Seoul date +%H:%M:%S; }
log() { mkdir -p "$LOG_DIR"; printf '%s\t%s KST\t[%s]\t%s\n' "$(now)" "$(kst)" "$STRATEGY" "$*" | tee -a "$LOG"; }
step() { echo; echo "== $*"; }
# 펜싱(AWS 쓰기 차단)을 못 했을 때: 멈추지 않고 표시만 남긴다. 사용자 차단은 스위치 · Route 53(서울 리전과 무관)이 맡는다
fence_failed() {
  echo "경고: $1. AWS 펜싱을 못 했다. 사용자 차단은 스위치 DENY로 계속한다" >&2
  echo "복귀 전에 AWS 앱이 DR 기간에 RDS에 쓰지 않았는지 확인해야 한다(failback.sh 가 다시 묻는다)" >&2
  mkdir -p "$LOG_DIR"; echo "FENCE_FAILED=$(now)" >> "$STATE"
  log "AWS 펜싱 못 함 ($1), 전환 계속"
}
# shellcheck disable=SC1091
. "$ROOT/dr/approval-lib.sh"   # confirm: 터미널 yes 또는 dr-watch 화면 승인
# ask <단계 이름> <질문> : 단계 이름은 dr-watch 화면이 어느 승인인지 알아보는 데 쓴다
ask() { [ "${YES:-}" = 1 ] && return 0; confirm "$1" 0 "$2 계속할까?" || die "중단했다 (여기까지의 기록: $LOG)"; }
ka() { kubectl --context "$KCTX_AWS" -n "$NS" --request-timeout=10s "$@"; }
kz() { kubectl --context "$KCTX_AZURE" -n "$NS" --request-timeout=20s "$@"; }
azsql() { "$ROOT/dr/rds/failback-rds.sh" az-sql; }
team() { # team <스크립트> : 팀 Azure 스크립트를 dr-azure 컨텍스트로 실행
  ( kubectl config use-context "$KCTX_AZURE" >/dev/null
    cd "$SCRIPTS" && RG="$AZ_RG" SERVER="$AZ_SERVER" KUBE_POD=mysql-toolbox "$BASH44" "./$1" ); }
hc_pct() { # Route 53 헬스 체크 Success 비율
  aws route53 get-health-check-status --health-check-id "$1" --query 'HealthCheckObservations[].StatusReport.Status' --output text 2>/dev/null |
    tr '\t' '\n' | awk 'NF{t++} /^Success/{s++} END{print (t? int(s*100/t) : -1)}'; }
for c in kubectl az aws curl; do command -v "$c" >/dev/null 2>&1 || die "$c 명령이 없다"; done
[ -x "$BASH44" ] || die "bash 4.4 이상이 필요하다(BASH44=$BASH44)"

status() {
  echo "전략: $STRATEGY"
  echo "EKS: $(ka get deploy -o jsonpath='{range .items[*]}{.metadata.name}={.spec.replicas} {end}' 2>/dev/null || echo 응답 없음)"
  echo "AKS: $(kz get deploy -o jsonpath='{range .items[*]}{.metadata.name}={.spec.replicas} {end}' 2>/dev/null || echo 응답 없음)"
  echo "스위치: $(curl -s --max-time 5 "${SWITCH_URL:-x}" | tr -d '[:space:]')"
  echo "Azure read_only: $(az mysql flexible-server parameter show -g "$AZ_RG" -s "$AZ_SERVER" -n read_only --query value -o tsv 2>/dev/null)"
  echo "Azure 복제: $(echo 'SHOW REPLICA STATUS' | azsql 2>/dev/null | head -1 | cut -c1-40 || true)"
  [ -n "$R53_HC_AZURE" ] && echo "Route 53 Azure 헬스: $(hc_pct "$R53_HC_AZURE")%"
  echo "서비스 응답: $(curl -s --max-time 5 "https://$SERVICE/api/version" || echo 실패)"
}

failover() {
  case "$STRATEGY" in warm|pilot|backup) ;; *) die "STRATEGY=$STRATEGY" ;; esac

  FROM_STEP=${FROM_STEP:-1}
  [ "$FROM_STEP" -gt 1 ] && echo "FROM_STEP=$FROM_STEP: 1~$((FROM_STEP-1))단계는 이미 했다고 보고 건너뛴다 (기록 $STATE 유지)"
  if [ "$FROM_STEP" -le 1 ]; then
  step "1. DR 선언 (T2)"
  echo "판단 스크립트(./dr/check/dr-status.sh) 결과를 보고 사람이 DR을 선언했는가?"
  ask declare "DR 선언됨."
  log "T2 DR 선언, 전환 시작"; bash "$ROOT/dr/phase.sh" 2
  fi

  if [ "$FROM_STEP" -le 2 ]; then
  step "2. AWS 쓰기 차단: EKS 앱 0"
  # "이미 0" 은 조회가 성공했고 · 결과가 비어 있지 않고 · 모두 0일 때만. 조회 실패 · 빈 값을 0으로 보지 않는다(2회차: 지난 회차 기록이 남아 펜싱을 건너뜀)
  reps=$(ka get deploy -o jsonpath='{.items[*].spec.replicas}' 2>/dev/null) || reps=""
  if [ -f "$STATE" ] && [ -n "$reps" ] && ! echo "$reps" | tr ' ' '\n' | grep -qv '^0$'; then
    echo "EKS 앱이 이미 0이다. 원래 값 기록($STATE)은 덮어쓰지 않는다"; cat "$STATE"
  elif cur=$(ka get deploy -o jsonpath='{range .items[*]}{.metadata.name}={.spec.replicas}{"\n"}{end}' 2>/dev/null) && [ -n "$cur" ]; then
    { echo "# failover 전 EKS · AKS replicas (복귀 때 되돌린다) $(now)"; echo "$cur" | sed 's/^/EKS_/; s/-/_/g'
      kz get deploy -o jsonpath='{range .items[*]}{.metadata.name}={.spec.replicas}{"\n"}{end}' 2>/dev/null | sed 's/^/AKS_/; s/-/_/g' || true; } > "$STATE"   # 파일럿: AKS 없음
    echo "$cur"
    ask fence "EKS backend · frontend 를 0으로 줄인다."
    # 펜싱은 최선 노력: 리전 전체 장애면 AWS API가 안 되므로 실패해도 전환은 계속한다
    if ka scale deploy --all --replicas=0 >/dev/null 2>&1; then
      kubectl --context "$KCTX_AWS" -n dr-diag --request-timeout=10s scale deploy/dr-probe --replicas=0 >/dev/null 2>&1 && echo "dr-probe(heartbeat) 0"
      # DR 기간 내내 AWS로 잘못 온 사용자(브라우저 연결 재사용 등)에게도 점검 화면. 복귀 7단계(스위치 ALLOW 뒤)에서 끈다
      NO_WAIT=1 bash "$ROOT/dr/maintenance/alb.sh" on || echo "경고: ALB 점검 규칙을 넣지 못했다(복귀 2단계에서 다시 넣는다)" >&2
      log "EKS 앱 0 (원래 값: $(echo $cur)), dr-probe 0"
    else
      fence_failed "EKS scale 실패"
    fi
  else
    fence_failed "EKS API 응답 없음"
  fi
  fi

  if [ "$FROM_STEP" -le 3 ]; then
  step "3. 스위치 DENY (AWS가 살아나도 자동으로 돌아가지 않게)"
  YES=1 "$ROOT/dr/switch.sh" deny
  log "스위치 DENY"
  fi

  if [ "$FROM_STEP" -le 4 ]; then
  step "4. Azure 준비 [$STRATEGY]"
  if [ "$STRATEGY" = pilot ]; then
    # 평소 없는 AKS · App Gateway 를 Terraform 으로 만든다(plan 검사 → apply → kubeconfig → Argo CD → mysql-toolbox). 이 시간이 RTO 에 들어간다
    ask create_azure "AKS · App Gateway 를 만든다 (plan 검사를 통과해야 apply)."
    log "파일럿 재생성 시작"
    YES=1 bash "$ROOT/dr/pilot/pilot.sh" up
    log "파일럿 재생성 끝 (AKS · App Gateway · Argo CD · mysql-toolbox)"
  elif [ "$STRATEGY" = backup ]; then
    # 평소 없는 MySQL 을 먼저 만들고(같은 이름 · 같은 비밀번호), 파일럿과 같은 방법으로 AKS · App Gateway 를 만든다. 이 시간이 RTO 에 들어간다
    ask create_azure "Azure MySQL → AKS · App Gateway 를 만든다 (plan 검사를 통과해야 apply)."
    log "백업 재생성 시작 (MySQL → AKS · App Gateway)"
    YES=1 bash "$ROOT/dr/backup-strategy/backup-strategy.sh" up
    log "백업 재생성 끝 (MySQL · AKS · App Gateway · Argo CD · mysql-toolbox)"
  fi
  echo "AKS 노드: $(kubectl --context "$KCTX_AZURE" get nodes --no-headers 2>/dev/null | awk '$2=="Ready"' | wc -l | tr -d ' ') Ready"
  if [ -n "${AZ_USER_NODES:-}" ]; then
    ask scale_nodes "AKS 노드 풀 $AZ_NODEPOOL 을 $AZ_USER_NODES 개로 늘린다."
    az aks nodepool scale -g "$AZ_RG" --cluster-name "$AZ_AKS" -n "$AZ_NODEPOOL" -c "$AZ_USER_NODES" -o none
    log "AKS 노드 풀 $AZ_NODEPOOL → $AZ_USER_NODES"
  fi
  fi

  if [ "$FROM_STEP" -le 5 ]; then
  if [ "$STRATEGY" = backup ]; then
  step "5. 데이터: 덤프 받기 → Azure MySQL 복원 [backup]"
  YES=1 bash "$ROOT/dr/backup-strategy/backup-strategy.sh" fetch   # 방화벽 잠깐 열기 질문은 건너뛴다(4단계에서 이미 확인. 사람 대기 시간이 RTO 에 섞이지 않게)
  YES=1 bash "$ROOT/dr/backup-strategy/backup-strategy.sh" restore
  log "RPO 기준: 덤프 시각 $(sed -n "s/^DUMP_TIME='\(.*\)'/\1/p" "$LOG_DIR/backup-restore.env" | tail -1) (덤프 $(sed -n "s/^DUMP_NAME='\(.*\)'/\1/p" "$LOG_DIR/backup-restore.env" | tail -1))"
  else
  step "5. 데이터: 복제 따라잡기 확인 → 복제 중지 [$STRATEGY]"
  # RDS가 죽어 있으면 IO 스레드는 Connecting 이다. 받아 둔 것(Retrieved)을 다 적용했는지만 본다
  local n st ret exe sub
  # az-sql 은 mysql -N -B 라 \G 출력에 이름이 없다. performance_schema 표에서 값만 읽는다
  n=$(echo 'SELECT COUNT(*) FROM performance_schema.replication_connection_configuration' | azsql)
  [ "${n:-0}" -ge 1 ] || die "Azure에 복제 설정이 없다(이미 승격됐나?). ./dr/failover.sh status 로 확인"
  st=$(echo 'SELECT CONCAT("IO ", c.SERVICE_STATE, " / SQL ", a.SERVICE_STATE, " / IO 오류 ", IFNULL(NULLIF(c.LAST_ERROR_MESSAGE, ""), "-")) FROM performance_schema.replication_connection_status c, performance_schema.replication_applier_status a' | azsql)
  echo "복제 상태: $st (RDS가 막혀 있으면 IO 오류가 정상이다)"
  echo 'SELECT CONCAT("SQL 오류 ", LAST_ERROR_NUMBER, " ", LEFT(LAST_ERROR_MESSAGE, 150)) FROM performance_schema.replication_applier_status_by_worker WHERE LAST_ERROR_NUMBER <> 0' | azsql || true
  ret=$(echo 'SELECT REPLACE(RECEIVED_TRANSACTION_SET, "\n", "") FROM performance_schema.replication_connection_status' | azsql | tr -d ' \n')
  [ -n "$ret" ] || die "받은 거래 목록(RECEIVED_TRANSACTION_SET)을 읽지 못했다. 직접 확인한다"
  echo "받은 거래: $ret"
  for i in 1 2 3 4 5 6; do
    exe=$(echo 'SELECT REPLACE(@@global.gtid_executed, "\n", "")' | azsql)
    sub=$(printf "SELECT GTID_SUBSET('%s', '%s')" "$ret" "$exe" | azsql)
    [ "$sub" = 1 ] && break; echo "받은 거래 적용 중... ($i/6)"; sleep 10
  done
  [ "$sub" = 1 ] || die "받은 거래를 다 적용하지 못했다. 위 SQL 오류 확인"
  echo "받은 거래 모두 적용됨. Azure gtid_executed: $exe"
  log "RPO 기준: Azure gtid_executed $exe"
  YES=1 team mysql-replication-stop.sh
  log "Azure 복제 중지 · 원본 정보 삭제"
  fi

  fi

  if [ "$FROM_STEP" -le 6 ]; then
  # 승격 질문은 6단계에 붙어 있다. FROM_STEP=6 으로 이어 할 때도 다시 묻는다(failback.sh 의 4단계와 같은 방식)
  step "── 되돌릴 수 없는 지점: Azure를 주 DB로 쓴다 ──"
  echo "여기부터 Azure에 쓰기가 들어가면 AWS로 돌아갈 때 복귀 절차(역방향 복제)가 필요하다"
  [ "${YES_PROMOTE:-}" = 1 ] || confirm promote_azure 1 'Azure 승격(read_only OFF)과 backend 증설을 진행할까?' || die "중단했다. 복제만 끊긴 상태다(되돌리려면 mysql-replication-start.sh)"

  step "6. Azure read_only OFF (T4)"
  az mysql flexible-server parameter set -g "$AZ_RG" -s "$AZ_SERVER" -n read_only --value OFF -o none
  log "T4 Azure 승격 (read_only OFF)"; bash "$ROOT/dr/phase.sh" 4
  bash "$ROOT/dr/monitor/alarms.sh" off   # 승격 뒤 복제 없음이 정상. us-east-1 DR 복제 경보 알림을 끈다(복귀 때 켠다)
  fi

  step "7. Azure backend 증설 (T3)"
  kz scale deploy backend --replicas="$AZ_BACKEND_REPLICAS" >/dev/null
  [ "$(kz get deploy frontend -o jsonpath='{.spec.replicas}')" -ge 1 ] 2>/dev/null || kz scale deploy frontend --replicas=2 >/dev/null
  # kz 의 --request-timeout=20s 는 watch 를 20초에 끊는다(파드가 20초 안에 안 뜨면 실패). rollout status 는 --timeout 만 쓴다
  kubectl --context "$KCTX_AZURE" -n "$NS" rollout status deploy/backend --timeout=300s
  log "T3 Azure backend $AZ_BACKEND_REPLICAS Ready"; bash "$ROOT/dr/phase.sh" 3

  # App Gateway 가 backend 를 받기까지 기다린다. 웜은 바로 되고, 파일럿은 AGIC 가 새 App Gateway 에 규칙 · 풀을 채우는 데
  # 몇 분 걸린다(리허설: 첫 반영 약 4분). 기다리지 않으면 1차 점검의 예매 흐름이 502 로 실패한다
  # IP 를 적어 두지 않는다. App Gateway 를 다시 만들면 바뀌고, 틀린 IP 면 여기서 AGW_WAIT 만큼 헛되이 기다린다
  # 순서: AZ_APPGW_IP(직접 지정) → dr-check.env 의 AZURE_RESOLVE(배포 때 자동으로 채움) → Azure 조회
  agw_ip=${AZ_APPGW_IP:-}
  [ -n "$agw_ip" ] || agw_ip=$(sed -nE 's/^[^:]+:443:([0-9]+(\.[0-9]+){3})$/\1/p' <<<"${AZURE_RESOLVE:-}")
  [ -n "$agw_ip" ] || agw_ip=$(az network public-ip show -g "$AZ_RG" -n "${AZ_APPGW_PIP:-OverTheUniverse-TicketService-dev-pip-appgw}" --query ipAddress -o tsv 2>/dev/null | tr -d '\r') || agw_ip=""
  [ -n "$agw_ip" ] || { agw_ok=0; echo "경고: App Gateway IP 를 알 수 없어 입구 확인을 건너뛴다. 1차 점검에서 확인한다" >&2; }
  end=$(( $(date +%s) + ${AGW_WAIT:-600} ))
  until [ "${agw_ok:-1}" = 0 ] || [ "$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 --resolve "$SERVICE:443:$agw_ip" "https://$SERVICE/api/health/writable" || true)" = 200 ]; do
    [ "$(date +%s)" -lt "$end" ] || { agw_ok=0; echo "경고: ${AGW_WAIT:-600}초 안에 App Gateway → backend 200 이 안 됐다. 1차 점검에서 확인한다" >&2; break; }
    # 새로 만든 AGIC 역할 할당이 퍼지기 전에 App Gateway 를 쓰려다 403 이 나면 AGIC 는 다시 시도하지 않고 멈춘다(백업 2회차).
    # 403 이 보이면 한 번만 AGIC 를 다시 띄운다
    if [ -z "${agic_restarted:-}" ] && kubectl --context "$KCTX_AZURE" -n kube-system logs deploy/ingress-appgw-deployment --tail=50 2>/dev/null | grep -q 'AuthorizationFailed'; then
      echo "AGIC 로그에 403 AuthorizationFailed → AGIC 다시 띄움"
      kubectl --context "$KCTX_AZURE" -n kube-system rollout restart deploy/ingress-appgw-deployment >/dev/null && agic_restarted=1
      log "AGIC 403 → rollout restart"
    fi
    echo "App Gateway → backend 대기 중 (AGIC 반영)..."; sleep 10
  done
  if [ "${agw_ok:-1}" = 1 ]; then log "App Gateway → backend 200 (Azure 입구 준비)"; else log "App Gateway → backend 200 안 됨 (${AGW_WAIT:-600}초 초과)"; fi

  step "8. 1차 점검 (App Gateway 직접, verify-failover.sh)"
  if bash "$ROOT/dr/verify/verify-failover.sh"; then :; fi
  ask smoke1 "1차 점검 결과를 확인했다. FAIL 이 있으면 여기서 멈추고 조치한다. Route 53 전환을 기다린다."
  log "1차 점검 완료"

  step "9. Route 53 전환 대기 (T5)"
  [ -n "$R53_HC_AZURE" ] || die "R53_HC_AZURE 가 비어 있다 (dr-check.env)"
  for i in $(seq 1 20); do
    p=$(hc_pct "$R53_HC_AZURE"); echo "Azure 헬스 체크 Success ${p}% ($i/20)"
    [ "${p:-0}" -gt 50 ] && break; sleep 15
  done
  [ "${p:-0}" -gt 50 ] || die "5분 안에 Azure 헬스 체크가 정상이 되지 않았다 (https://$SERVICE/api/health/writable 을 App Gateway로 확인)"
  log "T5 Route 53 Azure 정상 판정 (Success ${p}%)"; bash "$ROOT/dr/phase.sh" 5
  echo "공개 DNS: $(dig +short "$SERVICE" @8.8.8.8 2>/dev/null | tr '\n' ' ')"

  step "10. 2차 스모크 (T6)"
  for i in $(seq 1 12); do
    v=$(curl -s --max-time 5 "https://$SERVICE/api/version" || true)
    echo "$v" | grep -qi azure && break; echo "아직 AWS 또는 캐시 응답: ${v:-없음} ($i/12)"; sleep 10
  done
  w=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "https://$SERVICE/api/health/writable" || true)
  echo "서비스 응답: $v, writable $w"
  echo "$v" | grep -qi azure && [ "$w" = 200 ] && { log "T6 서비스 복구 (Azure 응답, writable 200)"; bash "$ROOT/dr/phase.sh" 6; } || log "2차 스모크 미통과: $v / $w (DNS 캐시 TTL 60초. 다시 확인)"
  echo; echo "기록: $LOG"
}

case "${1:-}" in
  status) status ;;
  "") failover ;;
  *) sed -n '2,8p' "$0"; exit 2 ;;
esac
