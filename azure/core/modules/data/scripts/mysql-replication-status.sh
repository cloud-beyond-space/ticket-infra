#!/usr/bin/env bash
# Azure MySQL의 data-in 복제 상태를 본다. 운영자가 직접 실행한다(읽기만 한다)
#   SHOW REPLICA STATUS 요약과 복제에 영향을 주는 서버 값(gtid_mode · GIPK · lower_case_table_names · binlog 보관)을 출력한다
#
# 종료 코드: 0 = IO · SQL 스레드 모두 실행 중, 1 = 실행 오류, 2 = 복제 설정이 없거나 스레드가 멈춤
#
# 입력(환경 변수). 공통 값(RG, SERVER, ADMIN_PASSWORD 또는 KEY_VAULT, HOST)은 mysql-replication-lib.sh 참고
#
# 예
#   RG=<rg> SERVER=<server> KEY_VAULT=<kv> ./mysql-replication-status.sh
set -euo pipefail

# shellcheck source=mysql-replication-lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/mysql-replication-lib.sh"

mysql_init

echo "--- 서버 값"
mysql_run --batch --skip-column-names <<'SQL'
SELECT CONCAT('gtid_mode: ', @@GLOBAL.gtid_mode);
SELECT CONCAT('enforce_gtid_consistency: ', @@GLOBAL.enforce_gtid_consistency);
SELECT CONCAT('sql_generate_invisible_primary_key: ', @@GLOBAL.sql_generate_invisible_primary_key);
SELECT CONCAT('lower_case_table_names: ', @@GLOBAL.lower_case_table_names);
SELECT CONCAT('binlog_expire_logs_seconds: ', @@GLOBAL.binlog_expire_logs_seconds);
SELECT CONCAT('gtid_executed: ', @@GLOBAL.gtid_executed);
SQL

status=$(replica_status)
print_replica_status "$status"

[ -n "$status" ] || exit 2

if grep -q '^Replica_IO_Running: Yes$' <<<"$status" && grep -q '^Replica_SQL_Running: Yes$' <<<"$status"; then
  echo "복제 실행 중"
else
  echo "복제가 멈춰 있다. Last_IO_Error · Last_SQL_Error 를 확인한다" >&2
  exit 2
fi
