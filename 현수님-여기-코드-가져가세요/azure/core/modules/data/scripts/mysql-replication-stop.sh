#!/usr/bin/env bash
# Azure MySQL의 data-in 복제를 끊는다(장애 조치: Azure를 주 DB로 올리기 직전). 운영자가 직접 실행한다
#
# 순서
#   1. 현재 복제 상태 출력. RDS가 살아 있으면 Seconds_Behind_Source 가 0 인지 먼저 본다
#      (남은 지연만큼의 변경은 Azure에 없다 = 잃는 데이터)
#   2. CALL mysql.az_replication_stop           : 복제 스레드를 멈춘다
#   3. CALL mysql.az_replication_remove_master  : 원본 정보를 지운다(이후 RDS 변경이 다시 들어오지 않는다)
#   4. Azure의 gtid_executed 출력. 페일백 때 RDS를 어디서부터 따라오게 할지 정하는 기준이라 기록해 둔다
# 앱(AKS backend)은 이 스크립트가 끝난 뒤에 올린다. 복제가 걸린 채로 앱이 쓰면 양쪽 데이터가 갈라진다
# 끝난 뒤 복제 경보(mysql_alert.enabled)는 끈다
#
# 입력(환경 변수). 공통 값(RG, SERVER, ADMIN_PASSWORD 또는 KEY_VAULT, HOST, YES)은 mysql-replication-lib.sh 참고
#   KEEP_SOURCE  1이면 2번까지만 한다(잠시 멈춤. 다시 시작은 CALL mysql.az_replication_start)
#
# 예
#   RG=<rg> SERVER=<server> KEY_VAULT=<kv> ./mysql-replication-stop.sh
set -euo pipefail

# shellcheck source=mysql-replication-lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/mysql-replication-lib.sh"

mysql_init

status=$(replica_status)
print_replica_status "$status"

if [ -z "$status" ]; then
  echo "끊을 복제가 없다"
else
  if [ "${KEEP_SOURCE:-}" = "1" ]; then
    confirm "서버 $SERVER 의 복제를 멈춘다(원본 정보는 남긴다)."
  else
    confirm "서버 $SERVER 의 복제를 끊고 원본 정보를 지운다. 되돌리려면 mysql-replication-start.sh 를 다시 실행해야 한다."
  fi

  echo "복제 중지"
  mysql_run <<<"CALL mysql.az_replication_stop;"

  if [ "${KEEP_SOURCE:-}" != "1" ]; then
    echo "원본 정보 삭제"
    mysql_run <<<"CALL mysql.az_replication_remove_master;"
  fi

  print_replica_status
fi

echo "--- gtid_executed (페일백 기준으로 기록해 둔다)"
mysql_run --batch --skip-column-names <<<"SELECT @@GLOBAL.gtid_executed;"
