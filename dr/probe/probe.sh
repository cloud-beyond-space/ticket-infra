#!/usr/bin/env bash
# heartbeat 기록기(dr-probe) 설치 · 확인 · RPO
#
#   ./dr/probe/probe.sh setup        RDS에 dr_probe 스키마 · 테이블 · 계정을 만들고 EKS에 dr-probe 를 띄운다 (한 번)
#   ./dr/probe/probe.sh status       RDS와 Azure의 마지막 heartbeat, 둘의 차이(= 지금 복제 지연), 파드 상태
#   ./dr/probe/probe.sh rpo <T0>     장애 주입 시각(UTC, 예 2026-12-20T05:00:00Z) 기준 RPO = T0 - Azure 마지막 heartbeat
#   ./dr/probe/probe.sh stop|start   EKS dr-probe 를 0 / 1 로
#   ./dr/probe/probe.sh rotate       비밀번호 새로 만들기(노출됐을 때). 그다음 setup 다시
#
# 계정: RDS 사용자 dr_probe (dr_probe.* 에 INSERT · SELECT · DELETE 만). 비밀번호는 Secrets Manager ticketing/dr/probe
#       Secrets Manager → 표준 입력 → (RDS SQL, 쿠버네티스 Secret). 화면 · 인자 · 파일에 남기지 않는다
# 전제: ./dr/rds/rds-toolbox.sh up (setup · status · rpo), Azure 쪽은 failback-rds.sh az-sql (Key Vault 허용 IP)
#
# 복제 주의: 스키마 · 테이블 DDL 은 Azure로 복제돼야 한다(받을 테이블). 계정 DDL(CREATE USER · GRANT)은
#   먼저 sql_log_bin=0 으로 시도하고, RDS가 막으면 그대로 실행한 뒤 Azure 복제가 멈췄는지 바로 확인한다
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
[ -f "$ROOT/dr/check/dr-check.env" ] && . "$ROOT/dr/check/dr-check.env"
KCTX_AWS=${KCTX_AWS:-dr-aws}; NS=dr-diag; REGION=${AWS_REGION:-ap-northeast-2}
SECRET_ID=${PROBE_SECRET_ID:-ticketing/dr/probe}
TB="$ROOT/dr/rds/rds-toolbox.sh"; FB="$ROOT/dr/rds/failback-rds.sh"
k() { kubectl --context "$KCTX_AWS" -n "$NS" --request-timeout=15s "$@"; }
die() { echo "중단: $*" >&2; exit 1; }
rds() { bash "$TB" sql -N -B; }
az()  { bash "$FB" az-sql; }
mask() { sed -E "s/(IDENTIFIED BY|near) .*/\\1 (가림)/"; }
pw() { aws secretsmanager get-secret-value --region "$REGION" --secret-id "$SECRET_ID" --query SecretString --output text; }

