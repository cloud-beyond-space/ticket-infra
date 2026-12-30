#!/usr/bin/env bash
# 복귀(AWS로 돌아오기)의 RDS 쪽 절차. Azure 쪽(복제 계정 · 덤프)은 팀 스크립트 azure/core/modules/data/scripts/mysql-failback-*.sh 가 맡는다
#
#   ./dr/rds/failback-rds.sh check     읽기만: RDS와 Azure의 GTID 비교 → 빠른 길(덤프 없이 바로 붙이기) 가능 여부, 연결 · 받이 통 · binlog 보관
#   ./dr/rds/failback-rds.sh prepare   RDS에 소문자 받이 통 테이블(spring_session, spring_session_attributes)을 만든다
#   ./dr/rds/failback-rds.sh attach    RDS를 Azure MySQL의 복제본으로 붙인다(GTID 자동 위치, TLS) 그리고 복제 시작
#   ./dr/rds/failback-rds.sh status    읽기만: RDS 복제 상태, Azure의 거래를 전부 받았는지(따라잡음)
#   ./dr/rds/failback-rds.sh detach    복제를 멈추고 원본 설정을 지운다 = RDS가 다시 주 DB(따라잡은 뒤에만)
#   ./dr/rds/failback-rds.sh cleanup   받이 통 테이블을 지운다(복귀가 끝난 뒤)
#   ./dr/rds/failback-rds.sh azure-skip 정방향 재연결 전에, 받이 통 DDL을 Azure에서 건너뛴다(cleanup 뒤, mysql-replication-start.sh 앞)
#   ./dr/rds/failback-rds.sh az-sql    표준 입력의 SQL을 Azure MySQL에서 실행(확인 · 시험용)   rds-sql  같은 것을 RDS에서
#
# 빠른 길: RDS의 gtid_executed 가 Azure의 gtid_executed 에 모두 들어 있으면(RDS에만 있는 거래 0건) 덤프 없이 바로 붙인다
#   RDS는 Azure가 승격 뒤에 만든 거래만 받아 간다. Azure의 binlog가 그동안 남아 있어야 한다(binlog_expire_logs_seconds)
#   RDS에만 있는 거래가 있으면 멈춘다. 그때는 Azure 덤프로 RDS를 다시 채우는 느린 길로 간다(별도 절차)
#
# 받이 통: RDS는 테이블 이름 대소문자를 구분하고(lower_case_table_names 0) Azure는 구분하지 않는다(1)
#   Azure는 세션 테이블을 소문자 spring_session 으로 binlog에 보낸다. RDS에는 대문자 SPRING_SESSION 뿐이라 복제가 멈춘다
#   소문자 빈 테이블을 만들어 받게 한다. 앱은 대문자만 쓴다 → Azure 기간 세션은 버려지고 복귀 뒤 재로그인
#
# 전제
#   - RDS 도구 Pod: ./dr/rds/rds-toolbox.sh up (kubectl 컨텍스트 dr-aws)
#   - Azure 도구 Pod: kubectl --context dr-azure apply -f azure/core/modules/data/scripts/mysql-toolbox.yaml
#   - Azure가 승격돼 있고 복제 계정이 있다: mysql-failback-prepare.sh (KEY_VAULT 에 비밀번호)
#   - 복제 중에는 RDS에 앱이 쓰지 않는다(EKS 앱 0)
#
# 입력(환경 변수)
#   AZ_RG, AZ_SERVER      Azure MySQL 리소스 그룹 · 서버. 기본 OverTheUniverse-TicketService-dev-rg-core, otuticket-dev-uhyw-mysql
#   AZ_MYSQL_IP           RDS가 붙을 Azure MySQL 주소. 비우면 Azure 사설 DNS 영역에서 읽는다
#                         (AWS에 Azure 사설 DNS 전달 규칙이 없어 이름 대신 IP를 쓴다. TLS 암호화는 하되 인증서 이름 검증은 못 한다)
#   KEY_VAULT             복제 계정 비밀번호가 든 Key Vault. 기본 kv-otuticket-dev-uhyw
#   REPL_USER             기본 failback_repl     REPL_PASSWORD_SECRET  기본 azure--mysql-failback-repl-password
#   DB_NAME               기본 ticketing
#   YES=1                 확인 질문을 건너뛴다
#   REVERSE_TEST=1        역방향 복제 단독 시험(앱이 RDS에 계속 쓰는 상태)에서 attach 의 "RDS에만 있는 거래" 검사를 넘어간다
#
# 비밀번호는 화면 · 명령 인자에 남기지 않는다. Key Vault → 표준 입력 → 도구 Pod 안에서 SQL로 만든다
# 시각은 dr/dr-logs/failback-rds.log 에 남긴다. 저장소 어디서든 실행한다. macOS 기본 bash(3.2)에서도 동작한다
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
source "$ROOT/azure/core/modules/data/scripts/keyvault-access-lib.sh"   # kv_secret: Key Vault 허용 IP 목록에 이 PC의 IP를 넣고 → 읽고 → 뺀다
LOG_DIR="$ROOT/dr/dr-logs"; LOG="$LOG_DIR/failback-rds.log"
AZ_RG=${AZ_RG:-OverTheUniverse-TicketService-dev-rg-core}
AZ_SERVER=${AZ_SERVER:-otuticket-dev-uhyw-mysql}
KEY_VAULT=${KEY_VAULT:-kv-otuticket-dev-uhyw}
REPL_USER=${REPL_USER:-failback_repl}
REPL_PASSWORD_SECRET=${REPL_PASSWORD_SECRET:-azure--mysql-failback-repl-password}
DB_NAME=${DB_NAME:-ticketing}
KCTX_AWS=${KCTX_AWS:-dr-aws}; KCTX_AZURE=${KCTX_AZURE:-dr-azure}; NS=${NS:-ticketing}

