#!/usr/bin/env bash
# 복귀(failback, 흐름 10) 준비: Azure MySQL(지금의 주 DB)에 RDS가 붙을 복제 계정을 만들고 AWS 팀에 넘길 값을 출력한다
# 운영자가 직접 실행한다. 여러 번 실행해도 된다(계정이 있으면 비밀번호만 Key Vault 값으로 다시 맞춘다)
#
# 전제
#   Azure MySQL이 승격된 상태다(복제 해제 = mysql-replication-stop.sh 또는 장애 전환 함수). 아직 복제본이면 멈춘다
#   binlog_expire_logs_seconds 가 0 보다 크다(terraform: data_mysql.binlog_expire_logs_seconds). 0 이면 RDS가 붙기 전에 binlog가 지워진다
#
# 하는 일
#   1. 복제 계정 비밀번호를 Key Vault에서 읽는다. 없으면 새로 만들어 Key Vault에 넣는다(화면 · 파일에 남기지 않는다)
#      비밀 이름은 azure-- 로 시작한다 = Azure 전용
#   2. CREATE USER … REQUIRE SSL, GRANT REPLICATION SLAVE, REPLICATION CLIENT
#      REQUIRE SSL 은 계정을 만들 때 정한다. 이미 있는 계정이 SSL 필수가 아니면 멈춘다(지우고 다시 만든다)
#   3. AWS 팀에 넘길 값 출력: 서버 주소 · 포트 · 계정 · server_uuid · gtid_executed · binlog 보관 시간
#      비밀번호는 출력하지 않는다. Key Vault 비밀 이름만 알려 준다(전달은 팀이 정한 안전한 경로로 한다)
#
# 입력(환경 변수). 공통 값(RG, SERVER, ADMIN_PASSWORD 또는 KEY_VAULT, HOST, YES)은 mysql-replication-lib.sh 참고
#   KEY_VAULT             복제 계정 비밀번호를 둘 Key Vault                          (필수)
#   REPL_USER             복제 계정 이름. 기본 failback_repl
#   REPL_HOST             접속을 허용할 주소. 기본 10.0.0.0/255.255.0.0 (AWS VPC 10.0.0.0/16. RDS가 VPN으로 들어온다)
#   REPL_PASSWORD_SECRET  Key Vault 비밀 이름. 기본 azure--mysql-failback-repl-password
#
# 예
#   RG=<rg> SERVER=<server> KEY_VAULT=<kv> ./mysql-failback-prepare.sh
set -euo pipefail

# shellcheck source=mysql-replication-lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/mysql-replication-lib.sh"
# shellcheck source=mysql-failback-lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/mysql-failback-lib.sh"

require_env RG SERVER KEY_VAULT
require_cmd az openssl
# KUBE_POD 로 실행하면 mysql 은 Pod 안의 것을 쓴다. 이 PC에 mysql 이 없어도 된다
[ -n "${KUBE_POD:-}" ] || require_cmd mysql
failback_init

mysql_init

status=$(replica_status)
if [ -n "$status" ]; then
  print_replica_status "$status"
  die "이 서버는 아직 복제본이다. 먼저 복제를 끊는다(mysql-replication-stop.sh). 복제본에 계정을 만들면 GTID가 어긋난다"
fi

retention=$(mysql_run --batch --skip-column-names <<<"SELECT @@GLOBAL.binlog_expire_logs_seconds;")
if [ "$retention" = "0" ]; then
  echo "경고: binlog_expire_logs_seconds = 0 이다. RDS가 붙기 전에 binlog가 지워진다" >&2
  echo "      data_mysql.binlog_expire_logs_seconds 를 올려 apply 한 뒤 덤프를 뜬다" >&2
fi

# 비밀번호 파일(600). Key Vault에 올릴 때 --value 로 넘기면 ps 출력에 남으므로 파일로 넘긴다
umask 077
secret_file=$(mktemp)
failback_cleanup() {
  rm -f "$secret_file"
  cleanup
}
trap failback_cleanup EXIT

if az keyvault secret show --vault-name "$KEY_VAULT" --name "$REPL_PASSWORD_SECRET" --query id -o tsv >/dev/null 2>&1; then
  echo "복제 계정 비밀번호: Key Vault $KEY_VAULT 의 $REPL_PASSWORD_SECRET 을 쓴다"
  password=$(az keyvault secret show --vault-name "$KEY_VAULT" --name "$REPL_PASSWORD_SECRET" --query value -o tsv)
else
  confirm "Key Vault $KEY_VAULT 에 비밀 $REPL_PASSWORD_SECRET 을 새로 만든다."
  # 영숫자 32자. RDS 프로시저 인자 · 옵션 파일에서 이스케이프할 문자가 없게 한다
  password=$(openssl rand -base64 96 | tr -dc 'A-Za-z0-9' | cut -c1-32)
  [ "${#password}" -eq 32 ] || die "비밀번호를 만들지 못했다"
  printf '%s' "$password" >"$secret_file"
  az keyvault secret set --vault-name "$KEY_VAULT" --name "$REPL_PASSWORD_SECRET" \
    --file "$secret_file" --encoding utf-8 --tags purpose=failback-replication scope=azure-only \
    -o none --only-show-errors
  echo "복제 계정 비밀번호: Key Vault $KEY_VAULT 에 $REPL_PASSWORD_SECRET 을 만들었다"
fi
[ -n "$password" ] || die "복제 계정 비밀번호가 비어 있다"

account="'$(sql_escape "$REPL_USER")'@'$(sql_escape "$REPL_HOST")'"
echo "복제 계정: $REPL_USER@$REPL_HOST"
confirm "서버 $SERVER 에 복제 계정을 만든다(있으면 비밀번호를 Key Vault 값으로 맞춘다)."

# SQL은 표준 입력으로만 넘긴다(비밀번호가 명령줄 인자 · 셸 기록에 남지 않는다)
mysql_run <<SQL
CREATE USER IF NOT EXISTS $account IDENTIFIED BY '$(sql_escape "$password")' REQUIRE SSL;
ALTER USER $account IDENTIFIED BY '$(sql_escape "$password")';
GRANT REPLICATION SLAVE, REPLICATION CLIENT ON *.* TO $account;
SQL
unset password

ssl_type=$(failback_user_ssl_type)
[ "$ssl_type" = "ANY" ] || die "계정 $REPL_USER 이(가) SSL 필수가 아니다(ssl_type=${ssl_type:-없음}). CLEANUP=1 ./mysql-failback-status.sh 로 지우고 다시 실행한다"

failback_print_handoff
echo
echo "다음: ./mysql-failback-dump.sh 로 덤프를 뜨고, 위 값과 덤프를 AWS 팀에 넘긴다(docs/runbook-failover-failback.md)"
