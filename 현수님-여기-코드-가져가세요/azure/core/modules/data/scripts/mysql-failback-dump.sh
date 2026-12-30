#!/usr/bin/env bash
# 복귀(failback, 흐름 10): Azure MySQL(지금의 주 DB)을 덤프한다. AWS 팀이 이 덤프로 RDS를 다시 채운 뒤
# RDS를 Azure의 복제본으로 붙여(GTID 자동 위치) 덤프 이후의 변경을 따라잡게 한다. 운영자가 직접 실행한다(읽기만 한다)
#
# mysqldump 옵션과 이유
#   --single-transaction          InnoDB 스냅샷 하나에서 읽는다. 서비스 중에 떠도 테이블을 잠그지 않는다
#                                 (--source-data 는 쓰지 않는다. 전역 읽기 잠금을 걸어야 하고, GTID 방식이라 binlog 파일 위치가 필요 없다)
#   --set-gtid-purged=COMMENTED   덤프 시점의 GTID 집합을 "주석"으로 적는다(mysqldump 8.0.17 이상)
#                                 ON 이면 SET @@GLOBAL.GTID_PURGED · SQL_LOG_BIN 문이 들어가는데 RDS 사용자는 실행 권한이 없어 복원이 실패한다
#                                 OFF 면 GTID가 덤프에 남지 않는다. RDS에서는 주석의 값을 mysql.rds_set_external_source_gtid_purged 로 넣는다
#   --databases <DB>              앱 DB만 뜬다. 시스템 스키마(mysql · sys · information_schema · performance_schema)와
#                                 Azure 내부 테이블(mysql.__%)은 넣지 않는다. 계정 · 권한은 RDS 것을 그대로 쓴다
#   --routines --triggers --events  테이블 말고도 DB에 속한 것을 모두 넣는다
#   --hex-blob                    바이너리 컬럼이 문자 집합 변환으로 깨지지 않게 한다
#   --no-tablespaces              CREATE TABLESPACE 문을 뺀다(PROCESS 권한 불필요. 관리형 서비스에서는 쓸 수 없는 문이다)
#   --default-character-set=utf8mb4
#
# 덤프에는 고객 데이터가 들어 있다. 파일 권한은 600 이고, 전달 뒤에는 지운다
# GTID 확인: 덤프 앞뒤로 gtid_executed 를 읽어 같이 출력한다. 둘이 같으면(쓰기가 멈춘 상태) 그 값이 정확한 기준이다
#           다르면 덤프 파일 안의 주석(GTID_PURGED) 값이 기준이다
#
# 입력(환경 변수). 공통 값(RG, SERVER, ADMIN_PASSWORD 또는 KEY_VAULT, HOST)은 mysql-replication-lib.sh 참고
#   DATABASES  덤프할 DB(공백으로 구분). 기본 ticketing
#   OUT        출력 파일(gzip). 기본 ./<DB>-failback-<UTC 시각>.sql.gz
#
# 예
#   RG=<rg> SERVER=<server> KEY_VAULT=<kv> ./mysql-failback-dump.sh
set -euo pipefail

# shellcheck source=mysql-replication-lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/mysql-replication-lib.sh"

require_cmd mysqldump gzip sha256sum

read -r -a databases <<<"${DATABASES:-ticketing}"
[ "${#databases[@]}" -gt 0 ] || die "DATABASES 가 비어 있다"
for db in "${databases[@]}"; do
  [[ "$db" =~ ^[0-9A-Za-z_]+$ ]] || die "DB 이름이 잘못됐다: $db"
  case "$db" in
    mysql | sys | information_schema | performance_schema) die "시스템 스키마는 덤프하지 않는다: $db" ;;
  esac
done

out=${OUT:-./${databases[0]}-failback-$(date -u +%Y%m%dT%H%M%SZ).sql.gz}
[ ! -e "$out" ] || die "출력 파일이 이미 있다: $out"

mysql_init

status=$(replica_status)
if [ -n "$status" ]; then
  print_replica_status "$status"
  die "이 서버는 아직 복제본이다. 복귀용 덤프는 승격된(복제를 끊은) 서버에서 뜬다"
fi

gtid() {
  mysql_run --batch --skip-column-names <<<"SELECT REPLACE(@@GLOBAL.gtid_executed, '\n', '');"
}

gtid_before=$(gtid)
echo "덤프 시작: ${databases[*]} -> $out"

umask 077
# mysqldump 는 [client] 의 connect-timeout 을 모른다(unknown variable 로 멈춘다). 그 줄만 뺀 옵션 파일을 따로 쓴다
dump_cnf=$(mktemp)
# 중간에 실패하면 반쪽짜리 파일을 남기지 않는다
dump_done=0
dump_cleanup() {
  rm -f "$dump_cnf"
  [ "$dump_done" = "1" ] || rm -f "$out"
  cleanup
}
trap dump_cleanup EXIT
grep -v '^connect-timeout=' "$MYSQL_CNF" >"$dump_cnf"

mysqldump --defaults-extra-file="$dump_cnf" \
  --single-transaction \
  --set-gtid-purged=COMMENTED \
  --routines --triggers --events \
  --hex-blob \
  --no-tablespaces \
  --default-character-set=utf8mb4 \
  --databases "${databases[@]}" | gzip >"$out"
dump_done=1

gtid_after=$(gtid)
# COMMENTED 는 파일 앞부분에 주석으로 적는다(UUID가 여럿이면 여러 줄): /* SET @@GLOBAL.GTID_PURGED=… 'uuid:1-10,\nuuid:1-5';*/
gtid_dump=$(gzip -dc "$out" 2>/dev/null | head -n 200 | sed -n "/GTID_PURGED=/,/';/p" | tr -d '[:space:]' |
  sed -E "s/.*GTID_PURGED=.*'([^']*)';.*/\1/" || true)

echo "--- 덤프 결과"
echo "file: $out"
echo "size_bytes: $(wc -c <"$out")"
echo "sha256: $(sha256sum "$out" | cut -d' ' -f1)"
echo "gtid_executed_before: $gtid_before"
echo "gtid_executed_after:  $gtid_after"
echo "gtid_purged_in_dump:  ${gtid_dump:-(덤프에서 찾지 못했다. 파일 앞부분의 GTID_PURGED 주석을 직접 확인한다)}"

if [ "$gtid_before" = "$gtid_after" ]; then
  echo "덤프하는 동안 쓰기가 없었다. gtid_executed_after 가 RDS에 넣을 기준 값이다"
else
  echo "덤프하는 동안 쓰기가 있었다. gtid_purged_in_dump 가 RDS에 넣을 기준 값이다(스냅샷 시점)"
fi

echo
echo "AWS 팀에 넘길 것: 덤프 파일 · sha256 · 기준 GTID · mysql-failback-prepare.sh 가 출력한 값"
echo "RDS 복원 전에 확인할 것: 덤프 안의 DEFINER(뷰 · 루틴 · 트리거)가 RDS에 없는 계정이면 복원이 실패한다"
