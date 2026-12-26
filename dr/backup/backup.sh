#!/usr/bin/env bash
# 평소 백업(RDS 덤프 → Azure Blob) 설치 · 확인
#
#   ./dr/backup/backup.sh setup     RDS 덤프 계정 · Secret · ConfigMap 을 만들고 CronJob 을 적용한 뒤 한 번 돌린다
#   ./dr/backup/backup.sh run       지금 한 번 덤프한다 (CronJob 에서 Job 을 만들어 끝까지 기다린다)
#   ./dr/backup/backup.sh status    CronJob 마지막 실행, Blob 의 최근 덤프와 나이
#   ./dr/backup/backup.sh secret    접속 Secret 만 다시 만든다(DB 계정은 그대로)
#
# 전제
#   - azure/dr-backup apply (스토리지 · 관리 ID · EKS 페더레이션)
#   - ./dr/rds/rds-toolbox.sh up (setup 때만: 덤프 계정 생성)
# 계정: RDS 사용자 dr_dump (덤프할 DB 에 SELECT · SHOW VIEW · TRIGGER 만). 비밀번호는 Secrets Manager ticketing/dr/dump
#       덤프에 GTID 는 넣지 않는다: RDS는 FLUSH TABLES WITH READ LOCK 을 막아 --set-gtid-purged=ON 이 안 된다(2026-12-19 확인)
#       그래서 백업 전략 복귀는 빠른 길(역방향 복제만)이 아니라 느린 길(Azure 덤프로 RDS 다시 채우기)로 간다
#       계정 DDL 은 sql_log_bin=0 으로 만들어 Azure로 넘기지 않는다
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
[ -f "$ROOT/dr/check/dr-check.env" ] && . "$ROOT/dr/check/dr-check.env"
KCTX_AWS=${KCTX_AWS:-dr-aws}; NS=dr-backup; REGION=${AWS_REGION:-ap-northeast-2}
SECRET_ID=${DUMP_SECRET_ID:-ticketing/dr/dump}; DB_NAME=${DUMP_DB:-ticketing}
TB="$ROOT/dr/rds/rds-toolbox.sh"
k() { kubectl --context "$KCTX_AWS" -n "$NS" --request-timeout=20s "$@"; }
die() { echo "중단: $*" >&2; exit 1; }
rds() { bash "$TB" sql -N -B; }
mask() { sed -E "s/(IDENTIFIED BY|near) .*/\\1 (가림)/"; }
pw() { aws secretsmanager get-secret-value --region "$REGION" --secret-id "$SECRET_ID" --query SecretString --output text; }
tf() { (cd "$ROOT/azure/dr-backup" && terraform output -json 2>/dev/null); }

setup() {
  [ -n "${RDS_HOST:-}" ] || die "dr-check.env 의 RDS_HOST 가 비어 있다"
  out=$(tf); [ -n "$out" ] || die "azure/dr-backup output 이 없다 (terraform init · apply 먼저)"
  echo 'SELECT 1' | rds >/dev/null || die "RDS 도구 Pod 가 없다: ./dr/rds/rds-toolbox.sh up"

  echo "== 1. 비밀번호 (Secrets Manager $SECRET_ID)"
  if aws secretsmanager describe-secret --region "$REGION" --secret-id "$SECRET_ID" >/dev/null 2>&1; then echo "있음"
  else
    python3 -c 'import secrets,string;print(secrets.choice(string.ascii_letters)+"".join(secrets.choice(string.ascii_letters+string.digits) for _ in range(31)),end="")' |
      aws secretsmanager create-secret --region "$REGION" --name "$SECRET_ID" --description "DR 평소 백업(rds-dump) RDS 계정" \
        --secret-string file:///dev/stdin --query Name --output text || die "비밀 생성 실패"
  fi

  echo "== 2. RDS 계정 dr_dump ($DB_NAME 읽기만, binlog 에 남기지 않음)"
  echo 'SET SESSION sql_log_bin = 0; SELECT 1;' | rds >/dev/null 2>&1 || die "RDS에서 sql_log_bin=0 이 안 된다"
  pw | python3 -c '
import sys
p = sys.stdin.read().strip(); db = sys.argv[1]; q = chr(39); b = chr(96)
u = q + "dr_dump" + q + "@" + q + "%" + q
sys.stdout.write("SET SESSION sql_log_bin = 0;\n"
  + "CREATE USER IF NOT EXISTS " + u + " IDENTIFIED BY " + q + p + q + " REQUIRE SSL;\n"
  + "ALTER USER " + u + " IDENTIFIED BY " + q + p + q + " REQUIRE SSL;\n"
  + "GRANT SELECT, SHOW VIEW, TRIGGER ON " + b + db + b + ".* TO " + u + ";\n"
  + "REVOKE IF EXISTS RELOAD ON *.* FROM " + u + ";\n")' "$DB_NAME" | rds 2>&1 | mask
  [ "${PIPESTATUS[2]}" -eq 0 ] || die "계정 생성 실패"
  echo "OK"

  echo "== 3. 쿠버네티스 (EKS $NS)"
  kubectl --context "$KCTX_AWS" apply -f "$ROOT/dr/backup/rds-dump.yaml" >/dev/null || die "적용 실패"
  make_secret
  echo "$out" | python3 -c '
import json, sys
o = json.load(sys.stdin)
print("CLIENT_ID=" + o["dump_identity"]["value"]["client_id"])
print("TENANT_ID=" + o["dump_identity"]["value"]["tenant_id"])
print("BLOB_ENDPOINT=" + o["blob_endpoint"]["value"])
print("CONTAINER=" + o["container"]["value"])
print("DB_NAME=" + sys.argv[1])' "$DB_NAME" > /tmp/dr-backup.env
  k create configmap dr-backup --from-env-file=/tmp/dr-backup.env --dry-run=client -o yaml | k apply -f - >/dev/null
  rm -f /tmp/dr-backup.env
  k get cronjob rds-dump

  echo "== 4. 한 번 돌려 보기"
  run
}

