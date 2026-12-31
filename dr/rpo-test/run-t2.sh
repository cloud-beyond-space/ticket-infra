#!/usr/bin/env bash
# RPO 근거 테스트 2(부하 중 ALB · DB · 복제 통로 동시 차단 → Azure DB 승격 → 잃은 양 측정 → 원상 복구) 한 회차
#   bash dr/rpo-test/run-t2.sh <회차 이름>     예) bash dr/rpo-test/run-t2.sh t2a
# 순서
#   1. 사전 확인(복제 Yes/Yes, NACL 93번 비어 있음, k6 · rds-toolbox 파드, CA 번들) 후 yes 확인
#   2. k6 booking_flow 10분 시작, CUT_AT초(기본 360) 뒤에 inject.sh apply + NACL 93(Azure MySQL → RDS 3306 거부)를 동시에 = T0
#   3. Azure DB만 승격(mysql-replication-stop.sh). DNS · 앱 전환은 하지 않는다
#   4. RPO(probe.sh rpo T0), Azure 쪽 gtid · 예매 MAX(id) · heartbeat MAX(ts) 기록
#   5. k6가 끝나면 dr-probe 0 → 차단 해제 → RDS에서 T0 전에 있었는데 Azure에 없는 예매 · heartbeat 수, GTID 차이
#   6. 원본 다시 지정(SKIP_GTID_RESET=1)으로 Azure가 따라잡게 하고 dr-probe 1
# 중간에 실패하거나 Ctrl+C 하면 차단(NACL 93, inject 규칙)은 자동으로 푼다. 복제 재연결은 출력 안내대로 직접 한다
# 결과: ~/dr-work/rpo-test/<이름>-*  (저장소 밖. 커밋하지 않는다)
set -u
N=${1:?회차 이름 (예: t2a)}
REPO=${REPO:-$HOME/ticket-infra/ticket-infra}
D=$HOME/dr-work/rpo-test
REPL_CIDR=172.16.20.0/28
CUT_AT=${CUT_AT:-360}
CA=$HOME/dr-work/ap-northeast-2-bundle.pem
SCRIPTS=azure/core/modules/data/scripts
K6="kubectl --context dr-aws -n load-test exec k6 --"

