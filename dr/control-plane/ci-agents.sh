#!/usr/bin/env bash
# DR 감시 파드 자동 설치: dr-probe(EKS) · dr-monitor(AKS). dr.control-plane.deploy 워크플로가 부른다
#   설치 방법은 probe.sh · monitor.sh 그대로다. 여기서는 "지금 설치해도 되는가"만 확인하고 부른다
#
#   ci-agents.sh probe      RDS 에 dr_probe DB · 계정을 만들고 EKS 에 dr-probe 를 띄운다
#   ci-agents.sh monitor    Azure MySQL 에 dr_monitor 계정을 만들고 AKS 에 dr-monitor 를 띄운다
#   ci-agents.sh ro-guard   monitor 가 Azure read_only 를 풀어 둔 채 끊겼으면 다시 ON 으로 (워크플로가 always() 로 부른다)
#
# 아래가 모두 맞을 때만 설치한다. 하나라도 아니면 경고만 남기고 건너뛴다(종료 코드 0). 설치하다 실패하면 1
#   - 아직 설치돼 있지 않다(Deployment 없음). 있으면 손대지 않는다. DR 중에는 0 으로 줄어 있는 것이 정상이다
#   - 스위치가 ALLOW 다 = 사용자가 AWS 에 있다. DR 중에 RDS 에 쓰면 두 DB 가 어긋나 복귀가 어려워진다
#   - RDS → Azure 복제의 IO · SQL 이 모두 돌고, Azure read_only 가 ON 이다
#
# 저장소가 공개라 Actions 로그도 공개다. 하위 스크립트 출력은 파일로 받고, 주소 · IP · 계정 번호를 가린 끝부분만 보여 준다
# 입력(환경 변수): SWITCH_URL, AZ_RG, AZ_SERVER, AWS_REGION. kubectl 컨텍스트 dr-aws · dr-azure, az · aws 로그인
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
export AZ_RG=${AZ_RG:-OverTheUniverse-TicketService-dev-rg-core} AZ_SERVER=${AZ_SERVER:-otuticket-dev-uhyw-mysql}
export AWS_REGION=${AWS_REGION:-ap-northeast-2} KCTX_AWS=${KCTX_AWS:-dr-aws} KCTX_AZURE=${KCTX_AZURE:-dr-azure}
RDS_ID=${RDS_ID:-overtheuniverse-ticketservice-db-main}
TMP=${RUNNER_TEMP:-/tmp}; OUT="$TMP/ci-agents.out"; RO_MARK="$TMP/dr-ro-opened"
TOOLBOX="$ROOT/azure/core/modules/data/scripts/mysql-toolbox.yaml"
WAIT=${CI_AGENTS_WAIT:-10}   # 확인을 되풀이하는 간격(초)
made_az="" made_rds=""

skip() { echo "::warning::$1 설치를 건너뜀: $2"; exit 0; }
fail() { echo "::error::$*"; exit 1; }
hide() { sed -E 's/[a-zA-Z0-9.-]+\.(amazonaws\.com|azure\.com|windows\.net)/(주소)/g; s/\b([0-9]{1,3}\.){3}[0-9]{1,3}\b/(IP)/g; s/\b[0-9]{12}\b/(계정)/g'; }
tail_out() { tail -"${1:-15}" "$OUT" 2>/dev/null | hide; }
azsql() { bash "$ROOT/dr/rds/failback-rds.sh" az-sql 2>/dev/null; }
ro_now() { az mysql flexible-server parameter show -g "$AZ_RG" -s "$AZ_SERVER" -n read_only --query value -o tsv 2>/dev/null | tr -d '\r'; }
switch_now() { curl -fsS --max-time 10 "${SWITCH_URL:-}" 2>/dev/null | tr -d '[:space:]'; }

# 0 = 있음, 1 = 없음, 2 = 조회 실패(모름). 모르면 없다고 보지 않는다
exists() { local o; o=$(kubectl --context "$1" -n "$2" --request-timeout=20s get "$3" --ignore-not-found -o name 2>/dev/null) || return 2; [ -n "$o" ]; }