# 접속 파일(my.cnf). mysqldump 는 [client] 의 모르는 옵션(connect-timeout)에서 멈추므로 [mysqldump] · [mysql] 에 같은 값만 쓴다
make_secret() {
  [ -n "${RDS_HOST:-}" ] || die "dr-check.env 의 RDS_HOST 가 비어 있다"
  k delete secret dr-backup --ignore-not-found >/dev/null
  pw | python3 -c '
import sys
p = sys.stdin.read().strip(); h = sys.argv[1]
b = f"host={h}\nport=3306\nuser=dr_dump\npassword=\"{p}\"\nssl-mode=REQUIRED\n"
sys.stdout.write("[mysqldump]\n" + b + "[mysql]\n" + b)' "$RDS_HOST" |
    k create secret generic dr-backup --from-file=my.cnf=/dev/stdin >/dev/null || die "Secret 생성 실패"
  echo "Secret dr-backup 다시 만듦"
}

run() {
  local j="rds-dump-manual-$(date +%H%M%S)" end=$(( $(date +%s) + 600 )) ok="" bad=""
  k create job "$j" --from=cronjob/rds-dump >/dev/null || die "Job 생성 실패"
  echo "Job $j 실행 중 (보통 1분 안, 최대 10분)"
  while [ "$(date +%s)" -lt "$end" ]; do
    ok=$(k get job "$j" -o jsonpath='{.status.succeeded}' 2>/dev/null)
    bad=$(k get pods -l job-name="$j" -o jsonpath='{.items[*].status.initContainerStatuses[*].state.terminated.exitCode} {.items[*].status.containerStatuses[*].state.terminated.exitCode}' 2>/dev/null | tr ' ' '\n' | grep -v '^0$' | grep -c .)
    [ "${ok:-0}" -ge 1 ] && break
    [ "${bad:-0}" -ge 1 ] && break
    sleep 5
  done
  [ "${ok:-0}" -ge 1 ] && echo "완료" || echo "실패 (재시도 파드가 더 돌 수 있다. 아래 로그 확인)"
  echo "-- dump";   k logs "job/$j" -c dump 2>&1 | tail -5
  echo "-- upload"; k logs "job/$j" -c upload 2>&1 | tail -5
}

status() {
  echo "== CronJob"
  k get cronjob rds-dump -o jsonpath='{"마지막 예약 "}{.status.lastScheduleTime}{"\n마지막 성공 "}{.status.lastSuccessfulTime}{"\n"}' 2>/dev/null || echo "(없음)"
  k get jobs --sort-by=.metadata.creationTimestamp 2>/dev/null | tail -4
  out=$(tf); [ -n "$out" ] || { echo "azure/dr-backup output 없음"; return; }
  acct=$(echo "$out" | python3 -c 'import json,sys;print(json.load(sys.stdin)["account_name"]["value"])')
  echo "== Blob 최근 덤프 ($acct)"
  az storage blob list --auth-mode login --account-name "$acct" -c rds-dumps --prefix 15m/ \
    --query "sort_by([], &properties.creationTime)[-5:].[name, properties.contentLength, properties.creationTime]" -o tsv 2>/dev/null |
    python3 -c '
import sys
from datetime import datetime, timezone
rows = [l.split("\t") for l in sys.stdin.read().splitlines() if l]
for n, size, t in rows:
    print(f"{n}\t{int(size)/1024:.0f} KB\t{t}")
if rows:
    last = datetime.fromisoformat(rows[-1][2].replace("Z", "+00:00"))
    print(f"마지막 덤프 나이: {(datetime.now(timezone.utc) - last).total_seconds() / 60:.0f}분")
else:
    print("Blob 목록을 못 읽었다(운영자 IP는 스토리지 방화벽에서 막혀 있다. 아래 Job 로그로 확인)")'
  echo "== 최근 Job 업로드 로그"
  j=$(k get jobs --sort-by=.metadata.creationTimestamp -o name 2>/dev/null | tail -1)
  [ -n "$j" ] && k logs "$j" -c upload 2>&1 | tail -3 || echo "(Job 없음)"
}

case "${1:-}" in
  setup) setup ;;
  run) run ;;
  status) status ;;
  secret) make_secret ;;
  *) sed -n 2,13p "$0"; exit 1 ;;
esac
