#!/usr/bin/env bash
# Azure MySQL을 RDS의 GTID data-in 복제본으로 붙인다(대기 상태 시작). 운영자가 직접 실행한다
#
# 미리 해 둘 것
#   RDS  : gtid_mode = ON, enforce_gtid_consistency = ON, lower_case_table_names = 1(Azure 기본값과 같게),
#          binlog 보관 시간 늘리기(CALL mysql.rds_set_configuration('binlog retention hours', 72)),
#          복제 계정(REPLICATION SLAVE 권한, REQUIRE SSL), 보안 그룹에서 Azure MySQL 서브넷 → 3306 허용
#   Azure: terraform apply 완료(gtid_mode = ON, GIPK = OFF), RDS 덤프를 Azure에 복원,
#          덤프 시점의 RDS gtid_executed 값을 GTID_SET 으로 준비
#   Azure MySQL이 RDS 주소(SOURCE_HOST)를 풀 수 있어야 한다. 안 되면 SOURCE_HOST 에 RDS 사설 IP를 넣는다
#
# 하는 일
#   1. az mysql flexible-server gtid reset --gtid-set : Azure 쪽 GTID 이력을 덤프 시점으로 맞춘다
#      (이 서버의 기존 백업이 모두 무효가 된다. 지역 중복 백업이 켜져 있으면 실패한다)
#   2. CALL mysql.az_replication_change_master_with_gtid(host, user, password, port, ssl_ca)
#   3. CALL mysql.az_replication_start
#   4. SHOW REPLICA STATUS 요약 출력
#
# 입력(환경 변수). 공통 값(RG, SERVER, ADMIN_PASSWORD 또는 KEY_VAULT, HOST, YES)은 mysql-replication-lib.sh 참고
#   SOURCE_HOST      RDS 엔드포인트                                    (필수)
#   SOURCE_USER      RDS 복제 계정                                     (필수)
#   SOURCE_PASSWORD  RDS 복제 계정 비밀번호. 환경 변수로만 받는다       (필수)
#   SOURCE_CA_FILE   RDS CA 인증서(PEM) 파일 경로. 빈 값이면 TLS 없이 붙는다 (필수, 빈 값 허용)
#   GTID_SET         덤프 시점의 RDS gtid_executed                      (필수. SKIP_GTID_RESET=1 이면 생략)
#   SOURCE_PORT      기본 3306
#   SKIP_GTID_RESET  1이면 1번을 건너뛴다(복제를 잠시 멈췄다가 같은 원본에 다시 붙일 때)
#
# 예
#   read -rs SOURCE_PASSWORD && export SOURCE_PASSWORD
#   RG=<rg> SERVER=<server> KEY_VAULT=<kv> SOURCE_HOST=<rds 엔드포인트> SOURCE_USER=<복제 계정> \
#     SOURCE_CA_FILE=./global-bundle.pem GTID_SET='<uuid>:1-123' ./mysql-replication-start.sh
set -euo pipefail

# shellcheck source=mysql-replication-lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/mysql-replication-lib.sh"

require_env RG SERVER SOURCE_HOST SOURCE_USER SOURCE_PASSWORD
[ -n "${SOURCE_CA_FILE+x}" ] || die "환경 변수 SOURCE_CA_FILE 이 필요하다(TLS 없이 붙이려면 빈 값으로 둔다)"

port=${SOURCE_PORT:-3306}
[[ "$port" =~ ^[0-9]+$ ]] || die "SOURCE_PORT 는 숫자여야 한다"

cert=""
if [ -n "$SOURCE_CA_FILE" ]; then
  [ -r "$SOURCE_CA_FILE" ] || die "SOURCE_CA_FILE 을 읽을 수 없다: $SOURCE_CA_FILE"
  cert=$(<"$SOURCE_CA_FILE")
  grep -q -- '-----BEGIN CERTIFICATE-----' <<<"$cert" || die "SOURCE_CA_FILE 이 PEM 인증서가 아니다"
else
  echo "경고: SOURCE_CA_FILE 이 비어 있다. 복제 연결에 TLS를 쓰지 않는다" >&2
fi

gtid_set=""
if [ "${SKIP_GTID_RESET:-}" != "1" ]; then
  require_env GTID_SET
  # mysqldump 출력처럼 줄바꿈 · 공백이 섞여 있어도 받는다
  gtid_set=$(tr -d '[:space:]' <<<"$GTID_SET")
  [[ "$gtid_set" =~ ^[0-9A-Za-z_:,-]+$ ]] || die "GTID_SET 형식이 잘못됐다(예: <uuid>:1-123,<uuid>:1-45)"
fi

mysql_init

status=$(replica_status)
if [ -n "$status" ]; then
  print_replica_status "$status"
  die "이미 원본이 지정돼 있다. 먼저 mysql-replication-stop.sh 로 끊는다"
fi

if [ -n "$gtid_set" ]; then
  echo "GTID 초기화: $gtid_set"
  confirm "서버 $SERVER 의 GTID 이력을 바꾼다. 기존 백업이 모두 무효가 된다."
  az mysql flexible-server gtid reset -g "$RG" -s "$SERVER" --gtid-set "$gtid_set" --yes -o none --only-show-errors
fi

echo "원본 지정: $SOURCE_USER@$SOURCE_HOST:$port (GTID 자동 위치)"
mysql_run <<SQL
SET @cert = '$(sql_escape "$cert")';
CALL mysql.az_replication_change_master_with_gtid('$(sql_escape "$SOURCE_HOST")', '$(sql_escape "$SOURCE_USER")', '$(sql_escape "$SOURCE_PASSWORD")', $port, @cert);
SQL

echo "복제 시작"
mysql_run <<<"CALL mysql.az_replication_start;"

# 스레드가 붙을 시간을 잠깐 준다
sleep 5
print_replica_status

echo "Replica_IO_Running · Replica_SQL_Running 이 Yes, Seconds_Behind_Source 가 0 에 가까워지면 정상이다"
echo "이후 확인: mysql-replication-status.sh"
