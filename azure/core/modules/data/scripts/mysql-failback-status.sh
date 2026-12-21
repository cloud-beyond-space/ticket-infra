#!/usr/bin/env bash
# 복귀(failback, 흐름 10)의 Azure 쪽 상태를 보고, 끝난 뒤에는 정리한다. 운영자가 직접 실행한다
#
# 기본(읽기만 한다)
#   복제 계정이 있는지 · SSL 필수인지, RDS가 지금 binlog를 받아 가고 있는지, gtid_executed · binlog 보관 시간
#   RDS가 "따라잡았는지"는 Azure에서 알 수 없다. AWS 팀이 RDS에서 SHOW REPLICA STATUS 의 Seconds_Behind_Source = 0 과
#   Executed_Gtid_Set 이 여기서 출력한 gtid_executed 를 포함하는지로 확인한다
#
# CLEANUP=1 (복귀가 끝나 RDS가 다시 주 DB가 된 뒤)
#   복제 계정을 지우고 Key Vault의 복제 계정 비밀번호를 지운다(soft delete. 보존 기간 동안 복구할 수 있다)
#   RDS가 아직 붙어 있으면 멈춘다. 그래도 지우려면 FORCE=1
#   그 다음 할 일: Azure MySQL을 다시 RDS의 복제본으로 만든다(mysql-replication-start.sh)
#
# 종료 코드: 0 = 정상, 1 = 실행 오류, 2 = 복제 계정이 없거나 SSL 필수가 아님(CLEANUP 이 아닐 때)
#
# 입력(환경 변수). 공통 값(RG, SERVER, ADMIN_PASSWORD 또는 KEY_VAULT, HOST, YES)은 mysql-replication-lib.sh,
#   REPL_USER · REPL_HOST · REPL_PASSWORD_SECRET 은 mysql-failback-lib.sh 참고
#   CLEANUP  1이면 정리한다. KEY_VAULT 가 필요하다
#   FORCE    1이면 RDS가 붙어 있어도 정리한다
#
# 예
#   RG=<rg> SERVER=<server> KEY_VAULT=<kv> ./mysql-failback-status.sh
#   RG=<rg> SERVER=<server> KEY_VAULT=<kv> CLEANUP=1 ./mysql-failback-status.sh
set -euo pipefail

# shellcheck source=mysql-replication-lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/mysql-replication-lib.sh"
# shellcheck source=mysql-failback-lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/mysql-failback-lib.sh"

failback_init
if [ "${CLEANUP:-}" = "1" ]; then
  require_env KEY_VAULT
fi

mysql_init

ssl_type=$(failback_user_ssl_type)
replicas=$(failback_replicas)

echo "--- 복제 계정"
if [ -z "$ssl_type" ]; then
  echo "$REPL_USER@$REPL_HOST: 없음"
else
  echo "$REPL_USER@$REPL_HOST: 있음 (ssl_type=$ssl_type)"
fi

echo "--- binlog를 받아 가는 복제본(RDS)"
if [ -z "$replicas" ]; then
  echo "없음"
else
  echo "$replicas"
fi

# 이 서버 자신이 복제본이면 복귀 방향이 아니다(대기 상태로 돌아간 뒤이거나 아직 전환 전)
print_replica_status

if [ "${CLEANUP:-}" != "1" ]; then
  failback_print_handoff
  if [ "$ssl_type" != "ANY" ]; then
    echo "복제 계정이 없거나 SSL 필수가 아니다. mysql-failback-prepare.sh 를 실행한다" >&2
    exit 2
  fi
  exit 0
fi

if [ -n "$replicas" ] && [ "${FORCE:-}" != "1" ]; then
  die "RDS가 아직 binlog를 받아 가고 있다. AWS 팀이 RDS의 복제를 끊은 뒤 다시 실행한다(그래도 지우려면 FORCE=1)"
fi

confirm "서버 $SERVER 의 복제 계정 $REPL_USER@$REPL_HOST 과 Key Vault $KEY_VAULT 의 비밀 $REPL_PASSWORD_SECRET 을 지운다."

echo "복제 계정 삭제"
mysql_run <<SQL
DROP USER IF EXISTS '$(sql_escape "$REPL_USER")'@'$(sql_escape "$REPL_HOST")';
SQL

if az keyvault secret show --vault-name "$KEY_VAULT" --name "$REPL_PASSWORD_SECRET" --query id -o tsv >/dev/null 2>&1; then
  echo "Key Vault 비밀 삭제(soft delete): $REPL_PASSWORD_SECRET"
  az keyvault secret delete --vault-name "$KEY_VAULT" --name "$REPL_PASSWORD_SECRET" -o none --only-show-errors
else
  echo "Key Vault 비밀이 없다: $REPL_PASSWORD_SECRET"
fi

echo "정리 끝. 다음: mysql-replication-start.sh 로 Azure MySQL을 다시 RDS의 복제본으로 만든다"
