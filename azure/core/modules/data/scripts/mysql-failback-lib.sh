#!/usr/bin/env bash
# mysql-failback-*.sh 가 함께 쓰는 함수(직접 실행하지 않고 mysql-replication-lib.sh 다음에 source 한다)
# 복귀(failback, 흐름 10): Azure MySQL(원본) → VPN → RDS(복제본). Azure 쪽에서 하는 일만 다룬다
#
# 공통 입력(환경 변수)
#   REPL_USER             복제 계정 이름. 기본 failback_repl
#   REPL_HOST             복제 계정의 접속 허용 주소. 기본 10.0.0.0/255.255.0.0 (AWS VPC 10.0.0.0/16)
#   REPL_PASSWORD_SECRET  복제 계정 비밀번호를 두는 Key Vault 비밀 이름. 기본 azure--mysql-failback-repl-password
#                         azure-- 로 시작해야 한다(Azure 전용. AWS 동기화 대상이 아니다)

failback_init() {
  REPL_USER=${REPL_USER:-failback_repl}
  REPL_HOST=${REPL_HOST:-10.0.0.0/255.255.0.0}
  REPL_PASSWORD_SECRET=${REPL_PASSWORD_SECRET:-azure--mysql-failback-repl-password}

  [[ "$REPL_USER" =~ ^[A-Za-z0-9_]{1,32}$ ]] || die "REPL_USER 는 영숫자 · _ 32자 이하여야 한다"
  [[ "$REPL_HOST" =~ ^[0-9A-Za-z_.%/:-]+$ ]] || die "REPL_HOST 형식이 잘못됐다(예: 10.0.0.0/255.255.0.0, 10.0.20.%)"
  [[ "$REPL_PASSWORD_SECRET" =~ ^azure--[0-9A-Za-z-]+$ ]] || die "REPL_PASSWORD_SECRET 은 azure-- 로 시작해야 한다(Azure 전용 비밀)"
}

# 복제 계정의 ssl_type. REQUIRE SSL 이면 ANY, 계정이 없으면 빈 문자열
failback_user_ssl_type() {
  mysql_run --batch --skip-column-names <<SQL
SELECT ssl_type FROM mysql.user WHERE user = '$(sql_escape "$REPL_USER")' AND host = '$(sql_escape "$REPL_HOST")';
SQL
}

# 지금 binlog를 받아 가고 있는 복제본(RDS) 목록. 없으면 빈 문자열
failback_replicas() {
  mysql_run --batch --skip-column-names <<'SQL'
SELECT CONCAT(user, '@', SUBSTRING_INDEX(host, ':', 1), ' ', command, ' ', time, 's')
FROM performance_schema.processlist
WHERE command LIKE 'Binlog Dump%';
SQL
}

# AWS 팀에 넘길 값(비밀 없음). 비밀번호는 Key Vault 비밀 이름만 알려 준다
failback_print_handoff() {
  local host
  host=$(az mysql flexible-server show -g "$RG" -n "$SERVER" --query fullyQualifiedDomainName -o tsv)

  echo "--- AWS 팀에 넘길 값(비밀 없음)"
  echo "source_host: $host"
  echo "source_port: 3306"
  echo "replication_user: $REPL_USER"
  echo "replication_password: (Key Vault ${KEY_VAULT:-<kv>} 의 $REPL_PASSWORD_SECRET. 출력하지 않는다)"
  mysql_run --batch --skip-column-names <<'SQL'
SELECT CONCAT('server_uuid: ', @@GLOBAL.server_uuid);
SELECT CONCAT('version: ', @@GLOBAL.version);
SELECT CONCAT('gtid_mode: ', @@GLOBAL.gtid_mode);
SELECT CONCAT('binlog_expire_logs_seconds: ', @@GLOBAL.binlog_expire_logs_seconds);
SELECT CONCAT('gtid_executed: ', REPLACE(@@GLOBAL.gtid_executed, '\n', ''));
SQL
  echo "--- 참고"
  echo "TLS: 복제 연결은 TLS 필수다(REQUIRE SSL). RDS에서는 ssl_encryption = 1 로 붙는다"
  echo "DNS: RDS가 source_host 를 사설 IP로 풀어야 한다(Route 53 Resolver 전달 규칙 mysql.database.azure.com → Azure 인바운드 엔드포인트)"
  echo "     안 되면 source_host 대신 사설 IP를 쓴다: az mysql flexible-server show … 로는 안 나온다. VNet 안에서 getent hosts $host"
}