mkdir -p "$D"; cd "$REPO" || { echo "저장소 경로 확인: $REPO"; exit 1; }
# 환경마다 다른 값은 dr/check/dr-check.env 에서 읽는다(저장소에 올리지 않는 파일)
[ -f dr/check/dr-check.env ] && { set -a; . dr/check/dr-check.env; set +a; }
RG=${AZURE_RG:?dr-check.env 의 AZURE_RG}
SERVER=${AZURE_MYSQL_NAME:?dr-check.env 의 AZURE_MYSQL_NAME}
. dr/nacl-lib.sh
NACL=$(nacl_of db) || { echo "DB 서브넷의 NACL 을 찾지 못했다"; exit 1; }   # 93 · 94 는 둘 다 → RDS 3306 이라 db 서브넷 쪽에 넣는다
RDS_HOST=${RDS_HOST:?dr-check.env 의 RDS_HOST}
BASH44=${BASH44:-$(command -v bash)}
[ -e "$D/$N-k6.log" ] && { echo "$N 결과가 이미 있다. 다른 이름을 쓴다"; exit 1; }
log() { echo "$(date -u +%T) $*" | tee -a "$D/$N-steps.txt"; }
azsql() { bash dr/rds/failback-rds.sh az-sql 2>/dev/null; }
rdssql() { ./dr/rds/rds-toolbox.sh sql -N -B 2>/dev/null; }
nacl93() { aws ec2 describe-network-acls --network-acl-ids "$NACL" --query 'NetworkAcls[0].Entries[?(RuleNumber==`93`||RuleNumber==`94`)&&Egress==`false`]' --output text; }
APP_CIDR=10.0.10.0/23
gtid_count() {  # 표준 입력의 GTID 집합에서 RDS 쪽(RDS_UUID) 거래 수
  python3 -c 'import sys, os
s=sys.stdin.read().replace("\\n","").replace("\n","").strip(); n=0
for part in s.split(","):
    part=part.strip()
    if not part.startswith(os.environ["RDS_UUID"]): continue
    for r in part.split(":")[1:]:
        a,_,b=r.partition("-"); n+=int(b or a)-int(a)+1
print(n)'; }

# RDS 자신의 GTID 접두어(server_uuid). dr-check.env 에 RDS_UUID 를 넣으면 조회하지 않는다
RDS_UUID=${RDS_UUID:-$(echo "SELECT @@server_uuid" | rdssql | tr -d "\r")}
export RDS_UUID

echo "== 사전 확인"
rs=$(echo 'SHOW REPLICA STATUS\G' | AZ_SQL_RAW=1 bash dr/rds/failback-rds.sh az-sql 2>/dev/null)
echo "$rs" | grep -qE 'Replica_IO_Running: Yes' && echo "$rs" | grep -qE 'Replica_SQL_Running: Yes' \
  || { echo "Azure 복제가 Yes/Yes 가 아니다. 먼저 복제를 정상으로 만든다"; echo "$rs" | grep -E 'Running|Last_.*Error:'; exit 1; }
[ -z "$(nacl93)" ] || { echo "NACL $NACL 에 93 · 94번 규칙이 이미 있다. 지운 뒤 다시"; exit 1; }
kubectl --context dr-aws -n load-test get pod k6 >/dev/null 2>&1 || { echo "k6 파드가 없다"; exit 1; }
kubectl --context dr-aws -n ticketing get pod rds-toolbox >/dev/null 2>&1 || { echo "rds-toolbox 가 없다 (./dr/rds/rds-toolbox.sh up)"; exit 1; }
[ -r "$CA" ] || { echo "RDS CA 번들이 없다: $CA"; exit 1; }
[ -x "$BASH44" ] || { echo "bash 4.4+ 필요: $BASH44"; exit 1; }
echo "OK  복제 Yes/Yes, NACL 93 비어 있음, k6 · rds-toolbox 있음"
echo
echo "테스트 2는 약 ${CUT_AT}초 뒤 ALB · RDS · 복제 통로를 실제로 막는다(서비스 중단 약 5분)."
read -r -p "팀에 알렸고 진행하려면 yes: " ans; [ "$ans" = yes ] || { echo "취소"; exit 1; }

cut=0; released=0; HB=""
release_all() {
  log "차단 해제"
  YES=1 bash dr/inject.sh release > "$D/$N-release.txt" 2>&1 || cat "$D/$N-release.txt"
  for r in 93 94; do aws ec2 delete-network-acl-entry --network-acl-id "$NACL" --ingress --rule-number $r 2>/dev/null; done
  released=1
}
cleanup() {
  [ -n "$HB" ] && { pkill -P "$HB" 2>/dev/null; kill "$HB" 2>/dev/null; }
  if [ "$cut" = 1 ] && [ "$released" = 0 ]; then
    log "중단됨 → 비상 해제"; release_all; bash dr/probe/probe.sh start >/dev/null 2>&1
    echo "복제 재연결은 직접 한다: 이 스크립트 6번과 같은 명령(SKIP_GTID_RESET=1)"
  fi
}
trap cleanup EXIT; trap 'exit 130' INT TERM

( while true; do date -u +%T; bash dr/probe/probe.sh status 2>&1; sleep 15; done > "$D/$N-hb.txt" ) & HB=$!

date -u +%FT%TZ > "$D/$N-start.txt"
log "k6 시작 (10분). ${CUT_AT}초 뒤 차단"
$K6 sh -c "cd /home/k6 && k6 run -e BASE_URL=http://backend.ticketing.svc:8080 -e PERF_IDS=${PERF_IDS:?테스트할 공연 ID (예: 109,110)} -e RATE=10 -e VUS=40 -e DURATION=10m -e ACCOUNTS_FILE=accounts.csv --summary-export=$N.json booking_flow.js" > "$D/$N-k6.log" 2>&1 &
K6PID=$!
sleep "$CUT_AT"

# 복제 통로(93)와 앱 → RDS(94)를 같은 순간에 막는다(두 호출을 동시에). inject.sh 는 규칙을 하나씩 넣어 수 초 걸리므로 ALB 차단용으로 그 뒤에 부른다
T0=$(date -u +%FT%TZ); echo "$T0" > "$D/$N-T0.txt"; cut=1
aws ec2 create-network-acl-entry --network-acl-id "$NACL" --ingress --rule-number 93 --protocol tcp --port-range From=3306,To=3306 --cidr-block "$REPL_CIDR" --rule-action deny & P1=$!
aws ec2 create-network-acl-entry --network-acl-id "$NACL" --ingress --rule-number 94 --protocol tcp --port-range From=3306,To=3306 --cidr-block "$APP_CIDR" --rule-action deny & P2=$!
wait "$P1" && wait "$P2" || { echo "NACL 규칙 추가 실패"; exit 1; }
log "T0=$T0 복제 통로 · 앱→RDS 차단 완료 (NACL 93 · 94)"
YES=1 bash dr/inject.sh apply > "$D/$N-inject.txt" 2>&1 || { cat "$D/$N-inject.txt"; exit 1; }
log "ALB 차단 완료 (inject.sh)"

sleep 5
log "Azure DB 승격"
prev=$(kubectl config current-context)
kubectl config use-context dr-azure >/dev/null
RG=$RG SERVER=$SERVER KUBE_POD=mysql-toolbox YES=1 "$BASH44" "$SCRIPTS/mysql-replication-stop.sh" > "$D/$N-promote.txt" 2>&1 || { cat "$D/$N-promote.txt"; exit 1; }
kubectl config use-context "$prev" >/dev/null
A_GTID=$(echo 'SELECT REPLACE(@@global.gtid_executed, "\n", "")' | azsql | tail -1)
A_MAXID=$(echo 'SELECT IFNULL(MAX(id),0) FROM ticketing.reservations' | azsql | tail -1)
A_HB=$(echo "SELECT DATE_FORMAT(MAX(ts), '%Y-%m-%d %H:%i:%s.%f') FROM dr_probe.heartbeat" | azsql | tail -1)
log "Azure gtid=$A_GTID"; log "Azure 예매 MAX(id)=$A_MAXID, heartbeat MAX(ts)=$A_HB"
bash dr/probe/probe.sh rpo "$T0" | tee "$D/$N-rpo.txt" | tee -a "$D/$N-steps.txt"

log "k6 끝날 때까지 대기"
wait "$K6PID"; date -u +%FT%TZ > "$D/$N-end.txt"
kubectl --context dr-aws -n load-test cp "k6:/home/k6/$N.json" "$D/$N.json" 2>/dev/null

bash dr/probe/probe.sh stop >/dev/null
REL=$(date -u "+%Y-%m-%d %H:%M:%S")
release_all
sleep 10
T0S=${T0%Z}; T0S=${T0S/T/ }
B_GTID=$(echo 'SELECT REPLACE(@@global.gtid_executed, "\n", "")' | rdssql | tail -1)
# 차단 뒤 해제 전까지는 앱 쓰기가 막혀 있었으므로, 해제 시각 전에 RDS에만 있는 행 = 잃은 행
LOST_RES=$(echo "SELECT COUNT(*) FROM ticketing.reservations WHERE id > $A_MAXID AND created_at < '$REL'" | rdssql | tail -1)
LOST_HB=$(echo "SELECT COUNT(*) FROM dr_probe.heartbeat WHERE ts > '$A_HB' AND ts < '$REL'" | rdssql | tail -1)
LAST_RDS_HB=$(echo "SELECT DATE_FORMAT(MAX(ts), '%Y-%m-%d %H:%i:%s.%f') FROM dr_probe.heartbeat WHERE ts < '$REL'" | rdssql | tail -1)
log "RDS 마지막 heartbeat(차단 전)=$LAST_RDS_HB, Azure 마지막=$A_HB" 
GA=$(echo "$A_GTID" | gtid_count); GB=$(echo "$B_GTID" | gtid_count)
log "RDS gtid=$B_GTID"
log "잃은 예매(RDS에 있고 Azure에 없음)=$LOST_RES, 잃은 heartbeat=$LOST_HB, GTID 차이(RDS-Azure)=$((GB-GA))"

log "복제 다시 연결 (SKIP_GTID_RESET=1)"
SOURCE_PASSWORD=$(aws secretsmanager get-secret-value --secret-id ticketing/dr/replication --query SecretString --output text | python3 -c 'import json,sys;print(json.load(sys.stdin)["password"])')
export SOURCE_PASSWORD
prev=$(kubectl config current-context); kubectl config use-context dr-azure >/dev/null
( cd "$SCRIPTS" && RG=$RG SERVER=$SERVER KUBE_POD=mysql-toolbox SOURCE_HOST=$RDS_HOST SOURCE_USER=repl_azure \
  SOURCE_CA_FILE=$CA SKIP_GTID_RESET=1 YES=1 "$BASH44" ./mysql-replication-start.sh ) > "$D/$N-reattach.txt" 2>&1
unset SOURCE_PASSWORD
kubectl config use-context "$prev" >/dev/null
bash dr/probe/probe.sh start >/dev/null
sleep 30
echo 'SHOW REPLICA STATUS\G' | AZ_SQL_RAW=1 bash dr/rds/failback-rds.sh az-sql 2>/dev/null | grep -E 'Running:|Seconds_Behind|Last_SQL_Errno|Last_IO_Errno' | tee -a "$D/$N-steps.txt"
RO=$(echo 'SELECT @@global.read_only' | azsql | tail -1); log "Azure read_only=$RO (1이어야 평소)"

echo
echo "== $N 요약"
echo "T0 $T0"
cat "$D/$N-rpo.txt"
echo "잃은 예매 $LOST_RES 건, 잃은 heartbeat $LOST_HB 줄, GTID 차이 $((GB-GA)) (RDS 내부 거래 포함 가능)"
grep -E 'booked|unexpected\.|http_reqs\.' "$D/$N-k6.log" | head -4
echo "기록: $D/$N-*"