repl_ok() {
  local s; s=$(printf '%s\n' "SELECT CONCAT('io=', SERVICE_STATE) FROM performance_schema.replication_connection_status;" \
    "SELECT CONCAT('sql=', SERVICE_STATE) FROM performance_schema.replication_applier_status;" | azsql) || return 1
  grep -qx 'io=ON' <<<"$s" && grep -qx 'sql=ON' <<<"$s"
}
heartbeat_age() { echo 'SELECT TIMESTAMPDIFF(SECOND, MAX(ts), UTC_TIMESTAMP()) FROM dr_probe.heartbeat' | azsql | head -1; }
metric() {
  aws cloudwatch get-metric-statistics --region us-east-1 --namespace DR/Test --metric-name "$1" \
    --start-time "$(date -u -d '-5 min' +%FT%TZ)" --end-time "$(date -u +%FT%TZ)" --period 60 --statistics Maximum \
    --query 'sort_by(Datapoints,&Timestamp)[-1].Maximum' --output text 2>/dev/null | tr -d '\r'
}
has_metric() { local v; v=$(metric "$1"); [ -n "$v" ] && [ "$v" != None ]; }

# 우리가 띄운 도구 Pod 만 지운다(사람이 쓰고 있던 것은 남긴다)
cleanup() {
  [ -z "$made_rds" ] || bash "$ROOT/dr/rds/rds-toolbox.sh" down >/dev/null 2>&1
  [ -z "$made_az" ] || kubectl --context "$KCTX_AZURE" -n ticketing delete pod mysql-toolbox --ignore-not-found --now >/dev/null 2>&1
  rm -f "$OUT"
}

# 비밀이 삭제 예약 상태면 이름은 보이지만 값을 못 읽는다. 그대로 가면 빈 비밀번호로 계정이 만들어진다
secret_ok() {
  aws secretsmanager describe-secret --region "$AWS_REGION" --secret-id "$1" >/dev/null 2>"$OUT" || { grep -q ResourceNotFoundException "$OUT"; return; }
  [ -n "$(aws secretsmanager get-secret-value --region "$AWS_REGION" --secret-id "$1" --query SecretString --output text 2>/dev/null)" ]
}

# 설치해도 되는지. $1 = 이름, $2 = 비밀 이름
preflight() {
  local sw; sw=$(switch_now)
  [ "$sw" = ALLOW ] || skip "$1" "스위치가 ALLOW 가 아니다(${sw:-읽지 못함}). DR 중이거나 확인할 수 없다"
  trap cleanup EXIT
  exists "$KCTX_AZURE" ticketing pod/mysql-toolbox
  case $? in
    1) kubectl --context "$KCTX_AZURE" apply -f "$TOOLBOX" >/dev/null 2>&1 || skip "$1" "AKS 에 mysql-toolbox 를 띄우지 못했다"; made_az=1 ;;
    2) skip "$1" "AKS 를 조회하지 못했다" ;;
  esac
  kubectl --context "$KCTX_AZURE" -n ticketing wait --for=condition=Ready pod/mysql-toolbox --timeout=180s >/dev/null 2>&1 \
    || skip "$1" "mysql-toolbox 가 준비되지 않았다(앱 배포가 끝났는지 확인)"
  repl_ok || skip "$1" "RDS → Azure 복제가 돌고 있지 않다. 복제를 건 뒤 이 워크플로를 다시 실행한다"
  [ "$(ro_now)" = ON ] || skip "$1" "Azure read_only 가 ON 이 아니다"
  secret_ok "$2" || skip "$1" "Secrets Manager $2 를 읽지 못했다(CI 역할 권한은 aws/05-dr-ci, 또는 비밀이 삭제 예약 상태)"
}