setup() {
  [ -n "${RDS_HOST:-}" ] || die "dr-check.env 의 RDS_HOST 가 비어 있다"
  echo 'SELECT 1' | rds >/dev/null || die "RDS 도구 Pod 가 없다: ./dr/rds/rds-toolbox.sh up"

  echo "== 1. 비밀번호 (Secrets Manager $SECRET_ID)"
  if aws secretsmanager describe-secret --region "$REGION" --secret-id "$SECRET_ID" >/dev/null 2>&1; then echo "있음"
  else
    python3 -c 'import secrets,string;print(secrets.choice(string.ascii_letters)+"".join(secrets.choice(string.ascii_letters+string.digits) for _ in range(31)),end="")' |
      aws secretsmanager create-secret --region "$REGION" --name "$SECRET_ID" --description "DR heartbeat (dr-probe) RDS 계정" \
        --secret-string file:///dev/stdin --query Name --output text || die "비밀 생성 실패"
  fi

  echo "== 2. Azure 복제 필터 (계정 DDL 이 넘어가는지)"
  { echo 'SELECT CONCAT("필터 ", FILTER_NAME, " = ", FILTER_RULE) FROM performance_schema.replication_applier_global_filters;'
    echo 'SELECT CONCAT("적용 스레드 ", SERVICE_STATE) FROM performance_schema.replication_applier_status;'; } | az 2>&1 | head -10 || true

  echo "== 3. 스키마 · 테이블 (Azure로 복제됨)"
  rds <<'SQL' || die "DDL 실패"
CREATE DATABASE IF NOT EXISTS dr_probe;
CREATE TABLE IF NOT EXISTS dr_probe.heartbeat (
  id   BIGINT AUTO_INCREMENT PRIMARY KEY,
  ts   DATETIME(3) NOT NULL,
  site VARCHAR(20) NOT NULL,
  KEY idx_ts (ts)
) ENGINE=InnoDB;
SQL
  echo "OK"

  echo "== 4. 계정 dr_probe"
  local before after nolog=""
  if echo 'SET SESSION sql_log_bin = 0; SELECT 1;' | rds >/dev/null 2>&1; then nolog='SET SESSION sql_log_bin = 0;'; echo "sql_log_bin=0 가능: 계정 DDL 은 Azure로 넘기지 않는다"
  else echo "sql_log_bin=0 불가(RDS 권한): 계정 DDL 이 binlog 에 남는다. 실행 뒤 Azure 복제를 확인한다"; fi
  before=$(echo 'SELECT REPLACE(@@global.gtid_executed, "\n", "")' | rds)
  pw | python3 -c '
import sys
p = sys.stdin.read().strip(); nolog = sys.argv[1]; q = chr(39)
u = q + "dr_probe" + q + "@" + q + "%" + q
sys.stdout.write(nolog + "\n"
  + "CREATE USER IF NOT EXISTS " + u + " IDENTIFIED BY " + q + p + q + " REQUIRE SSL;\n"
  + "ALTER USER " + u + " IDENTIFIED BY " + q + p + q + " REQUIRE SSL;\n"
  + "GRANT INSERT, SELECT, DELETE ON dr_probe.* TO " + u + ";\n")' "$nolog" | rds 2>&1 | mask; [ "${PIPESTATUS[2]}" -eq 0 ] || die "계정 생성 실패"
  after=$(echo 'SELECT REPLACE(@@global.gtid_executed, "\n", "")' | rds)
  echo "RDS GTID: $before → $after"
  if [ -z "$nolog" ]; then
    sleep 5
    echo 'SELECT CONCAT("적용 스레드 ", SERVICE_STATE) FROM performance_schema.replication_applier_status; SELECT CONCAT("오류 ", LAST_ERROR_NUMBER, " ", LEFT(LAST_ERROR_MESSAGE, 120)) FROM performance_schema.replication_applier_status_by_worker WHERE LAST_ERROR_NUMBER <> 0;' | az 2>&1 | mask || true
    echo "적용 스레드가 OFF 거나 오류가 있으면 계정 DDL 이 Azure에서 실패한 것이다. 그 GTID 를 Azure에서 건너뛴다(az_replication_skip_gtid_transaction)"
  fi

  echo "== 5. 쿠버네티스 Secret · 배포 (EKS $NS)"
  k get ns "$NS" >/dev/null 2>&1 || die "네임스페이스 $NS 가 없다: kubectl --context $KCTX_AWS apply -f dr/diag/dr-diag.yaml"
  k delete secret dr-probe --ignore-not-found >/dev/null
  pw | python3 -c '
import sys
p = sys.stdin.read().strip()
sys.stdout.write(f"[client]\nhost={sys.argv[1]}\nport=3306\nuser=dr_probe\npassword=\"{p}\"\nssl-mode=REQUIRED\nconnect-timeout=5\n")' "$RDS_HOST" |
    k create secret generic dr-probe --from-file=my.cnf=/dev/stdin >/dev/null || die "Secret 생성 실패"
  k apply -f "$ROOT/dr/probe/dr-probe.yaml" && k rollout restart deploy/dr-probe >/dev/null && k rollout status deploy/dr-probe --timeout=120s
  sleep 5; status
}

status() {
  echo "== 파드"; k get pods -l app=dr-probe -o wide 2>/dev/null || echo "(EKS 응답 없음)"
  local q='SELECT DATE_FORMAT(MAX(ts), "%Y-%m-%dT%H:%i:%s.%fZ"), COUNT(*) FROM dr_probe.heartbeat WHERE ts > UTC_TIMESTAMP() - INTERVAL 1 MINUTE'
  local r a
  r=$(echo "$q" | rds 2>/dev/null); a=$(echo "$q" | az 2>/dev/null)
  echo "== 마지막 heartbeat (최근 1분 줄 수)"
  echo "RDS   ${r:-조회 실패}"
  echo "Azure ${a:-조회 실패}"
  echo 'SELECT TIMESTAMPDIFF(MICROSECOND, MAX(ts), UTC_TIMESTAMP(3))/1e6 FROM dr_probe.heartbeat' | az 2>/dev/null |
    sed 's/^/Azure 마지막 줄이 지금보다 (초) /' || true
}

rpo() {
  local t0="${1:?T0 (UTC, 예 2026-12-20T05:00:00Z)}"
  t0=${t0%Z}; t0=${t0/T/ }
  echo "SELECT DATE_FORMAT(MAX(ts), '%Y-%m-%dT%H:%i:%s.%fZ'), TIMESTAMPDIFF(MICROSECOND, MAX(ts), '$t0')/1e6 FROM dr_probe.heartbeat WHERE ts <= '$t0' + INTERVAL 10 MINUTE" | az |
    awk -F'\t' '{print "Azure 마지막 heartbeat " $1 "\nRPO = T0 - 마지막 = " $2 " 초 (음수면 T0 뒤에도 기록이 넘어온 것: 장애 주입이 DB 쓰기를 늦게 막음)"}'
}

case "${1:-}" in
  setup) setup ;;
  status) status ;;
  rpo) shift; rpo "$@" ;;
  rotate)   # 비밀번호를 새로 만든다(노출됐을 때). 그다음 setup 을 다시 돌리면 RDS 계정 · Secret 이 새 값으로 맞춰진다
    python3 -c 'import secrets,string;print(secrets.choice(string.ascii_letters)+"".join(secrets.choice(string.ascii_letters+string.digits) for _ in range(31)),end="")' |
      aws secretsmanager put-secret-value --region "$REGION" --secret-id "$SECRET_ID" --secret-string file:///dev/stdin --query VersionId --output text &&
      echo "새 비밀번호로 바꿨다. ./dr/probe/probe.sh setup 을 다시 돌린다" ;;
  stop) k scale deploy/dr-probe --replicas=0 ;;
  start) k scale deploy/dr-probe --replicas=1 ;;
  *) sed -n 2,14p "$0"; exit 1 ;;
esac
