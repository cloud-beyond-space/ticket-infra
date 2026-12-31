#!/usr/bin/env bash
# Azure Database for MySQL이 RDS에서 복제를 받아 갈 준비를 한다 (기술 문서 4번). 저장소 루트에서 실행한다.
#   1. 복제 전용 계정을 만든다 (REPLICATION SLAVE, TLS 필수). 비밀번호는 20-data가 만든 Secrets Manager 값
#   2. binlog 보관 시간을 늘린다. 기본값은 "바로 지움"이라, 그대로 두면 Azure가 받아 가기 전에 로그가 사라진다
#   3. 복제에 영향을 주는 설정값을 보여 준다
#   4. (--dump <파일>) 초기 데이터를 덤프해 로컬 파일로 받는다
# RDS는 VPC 밖에서 접속할 수 없어 클러스터 안의 임시 Pod에서 실행한다. 비밀번호는 화면에 출력하지 않는다
set -euo pipefail
RETENTION_HOURS=72
DUMP_FILE=""
[ "${1:-}" = "--dump" ] && DUMP_FILE=${2:?덤프를 저장할 파일 경로를 넣는다}

tf() { terraform -chdir="aws/$1" output -json "$2"; }
pick() { python -c "import sys,json; d=json.load(sys.stdin); print(d$1)"; }
RDS=$(tf 20-data db | pick "['main']['address']")
MASTER_ARN=$(tf 20-data db | pick "['main']['master_user_secret_arn']")
REPL_SECRET=$(tf 20-data replication | pick "['secret_name']")
REPL_USER=$(tf 20-data replication | pick "['username']")

cleanup() { kubectl delete pod rds-repl -n ticketing --ignore-not-found --now > /dev/null 2>&1; kubectl delete secret rds-repl -n ticketing --ignore-not-found > /dev/null 2>&1; }
trap cleanup EXIT
cleanup

MASTER=$(aws secretsmanager get-secret-value --secret-id "$MASTER_ARN" --query SecretString --output text | pick "['password']")
REPL_PW=$(aws secretsmanager get-secret-value --secret-id "$REPL_SECRET" --query SecretString --output text | pick "['password']")

SQL="CREATE USER IF NOT EXISTS '${REPL_USER}'@'%' IDENTIFIED BY '${REPL_PW}' REQUIRE SSL;
ALTER USER '${REPL_USER}'@'%' IDENTIFIED BY '${REPL_PW}' REQUIRE SSL;
GRANT REPLICATION SLAVE, REPLICATION CLIENT ON *.* TO '${REPL_USER}'@'%';
CALL mysql.rds_set_configuration('binlog retention hours', ${RETENTION_HOURS});
CALL mysql.rds_show_configuration;
SELECT user, host, ssl_type FROM mysql.user WHERE user = '${REPL_USER}';
SELECT @@version AS version, @@lower_case_table_names AS lower_case_table_names, @@gtid_mode AS gtid_mode, @@enforce_gtid_consistency AS enforce_gtid_consistency, @@binlog_format AS binlog_format, @@binlog_row_image AS binlog_row_image, @@character_set_server AS charset, @@collation_server AS collation;
SELECT @@global.gtid_executed AS gtid_executed_now;"

kubectl create secret generic rds-repl -n ticketing --from-literal=master="$MASTER" --from-literal=sql="$SQL" > /dev/null

# 덤프는 한 트랜잭션 안에서 뜬다(--single-transaction): 뜨는 동안 서비스가 멈추지 않고, 한 시점의 데이터가 나온다.
# RDS 관리자 계정은 FLUSH TABLES 권한이 없어 mysqldump가 GTID를 직접 적어 주지 못한다(--set-gtid-purged=OFF).
# 대신 덤프 앞뒤로 gtid_executed 를 읽는다. 두 값이 같으면 그 값이 덤프 시점이다.
# 다르면 덤프 중에 쓰기가 있었던 것이므로 앞의 값을 복제 시작 위치로 쓴다(같은 변경이 한 번 더 적용될 수 있어 다시 뜨는 편이 안전하다)
Q='mysql -h '"$RDS"' -uadmin -p"$MASTER" --ssl-mode=REQUIRED -N -e "SELECT @@global.gtid_executed" 2>/dev/null'
# dr_probe(heartbeat DB)가 있으면 같이 덤프한다. 빠지면 heartbeat 쓰기가 복제될 때 Azure에서 1049 Unknown database 로 복제가 멈춘다(2026-12-22)
DBQ='mysql -h '"$RDS"' -uadmin -p"$MASTER" --ssl-mode=REQUIRED -N -e "SHOW DATABASES LIKE '\''dr_probe'\''" 2>/dev/null'
CMD='mysql -h '"$RDS"' -uadmin -p"$MASTER" --ssl-mode=REQUIRED -t -e "$SQL" 2>/dev/null'
if [ -n "$DUMP_FILE" ]; then
  CMD="$CMD"' && echo "GTID_BEFORE=$('"$Q"')" && { mysqldump -h '"$RDS"' -uadmin -p"$MASTER" --ssl-mode=REQUIRED --single-transaction --set-gtid-purged=OFF --routines --triggers --no-tablespaces --databases ticketing $('"$DBQ"') > /dump/ticketing.sql 2>/dump/err.log || { grep -v "Using a password" /dump/err.log; exit 1; }; } && echo "GTID_AFTER=$('"$Q"')" && echo DUMP_OK && sleep 600'
fi

kubectl run rds-repl -n ticketing --restart=Never --image=mysql:8.4 --overrides='{"spec":{"volumes":[{"name":"dump","emptyDir":{}}],"containers":[{"name":"rds-repl","image":"mysql:8.4","command":["sh","-c",'"$(python -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$CMD")"'],"volumeMounts":[{"name":"dump","mountPath":"/dump"}],"env":[{"name":"MASTER","valueFrom":{"secretKeyRef":{"name":"rds-repl","key":"master"}}},{"name":"SQL","valueFrom":{"secretKeyRef":{"name":"rds-repl","key":"sql"}}}]}]}}' > /dev/null

if [ -n "$DUMP_FILE" ]; then
  for _ in $(seq 1 60); do
    kubectl logs -n ticketing rds-repl 2>/dev/null | grep -q DUMP_OK && break
    [ "$(kubectl get pod rds-repl -n ticketing -o jsonpath='{.status.phase}' 2>/dev/null)" = Failed ] && { kubectl logs -n ticketing rds-repl | tail -5; exit 1; }
    sleep 3
  done
  kubectl logs -n ticketing rds-repl | grep -v DUMP_OK
  # sh -c 로 감싼다. Windows의 Git Bash는 /dump 로 시작하는 인자를 Windows 경로로 바꿔 버린다
  kubectl exec -n ticketing rds-repl -- sh -c 'cat /dump/ticketing.sql' > "$DUMP_FILE"
  echo "dump saved: $DUMP_FILE ($(wc -c < "$DUMP_FILE") bytes)"
else
  kubectl wait -n ticketing --for=jsonpath='{.status.phase}'=Succeeded pod/rds-repl --timeout=180s > /dev/null
  kubectl logs -n ticketing rds-repl
fi