probe() {
  exists "$KCTX_AWS" dr-diag deploy/dr-probe
  case $? in
    0) echo "dr-probe: 이미 있다. 그대로 둔다"; return 0 ;;
    2) skip dr-probe "EKS 를 조회하지 못했다" ;;
  esac
  preflight dr-probe ticketing/dr/probe
  RDS_HOST=$(aws rds describe-db-instances --region "$AWS_REGION" --db-instance-identifier "$RDS_ID" --query 'DBInstances[0].Endpoint.Address' --output text 2>/dev/null)
  { [ -n "$RDS_HOST" ] && [ "$RDS_HOST" != None ]; } || skip dr-probe "RDS 주소를 읽지 못했다(CI 역할 권한 aws/05-dr-ci)"
  export RDS_HOST

  exists "$KCTX_AWS" ticketing pod/rds-toolbox
  case $? in 1) made_rds=1 ;; 2) skip dr-probe "EKS 를 조회하지 못했다" ;; esac
  bash "$ROOT/dr/rds/rds-toolbox.sh" up >"$OUT" 2>&1 || { tail_out; fail "rds-toolbox 를 띄우지 못했다"; }
  echo "dr-probe 설치 시작"
  bash "$ROOT/dr/probe/probe.sh" setup >"$OUT" 2>&1; local rc=$?
  tail_out 25
  repl_ok || fail "dr-probe 설치 뒤 RDS → Azure 복제가 멈췄다. 다른 작업을 하지 말고 mysql-replication-status.sh 로 오류를 확인한다"
  local age i
  for i in 1 2 3 4 5 6; do
    age=$(heartbeat_age)
    [[ "$age" =~ ^[0-9]+$ ]] && [ "$age" -le 60 ] && { echo "dr-probe 설치 완료: Azure 마지막 heartbeat ${age}초 전"; return 0; }
    sleep "$WAIT"
  done
  fail "dr-probe 설치가 끝나지 않았다(종료 코드 $rc, Azure 마지막 heartbeat ${age:-없음})"
}

monitor() {
  exists "$KCTX_AZURE" dr-diag deploy/dr-monitor
  case $? in
    0) if has_metric MonitorHeartbeat; then echo "dr-monitor: 이미 있다. us-east-1 지표도 올라오고 있다"; use_us_east
       else echo "::warning::dr-monitor 는 있는데 us-east-1 에 최근 지표가 없다(MONITOR_TARGET=aks monitor.sh status 로 확인)"; fi
       return 0 ;;
    2) skip dr-monitor "AKS 를 조회하지 못했다" ;;
  esac
  preflight dr-monitor ticketing/dr/monitor
  echo "dr-monitor 설치 시작 (계정을 만드는 몇 초 동안만 Azure read_only OFF)"
  : > "$RO_MARK"
  MONITOR_TARGET=aks RO_TOGGLE=1 bash "$ROOT/dr/monitor/monitor.sh" setup >"$OUT" 2>&1; local rc=$?
  ro_guard || fail "Azure read_only 를 ON 으로 되돌리지 못했다. 바로 직접 켠다"
  tail_out 25
  [ "$rc" -eq 0 ] || fail "dr-monitor 설치 실패(종료 코드 $rc)"
  repl_ok || fail "dr-monitor 설치 뒤 RDS → Azure 복제가 멈췄다. mysql-replication-status.sh 로 확인한다"
  local i
  for i in $(seq 1 12); do
    has_metric ReplicaRunning && { echo "dr-monitor 설치 완료: us-east-1 DR/Test 에 지표가 올라온다"; use_us_east; return 0; }
    sleep "$WAIT"
  done
  fail "dr-monitor 는 떴지만 us-east-1 에 ReplicaRunning 이 없다(파드 로그 · dr-monitor-aks 역할 확인)"
}
# 지표가 실제로 올라올 때만 DR 스크립트가 읽는 리전을 us-east-1 로 바꾼다(다음 단계 Configure VM 이 본다)
use_us_east() { [ -z "${GITHUB_ENV:-}" ] || echo "DR_METRIC_REGION=us-east-1" >> "$GITHUB_ENV"; }

# 표시 파일이 있을 때만 = 이번 실행이 풀었을 때만 되돌린다. DR 중의 read_only OFF 는 정상이라 건드리지 않는다
ro_guard() {
  [ -f "$RO_MARK" ] || return 0
  local i
  for i in 1 2 3 4 5; do
    [ "$(ro_now)" = ON ] && { rm -f "$RO_MARK"; echo "Azure read_only ON 확인"; return 0; }
    az mysql flexible-server parameter set -g "$AZ_RG" -s "$AZ_SERVER" -n read_only --value ON -o none 2>/dev/null
    sleep "$WAIT"
  done
  return 1
}

case "${1:-}" in
  probe) probe ;;
  monitor) monitor ;;
  ro-guard) ro_guard || fail "Azure read_only 가 ON 이 아니다. 바로 직접 켠다" ;;
  *) sed -n 2,8p "$0"; exit 2 ;;
esac