die() { echo "오류: $*" >&2; exit 1; }
now() { date -u +%Y-%m-%dT%H:%M:%SZ; }
kst() { TZ=Asia/Seoul date +%H:%M:%S; }
log() { mkdir -p "$LOG_DIR"; printf '%s\t%s KST\t%s\n' "$(now)" "$(kst)" "$*" | tee -a "$LOG"; }
confirm() { [ "${YES:-}" = 1 ] && return 0; printf '%s 계속할까? [yes/N] ' "$1"; read -r a; [ "$a" = yes ] || die "취소했다"; }
for c in kubectl az; do command -v "$c" >/dev/null 2>&1 || die "$c 명령이 없다"; done

# RDS에서 SQL 실행(표준 입력). rds-toolbox 의 ~/.my.cnf 로 접속
rds() { kubectl --context "$KCTX_AWS" -n "$NS" exec -i rds-toolbox -- mysql -N -B "$@"; }
# Azure에서 SQL 실행(표준 입력). AKS의 mysql-toolbox 가 있으면 그쪽, 없으면(파일럿 · 백업 평소) EKS rds-toolbox → VPN 경로
#   AZ_SQL_RAW=1 이면 -N -B 없이(\G 출력의 필드 이름이 필요할 때)
az_sql() {
  if kubectl --context "$KCTX_AZURE" -n "$NS" --request-timeout=10s get pod mysql-toolbox >/dev/null 2>&1; then az_sql_aks; else az_sql_eks; fi
}
# EKS rds-toolbox 에서 Azure MySQL 사설 IP로 접속. 관리자 비밀번호는 Key Vault → 표준 입력 첫 줄(base64) → Pod 안 임시 파일
#   (AWS에 Azure 사설 DNS 전달 규칙이 없어 IP로 붙는다. TLS 는 쓰되 인증서 이름 검증은 못 한다)
az_sql_eks() {
  local ip pw cnf
  kubectl --context "$KCTX_AWS" -n "$NS" --request-timeout=10s get pod rds-toolbox >/dev/null 2>&1 \
    || die "Azure MySQL 경로 없음: AKS mysql-toolbox 도, EKS rds-toolbox 도 없다 (./dr/rds/rds-toolbox.sh up)"
  ip=$(az_ip); [ -n "$ip" ] || die "Azure MySQL IP를 찾지 못했다 (AZ_MYSQL_IP 지정)"
  pw=$(kv_secret show --vault-name "$KEY_VAULT" -n "${AZ_ADMIN_SECRET:-mysql-admin-password}" --query value -o tsv 2>/dev/null | tr -d '\r\n') \
    || die "Key Vault $KEY_VAULT 에서 관리자 비밀번호를 못 읽었다 (허용 IP 목록을 바꾸는 권한 · 비밀 역할 확인)"
  [ -n "$pw" ] || die "Key Vault 관리자 비밀번호가 비어 있다"
  pw=${pw//\\/\\\\}; pw=${pw//\"/\\\"}
  cnf=$(printf '[client]\nhost=%s\nport=3306\nuser=%s\npassword="%s"\nssl-mode=REQUIRED\nconnect-timeout=10\n' "$ip" "${AZ_ADMIN_USER:-mysqladmin}" "$pw" | base64 | tr -d '\n')
  { printf '%s\n' "$cnf"; cat; } | kubectl --context "$KCTX_AWS" -n "$NS" exec -i rds-toolbox -- bash -c '
    set -eu; umask 077; f=$(mktemp); trap "rm -f $f" EXIT
    IFS= read -r l; printf "%s" "$l" | base64 -d > "$f"
    # --defaults-file: rds-toolbox 의 ~/.my.cnf(RDS 접속)를 읽지 않게. extra-file 이면 ~/.my.cnf 의 host 가 덮어써 RDS 로 붙는다
    if [ "$1" = 1 ]; then mysql --defaults-file="$f"; else mysql --defaults-file="$f" -N -B; fi' _ "${AZ_SQL_RAW:-0}"
}
az_sql_aks() {
  kubectl --context "$KCTX_AZURE" -n "$NS" exec -i mysql-toolbox -- bash -c '
    set -eu; umask 077; f=$(mktemp); trap "rm -f $f" EXIT
    p=$(cat /mnt/secrets/mysql-admin-password); p=${p//\\/\\\\}; p=${p//\"/\\\"}
    printf "[client]\nhost=%s\nport=3306\nuser=mysqladmin\npassword=\"%s\"\nssl-mode=REQUIRED\nconnect-timeout=10\n" "$1" "$p" > "$f"
    if [ "$2" = 1 ]; then mysql --defaults-extra-file="$f"; else mysql --defaults-extra-file="$f" -N -B; fi' _ "$AZ_SERVER.mysql.database.azure.com" "${AZ_SQL_RAW:-0}"
}
az_ip() {
  [ -n "${AZ_MYSQL_IP:-}" ] && { echo "$AZ_MYSQL_IP"; return; }
  az network private-dns record-set a show -g "$AZ_RG" -z "$(echo "$AZ_SERVER" | sed 's/-mysql$//').private.mysql.database.azure.com" \
    -n "$AZ_SERVER" --query 'aRecords[0].ipv4Address' -o tsv 2>/dev/null
}
# 받이 통 DDL의 GTID를 기록한다
# RDS에서 만든 받이 통 DDL(소문자 spring_session)은 정방향 복제 때 Azure(대소문자 구분 없음)에서 진짜 세션 테이블을 가리킨다
#   CREATE ... LIKE → 1066 오류로 복제가 멈추고, DROP → Azure 진짜 세션 테이블이 지워진다 (2026-12-19 시험에서 확인)
# 그래서 GTID를 남겨 두고, 정방향 재연결 전에 Azure에서 건너뛴다(azure-skip)
SKIP_FILE="$LOG_DIR/failback-rds-skip-gtids.txt"
record_ddl_gtids() {
  local f
  f=$(echo 'SHOW BINARY LOGS' | rds | tail -1 | cut -f1)
  printf "SHOW BINLOG EVENTS IN '%s'" "$f" | rds | awk -F'\t' '
    $6 ~ /GTID_NEXT/ { match($6, /[0-9a-f-]+:[0-9]+/); g = substr($6, RSTART, RLENGTH) }
    $6 ~ /(CREATE|DROP) TABLE/ && $6 ~ /`spring_session(_attributes)?`/ && g != "" { print g; g = "" }' |
    while read -r g; do grep -qx "$g" "$SKIP_FILE" 2>/dev/null || { echo "$g" >> "$SKIP_FILE"; log "받이 통 DDL GTID 기록: $g"; }; done
}

# RDS에만 있는 거래 중 "진짜 데이터"만 골라낸다
# RDS는 앱이 0이어도 내부 heartbeat(mysql.rds_heartbeat2)를 몇 분마다 쓰고, 그것도 RDS GTID가 붙는다(2026-12-19 시험에서 확인)
# heartbeat(RDS 내부 · dr_probe), 받이 통 DDL, failback_repl 계정 정리는 Azure로 안 넘어가도 손실이 아니다. 그 밖의 거래가 있으면 빠진 예매일 수 있다
# 출력: 위험한 거래 "GTID<TAB>내용" 줄. 없으면 빈 출력. binlog는 최근 BINLOG_SCAN_FILES(기본 30)개 파일만 본다
unsafe_extra() {
  local extra="$1" files
  [ -n "$extra" ] || return 0
  files=$(echo 'SHOW BINARY LOGS' | rds | tail -"${BINLOG_SCAN_FILES:-30}" | cut -f1)
  for f in $files; do printf "SHOW BINLOG EVENTS IN '%s'\n" "$f" | rds; done | awk -F'\t' -v extra="$(echo "$extra" | tr -d ' \n')" '
    BEGIN {
      # extra: uuid:a-b:c,uuid2:d → want[uuid:n]=1
      n = split(extra, sets, ",")
      for (i = 1; i <= n; i++) {
        k = split(sets[i], p, ":"); u = p[1]
        for (j = 2; j <= k; j++) { m = split(p[j], r, "-"); lo = r[1]; hi = (m > 1 ? r[2] : r[1]); for (x = lo; x <= hi && x - lo < 200000; x++) want[u ":" x] = 1 }
      }
    }
    $6 ~ /GTID_NEXT/ { match($6, /[0-9a-f-]+:[0-9]+/); g = substr($6, RSTART, RLENGTH); next }
    !(g in want) { next }
    $6 ~ /^(BEGIN|COMMIT)/ || $6 ~ /rds_heartbeat2/ || $6 ~ /dr_probe/ || $6 ~ /spring_session/ || $6 ~ /failback_repl/ || $3 ~ /Xid|Rotate|Format_desc|Previous_gtids/ { next }
    !(g in bad) { bad[g] = 1; printf "%s\t%s\n", g, substr($6, 1, 100) }'
}

rds_gtid() { echo 'SELECT REPLACE(@@global.gtid_executed, "\n", "")' | rds; }
az_gtid()  { echo 'SELECT REPLACE(@@global.gtid_executed, "\n", "")' | az_sql; }
q() { printf '%s' "$1" | sed "s/'/''/g"; }

check() {
  local rg ag extra ip ret ro rep basin
  rg=$(rds_gtid) || die "RDS 조회 실패 (./dr/rds/rds-toolbox.sh up)"
  ag=$(az_gtid) || die "Azure 조회 실패 (mysql-toolbox Pod, kubectl 컨텍스트 $KCTX_AZURE)"
  echo "RDS   gtid_executed: $rg"
  echo "Azure gtid_executed: $ag"
  extra=$(printf "SELECT GTID_SUBTRACT('%s', '%s')" "$(q "$rg")" "$(q "$ag")" | rds)
  if [ -z "$extra" ]; then echo "OK    RDS에만 있는 거래: 0건 → 빠른 길(덤프 없이 바로 붙이기) 가능"
  else
    local bad; bad=$(unsafe_extra "$extra")
    if [ -z "$bad" ]; then echo "OK    RDS에만 있는 거래: 0건 (heartbeat · 받이 통 · 복제 계정 정리만 $extra) → 빠른 길 가능"
    else echo "FAIL  RDS에만 있는 거래: $extra → 빠른 길 불가. Azure 덤프로 RDS를 다시 채운다(느린 길). 데이터 거래:"; echo "$bad" | sed 's/^/        /'; fi
  fi

  ro=$(echo 'SELECT @@global.read_only' | az_sql)
  rep=$(echo 'SHOW REPLICA STATUS' | az_sql | head -1)
  ret=$(echo 'SELECT @@global.binlog_expire_logs_seconds' | az_sql)
  [ -z "$rep" ] && echo "OK    Azure 승격됨(복제 설정 없음), read_only=$ro" || echo "WARN  Azure가 아직 RDS의 복제본이다(복제 설정 있음). 승격 뒤에 붙인다"
  echo "INFO  Azure binlog 보관: ${ret}초 ($((ret/3600))시간). Azure 승격 뒤 이 시간 안에 붙여야 빠른 길이 된다"
  echo "INFO  Azure 복제 계정: $(printf "SELECT CONCAT(user,'@',host,' ssl=',ssl_type) FROM mysql.user WHERE user='%s'" "$(q "$REPL_USER")" | az_sql || true)"

  ip=$(az_ip); [ -n "$ip" ] || die "Azure MySQL IP를 찾지 못했다 (AZ_MYSQL_IP 지정)"
  if kubectl --context "$KCTX_AWS" -n "$NS" exec rds-toolbox -- bash -c "timeout 5 bash -c '</dev/tcp/$ip/3306'" 2>/dev/null; then
    echo "OK    RDS 쪽 → Azure MySQL $ip:3306 연결"; else echo "FAIL  RDS 쪽 → Azure MySQL $ip:3306 연결 실패 (VPN · NSG)"; fi
  basin=$(printf "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='%s' AND BINARY table_name IN ('spring_session','spring_session_attributes')" "$(q "$DB_NAME")" | rds)
  [ "$basin" = 2 ] && echo "OK    RDS 받이 통 테이블 있음" || echo "WARN  RDS 받이 통 테이블 ${basin}/2 (prepare 로 만든다)"
  echo "INFO  RDS 복제 상태: $(echo 'SHOW REPLICA STATUS' | rds | head -1 | cut -c1-60)"
}

prepare() {
  confirm "RDS($DB_NAME)에 소문자 받이 통 테이블 2개를 만든다."
  basin_ddl "CREATE TABLE IF NOT EXISTS \`$DB_NAME\`.\`spring_session\` LIKE \`$DB_NAME\`.\`SPRING_SESSION\`;
CREATE TABLE IF NOT EXISTS \`$DB_NAME\`.\`spring_session_attributes\` LIKE \`$DB_NAME\`.\`SPRING_SESSION_ATTRIBUTES\`;"
  log "prepare: 받이 통 테이블 생성 ($DB_NAME.spring_session, spring_session_attributes)"
  seed
}

# 세션 테이블 오류 건너뛰기: 역방향 복제가 받이 통(spring_session*)에서 1032(행 없음) · 1062(중복)로 멈추면 그 거래만 빈 거래로 넘긴다
# 원인: 세션은 Azure · RDS 사이에서 완전히 같지 않다(지난 DR 때 Azure에서 만든 세션은 Azure에만 남는다 → Azure가 그 세션을
#   만료 삭제하면 RDS 받이 통에는 없다, 2026-12-19 측정 1회차에서 확인). 세션은 복귀 뒤 버리는 데이터라 건너뛰어도 손실이 없다
# 세션 외 테이블 오류는 건너뛰지 않고 멈춘다. Spring Session 은 세션 저장 · 만료 삭제를 별도 거래로 한다
skip_session() {
  local n=0 i=0 msg g done out
  while [ "$i" -lt "${SKIP_SESSION_MAX:-300}" ]; do
    i=$((i+1))
    msg=$(echo 'SELECT CONCAT(LAST_ERROR_NUMBER, " ", LAST_ERROR_MESSAGE) FROM performance_schema.replication_applier_status_by_worker WHERE LAST_ERROR_NUMBER <> 0 LIMIT 1' | rds)
    [ -n "$msg" ] || break
    g=$(printf '%s' "$msg" | sed -n "s/.*transaction '\([^']*\)'.*/\1/p" | head -1)
    [ -n "$g" ] || { echo "거래 GTID 를 못 읽었다: ${msg:0:200}" >&2; return 1; }
    done=$(printf "SELECT GTID_SUBSET('%s', @@global.gtid_executed)" "$g" | rds)
    if [ "$done" != 1 ]; then   # 아직 안 넘긴 거래
      case "$msg" in
        1032\ *spring_session*|1062\ *spring_session*) ;;
        *) echo "세션 외 오류라 건너뛰지 않는다: ${msg:0:300}" >&2; return 1 ;;
      esac
      out=$(printf "CALL mysql.rds_skip_transaction_with_gtid('%s');\n" "$g" | rds 2>&1) || true
      printf '%s' "$out" | grep -q 'skipped successfully' || { echo "건너뛰기 실패($g): $out" >&2; return 1; }
      echo "건너뜀: $g"; n=$((n+1))
    fi
    # 오류 기록은 복제를 다시 시작해야 지워진다. 다음 거래에서 또 멈추면 위에서 다시 잡는다
    printf 'CALL mysql.rds_start_replication;\n' | rds >/dev/null 2>&1 || true
    sleep 3
  done
  [ "$n" -gt 0 ] && log "skip-session: 받이 통 세션 거래 ${n}건 건너뜀" && echo "세션 거래 ${n}건 건너뜀"
  return 0
}

# 받이 통 채우기: 대문자 세션 테이블의 행을 소문자 받이 통에 복사한다(binlog 에 남기지 않음)
# 전환 전에 RDS에서 만들어진 세션은 Azure로 복제돼 있다. DR 동안 Azure가 그 세션을 UPDATE · DELETE 하면,
# 받이 통이 비어 있을 때 RDS에서 "행 없음"(1032)으로 복제가 멈춘다(2026-12-19 웜 리허설에서 확인). 같은 행을 미리 넣어 둔다
# 복귀 뒤 앱은 대문자 테이블만 쓰므로 받이 통의 행은 버려진다(재로그인)
seed() {
  printf 'SET SESSION sql_log_bin = 0;\nREPLACE INTO `%s`.`spring_session` SELECT * FROM `%s`.`SPRING_SESSION`;\nREPLACE INTO `%s`.`spring_session_attributes` SELECT * FROM `%s`.`SPRING_SESSION_ATTRIBUTES`;\nSELECT CONCAT("받이 통 세션 ", (SELECT COUNT(*) FROM `%s`.`spring_session`), "행, 속성 ", (SELECT COUNT(*) FROM `%s`.`spring_session_attributes`), "행");\n' \
    "$DB_NAME" "$DB_NAME" "$DB_NAME" "$DB_NAME" "$DB_NAME" "$DB_NAME" | rds
  log "seed: 받이 통에 RDS 세션 행 복사 (binlog 없음)"
}

attach() {
  local ip rg ag extra
  rg=$(rds_gtid); ag=$(az_gtid)
  extra=$(printf "SELECT GTID_SUBTRACT('%s', '%s')" "$(q "$rg")" "$(q "$ag")" | rds)
  if [ -n "$extra" ]; then
    # heartbeat · 받이 통 · 복제 계정 정리만이면 괜찮다. 앱 데이터 거래가 있으면 빠른 길을 쓸 수 없다
    # 시험(서비스를 AWS에 둔 채 복제만 확인)에서는 앱이 RDS에 계속 쓰므로 생긴다. 시험일 때만 REVERSE_TEST=1 로 넘어간다
    local bad; bad=$(unsafe_extra "$extra")
    if [ -n "$bad" ]; then
      [ "${REVERSE_TEST:-}" = 1 ] || { echo "$bad" | sed 's/^/  /' >&2; die "RDS에만 있는 데이터 거래가 있다. 빠른 길을 쓸 수 없다 (복제만 시험할 때는 REVERSE_TEST=1)"; }
      echo "주의: 시험 모드. RDS에만 있는 거래는 RDS 자신의 것이라 Azure에서 받지 않는다"
    else
      echo "RDS에만 있는 거래는 heartbeat · 받이 통 · 계정 정리뿐이다($extra). 빠른 길로 간다"
    fi
  fi
  [ -z "$(echo 'SHOW REPLICA STATUS' | rds | head -1)" ] || die "RDS에 이미 복제 설정이 있다 (status 로 확인, 필요하면 detach)"
  ip=$(az_ip); [ -n "$ip" ] || die "Azure MySQL IP를 찾지 못했다"
  echo "원본: $REPL_USER@$ip:3306 (TLS, GTID 자동 위치)"
  confirm "RDS를 Azure MySQL의 복제본으로 붙이고 복제를 시작한다. 이 동안 RDS에 앱이 쓰면 안 된다."
  # 비밀번호: Key Vault → 표준 입력 → Pod 안 printf(셸 내장) → mysql 표준 입력. 명령 인자에 남지 않는다
  # tr: 윈도우 az 는 줄 끝에 CR 을 붙인다. 그대로 넘기면 비밀번호가 33자가 되어 RDS 가 거부한다(ERROR 3056)
  kv_secret show --vault-name "$KEY_VAULT" -n "$REPL_PASSWORD_SECRET" --query value -o tsv | tr -d '\r' |
    kubectl --context "$KCTX_AWS" -n "$NS" exec -i rds-toolbox -- bash -c '
      set -eu; IFS= read -r pw; [ -n "$pw" ] || { echo "복제 비밀번호가 비어 있다" >&2; exit 1; }
      q=$(printf "\047"); pw=${pw//\\/\\\\}; pw=${pw//$q/$q$q}
      printf "CALL mysql.rds_set_external_source_with_auto_position(\x27%s\x27, 3306, \x27%s\x27, \x27%s\x27, 1, 0);\nCALL mysql.rds_start_replication;\n" "$1" "$2" "$pw" | mysql -N -B' _ "$ip" "$REPL_USER" \
    || echo "복제 시작 직후 오류(받이 통 세션이면 아래에서 건너뛴다)"
  log "attach: RDS → Azure($ip) 복제 시작"
  sleep 5; skip_session || die "세션 외 복제 오류. status 로 확인"
  status
}

status() {
  local rs io sq lag err rg ag sub
  rs=$(echo 'SHOW REPLICA STATUS\G' | kubectl --context "$KCTX_AWS" -n "$NS" exec -i rds-toolbox -- mysql)
  if [ -z "$rs" ]; then echo "RDS 복제 설정 없음 (RDS가 주 DB)"; return 0; fi
  echo "$rs" | grep -E '^ *(Source_Host|Source_User|Replica_IO_Running|Replica_SQL_Running|Seconds_Behind_Source|Source_SSL_Allowed|Last_IO_Error|Last_SQL_Error|Retrieved_Gtid_Set|Executed_Gtid_Set):'
  rg=$(rds_gtid); ag=$(az_gtid)
  sub=$(printf "SELECT GTID_SUBSET('%s', '%s')" "$(q "$ag")" "$(q "$rg")" | rds)
  [ "$sub" = 1 ] && echo "OK    따라잡음: Azure의 거래가 모두 RDS에 있다 (detach 가능)" || echo "WAIT  아직 따라잡는 중 (Azure에만 있는 거래가 남아 있다)"
}

detach() {
  local rg ag sub
  rg=$(rds_gtid); ag=$(az_gtid)
  sub=$(printf "SELECT GTID_SUBSET('%s', '%s')" "$(q "$ag")" "$(q "$rg")" | rds)
  [ "$sub" = 1 ] || [ "${FORCE:-}" = 1 ] || die "아직 따라잡지 않았다. Azure 쓰기가 멈췄는지(read_only ON, 앱 0) 확인하고 status 로 기다린다 (강제: FORCE=1)"
  confirm "RDS 복제를 멈추고 원본 설정을 지운다(RDS가 다시 주 DB)."
  printf 'CALL mysql.rds_stop_replication;\nCALL mysql.rds_reset_external_source;\n' | rds >/dev/null
  log "detach: RDS 복제 해제 (RDS gtid_executed: $(rds_gtid))"
  status
}

cleanup() {
  confirm "RDS의 받이 통 테이블 2개를 지운다."
  basin_ddl "DROP TABLE IF EXISTS \`$DB_NAME\`.\`spring_session_attributes\`;
DROP TABLE IF EXISTS \`$DB_NAME\`.\`spring_session\`;"
  log "cleanup: 받이 통 테이블 삭제"
  echo "다음: 정방향 재연결(mysql-replication-start.sh) 전에 ./dr/rds/failback-rds.sh azure-skip 으로 받이 통 DDL을 Azure에서 건너뛴다"
}

# 받이 통 DDL 실행. binlog에 남기지 않을 수 있으면(sql_log_bin=0) 그렇게 하고, 안 되면 남긴 뒤 GTID를 기록한다
basin_ddl() {
  if printf 'SET SESSION sql_log_bin = 0;\n%s\n' "$1" | rds 2>/dev/null; then
    log "받이 통 DDL: binlog에 남기지 않음(sql_log_bin=0) → 정방향으로 넘어가지 않는다"
  else
    printf '%s\n' "$1" | rds
    record_ddl_gtids
  fi
}

# 정방향 재연결 전에(Azure에 원본이 지정되지 않은 상태에서) 기록한 받이 통 DDL GTID를 Azure에서 빈 거래로 처리한다
# 복제가 붙은 뒤에 건너뛰면 이미 받아 둔 relay log에서 다시 실행하려다 멈춘다(2026-12-19 시험에서 확인)
azure_skip() {
  [ -s "$SKIP_FILE" ] || { echo "건너뛸 GTID 없음 ($SKIP_FILE)"; return 0; }
  [ -z "$(echo 'SHOW REPLICA STATUS' | az_sql | head -1)" ] || die "Azure에 이미 원본이 지정돼 있다. mysql-replication-stop.sh 로 지운 뒤 건너뛴다(relay log에 남은 거래는 건너뛰지 못한다)"
  local ag g todo=""
  ag=$(az_gtid)
  while read -r g; do
    [ -n "$g" ] || continue
    [ "$(printf "SELECT GTID_SUBSET('%s', '%s')" "$g" "$(q "$ag")" | rds)" = 1 ] && { echo "이미 Azure에 있음: $g"; continue; }
    todo="$todo $g"
  done < "$SKIP_FILE"
  [ -n "$todo" ] || { echo "건너뛸 GTID 없음 (모두 Azure에 있음)"; return 0; }
  echo "Azure에서 건너뛸 받이 통 DDL:$todo"
  confirm "이 거래들을 Azure에서 빈 거래로 처리한다(실행하지 않는다)."
  for g in $todo; do printf "CALL mysql.az_replication_skip_gtid_transaction('%s');\n" "$g" | az_sql >/dev/null; log "azure-skip: $g"; done
  echo "Azure gtid_executed: $(az_gtid)"
  mv "$SKIP_FILE" "$SKIP_FILE.done-$(date -u +%Y%m%dT%H%M%SZ)"
}

case "${1:-}" in
  azure-skip) azure_skip ;;
  az-sql) az_sql ;;
  az-path) if kubectl --context "$KCTX_AZURE" -n "$NS" --request-timeout=10s get pod mysql-toolbox >/dev/null 2>&1; then echo aks; else echo eks; fi ;;   # 표준 입력의 SQL을 Azure MySQL에서 실행 (시험 · 확인용)
  rds-sql) rds ;;
  seed) seed ;;
  skip-session) skip_session; status ;;   # 받이 통 세션 1032 · 1062 를 건너뛰고 복제를 이어 간다          # 받이 통에 RDS 세션 행 복사(1032 행 없음으로 멈췄을 때)
  restart) printf 'CALL mysql.rds_start_replication;\n' | rds >/dev/null; sleep 5; status ;;   # RDS 복제 다시 시작     # 표준 입력의 SQL을 RDS에서 실행
  check) check ;; prepare) prepare ;; attach) attach ;; status) status ;; detach) detach ;; cleanup) cleanup ;;
  *) sed -n '2,9p' "$0"; exit 2 ;;
esac
