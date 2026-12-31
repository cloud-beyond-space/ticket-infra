#!/usr/bin/env bash
# RPO 근거 테스트 1(부하 중 복제 지연) 한 회차를 처음부터 끝까지 돌린다
#   bash dr/rpo-test/run-t1.sh <회차 이름>          예) bash dr/rpo-test/run-t1.sh t1b
#   bash dr/rpo-test/run-t1.sh summary <회차 이름>  이미 끝난 회차의 요약만 다시 본다
# 결과: ~/dr-work/rpo-test/<이름>-*.txt|log|json  (저장소 밖. 커밋하지 않는다)
# 전제: k6 파드(load-test/k6)에 booking_flow.js · accounts.csv, rds-toolbox up, dr-azure Key Vault 허용 IP
set -u
REPO=${REPO:-$HOME/ticket-infra/ticket-infra}
D=$HOME/dr-work/rpo-test
K6="kubectl --context dr-aws -n load-test exec k6 --"

summary() {
  local n=$1
  echo "== $n 요약 ($(cat "$D/$n-start.txt" 2>/dev/null) ~ $(cat "$D/$n-end.txt" 2>/dev/null))"
  awk '$2!=""{c++; s+=$2; if($2>m)m=$2} END{if(c) printf "복제 지연(Seconds_Behind_Source): 샘플 %d, 평균 %.2f초, 최대 %d초\n", c, s/c, m}' "$D/$n-lag.txt"
  [ -s "$D/$n-azure-lag.txt" ] && awk 'NR>2{if($NF>m)m=$NF} END{print "Azure 지표 replication_lag 1분 최대의 최댓값:", m, "초"}' "$D/$n-azure-lag.txt"
  echo "-- heartbeat 기록 마지막"; tail -8 "$D/$n-hb.txt"
  echo "-- k6"; grep -E 'booked|unexpected|http_reqs|dropped_iterations|seat_taken|sold_out|http_req_duration\{phase:main\}|p\(95\)' "$D/$n-k6.log" | head -12
}

[ "${1:-}" = summary ] && { summary "${2:?회차 이름}"; exit 0; }
N=${1:?회차 이름 (예: t1b)}
mkdir -p "$D"; cd "$REPO" || { echo "저장소 경로 확인: $REPO"; exit 1; }
# 환경마다 다른 값은 dr/check/dr-check.env 에서 읽는다(저장소에 올리지 않는 파일)
[ -f dr/check/dr-check.env ] && { set -a; . dr/check/dr-check.env; set +a; }
RG=${AZURE_RG:?dr-check.env 의 AZURE_RG}
SERVER=${AZURE_MYSQL_NAME:?dr-check.env 의 AZURE_MYSQL_NAME}
[ -e "$D/$N-k6.log" ] && { echo "$N 결과가 이미 있다. 다른 이름을 쓴다"; exit 1; }

echo "기록 시작 (복제 지연 5초, heartbeat 15초)"
( while true; do echo "$(date -u +%T) $(echo 'SHOW REPLICA STATUS\G' | AZ_SQL_RAW=1 bash dr/rds/failback-rds.sh az-sql 2>/dev/null | awk -F': ' '/Seconds_Behind_Source/{print $2}')"; sleep 5; done > "$D/$N-lag.txt" ) &
L1=$!
( while true; do date -u +%T; bash dr/probe/probe.sh status 2>&1; sleep 15; done > "$D/$N-hb.txt" ) &
L2=$!
stop_loops() { pkill -P $L1 2>/dev/null; pkill -P $L2 2>/dev/null; kill $L1 $L2 2>/dev/null; }
trap stop_loops EXIT INT TERM
sleep 10

date -u +%FT%TZ > "$D/$N-start.txt"
echo "부하 시작 $(cat "$D/$N-start.txt") — 약 10분 30초. 진행은 다른 탭에서: tail -f $D/$N-lag.txt"
$K6 sh -c "cd /home/k6 && k6 run -e BASE_URL=http://backend.ticketing.svc:8080 -e PERF_IDS=${PERF_IDS:?테스트할 공연 ID (예: 109,110)} -e RATE=10 -e VUS=40 -e DURATION=10m -e ACCOUNTS_FILE=accounts.csv --summary-export=$N.json booking_flow.js" > "$D/$N-k6.log" 2>&1
date -u +%FT%TZ > "$D/$N-end.txt"
sleep 15; stop_loops

kubectl --context dr-aws -n load-test cp "k6:/home/k6/$N.json" "$D/$N.json" 2>/dev/null
az monitor metrics list --resource "$(az mysql flexible-server show -g $RG -n $SERVER --query id -o tsv)" \
  --metric replication_lag --start-time "$(cat "$D/$N-start.txt")" --end-time "$(cat "$D/$N-end.txt")" \
  --interval PT1M --aggregation Maximum -o table > "$D/$N-azure-lag.txt" 2>&1
summary "$N"
