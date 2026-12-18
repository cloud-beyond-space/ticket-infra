#!/usr/bin/env bash
# DR 전환·복귀 점검 공통 함수. 읽기·테스트만 하고 스위치는 바꾸지 않는다 (스위치 변경은 사람이 승인 후 실행).
# macOS 기본 bash 3.2에서도 동작하게 작성.
set -u

V_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${VERIFY_ENV_FILE:-$V_DIR/dr-verify.env}"
# shellcheck disable=SC1090
[ -f "$ENV_FILE" ] && . "$ENV_FILE"

: "${TIMEOUT:=5}"
: "${AWS_REGION:=ap-northeast-2}"
: "${APP_NS:=ticketing}"
: "${KCTX_AWS:=dr-aws}"
: "${KCTX_AZURE:=dr-azure}"
: "${DIAG_NS:=dr-diag}"
: "${DIAG_LABEL:=app=dr-diag}"
: "${STRATEGY:=warm}"
: "${HEALTH_PATH:=/healthz}"
# Azure 입구(App Gateway)는 기본 주소가 없다. 서비스 도메인을 App Gateway IP로 붙여 부른다 (판단 스크립트의 AZURE_RESOLVE와 같음)
AZ_CURL_ARGS=""
[ -n "${AZURE_RESOLVE:-}" ] && AZ_CURL_ARGS="--resolve $AZURE_RESOLVE"
: "${AZ_ENTRY_URL:=https://${SERVICE_DOMAIN:-x}}"
# 복귀 점검 중 AWS 시험 경로: 사용자 경로(CloudFront)와 겹치지 않는 ALB 원본 주소
: "${AWS_TEST_URL:=https://aws-origin.${SERVICE_DOMAIN#*.}}"
case "$STRATEGY" in warm|pilot|backup) ;; *) echo "STRATEGY는 warm / pilot / backup 중 하나: $STRATEGY" >&2; exit 2 ;; esac
: "${RESULT_FILE:=$(mktemp -t verify.XXXXXX)}"
export RESULT_FILE

now_utc() { date -u +%Y-%m-%dT%H:%M:%SZ; }
ms_ago()  { python3 -c "import time,sys;print(int((time.time()-int(sys.argv[1])*60)*1000))" "$1"; }

# result <OK|FAIL|PENDING|INFO> <항목> <설명>
result() {
  printf '%-7s %-30s %s\n' "$1" "$2" "$3"
  printf '%s\t%s\t%s\t%s\n' "$(now_utc)" "$1" "$2" "$3" >> "$RESULT_FILE"
}
section() { echo; echo "== $*"; }
count_status() { awk -F'\t' -v s="$1" '$2==s {n++} END{print n+0}' "$RESULT_FILE"; }

aws_q() { aws --cli-connect-timeout "$TIMEOUT" --cli-read-timeout "$TIMEOUT" "$@" 2>/dev/null; }
az_q()  { az "$@" 2>/dev/null; }
kq()    { local ctx="$1"; shift; kubectl --context "$ctx" --request-timeout="${TIMEOUT}s" "$@" 2>/dev/null; }

# HTTP 상태 코드 (연결 실패 000). 추가 curl 인자는 뒤에.
http_code() { local u="$1"; shift; local c; c="$(curl -s -o /dev/null -w '%{http_code}' --max-time "$TIMEOUT" "$@" "$u" 2>/dev/null)"; echo "${c:-000}"; }
http_body() { local u="$1"; shift; curl -s --max-time "$TIMEOUT" "$@" "$u" 2>/dev/null; }

# JSON에서 점(.)으로 구분한 경로의 값 꺼내기: json_get '<json>' 'data.token'
json_get() {
  printf '%s' "$1" | python3 -c '
import json,sys
try:
    d=json.load(sys.stdin)
    for k in sys.argv[1].split("."):
        d=d[int(k)] if isinstance(d,list) else d[k]
    print(d)
except Exception:
    print("")' "$2" 2>/dev/null
}

# Route 53 헬스 체커 중 Success 비율(%). 조회 실패 -1
hc_success_pct() {
  local out total ok
  out="$(aws_q route53 get-health-check-status --region us-east-1 --health-check-id "$1" \
          --query 'HealthCheckObservations[].StatusReport.Status' --output text | tr '\t' '\n' | grep .)"
  [ -z "$out" ] && { echo -1; return; }
  total="$(printf '%s\n' "$out" | grep -c .)"
  ok="$(printf '%s\n' "$out" | grep -c '^Success')"
  echo $(( ok * 100 / total ))
}

# Route 53 계산형(CALCULATED) 헬스 체크는 get-health-check-status 가 되지 않는다.
# CloudWatch us-east-1 HealthCheckStatus 최근 값으로 Success 비율처럼 돌려준다 (1.0 → 100, 0 → 0, 조회 실패 -1)
hc_metric_pct() {
  local st v
  st="$(date -u -v-5M +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d '5 minutes ago' +%Y-%m-%dT%H:%M:%SZ)"
  v="$(aws_q cloudwatch get-metric-statistics --region us-east-1 --namespace AWS/Route53 --metric-name HealthCheckStatus \
        --dimensions Name=HealthCheckId,Value="$1" --start-time "$st" --end-time "$(now_utc)" --period 60 --statistics Minimum \
        --query 'sort_by(Datapoints,&Timestamp)[-1].Minimum' --output text)"
  case "$v" in ""|None) echo -1 ;; *) awk -v x="$v" 'BEGIN{print int(x*100)}' ;; esac
}

# DB 조회: 클러스터 안의 mysql 클라이언트 파드에서 실행. db_q <aws|azure> "<SQL>"
# 비밀번호는 명령 인자로 넘기지 않는다 (PC의 프로세스 목록에 남음).
#   - *_PASS_FILE 이 있으면 파드에 마운트된 파일에서 읽는다 (Azure: mysql-toolbox 의 /mnt/secrets/mysql-admin-password)
#   - 없으면 *_PASS 환경 변수를 표준 입력으로 넘긴다
db_q() {
  local side="$1" sql="$2" ctx ns pod host user pass pfile
  if [ "$side" = "aws" ]; then ctx="$KCTX_AWS"; ns="${MYSQL_NS_AWS:-$APP_NS}"; pod="${MYSQL_POD_AWS:-}"; host="${RDS_HOST:-}"
    user="${RDS_USER:-}"; pass="${RDS_PASS:-}"; pfile="${RDS_PASS_FILE:-}"
  else ctx="$KCTX_AZURE"; ns="${MYSQL_NS_AZURE:-$APP_NS}"; pod="${MYSQL_POD_AZURE:-mysql-toolbox}"; host="${AZ_MYSQL_HOST:-}"
    user="${AZ_MYSQL_USER:-mysqladmin}"; pass="${AZ_MYSQL_PASS:-}"; pfile="${AZ_MYSQL_PASS_FILE:-}"; fi
  [ -z "$pod" ] || [ -z "$host" ] && return 1
  printf '%s' "$pass" | kubectl --context "$ctx" --request-timeout=20s exec -i -n "$ns" "$pod" -- bash -c '
    set -eu; umask 077; f=$(mktemp); trap "rm -f $f" EXIT
    if [ -n "$4" ]; then p=$(cat "$4"); else p=$(cat); fi
    p=${p//\\/\\\\}; p=${p//\"/\\\"}
    printf "[client]\nhost=%s\nport=3306\nuser=%s\npassword=\"%s\"\nssl-mode=REQUIRED\nconnect-timeout=5\n" "$1" "$2" "$p" > "$f"
    mysql --defaults-extra-file="$f" ${3:+-D "$3"} -N -B -e "$5"
  ' _ "$host" "$user" "${DB_NAME:-}" "$pfile" "$sql" 2>/dev/null
}

# 기본 NACL(서브넷 8개 공용)의 인바운드 거부 규칙 중 지정 포트의 CIDR. nacl_deny_cidrs "<JMESPath 포트 조건>"
# DB_SUBNET_IDS 가 있으면 그 서브넷의 NACL, 없으면 VPC_ID 의 기본 NACL
nacl_deny_cidrs() {
  local f
  if [ -n "${DB_SUBNET_IDS:-}" ]; then f="Name=association.subnet-id,Values=$DB_SUBNET_IDS"
  else f="Name=vpc-id,Values=${VPC_ID:-x} Name=default,Values=true"; fi
  # shellcheck disable=SC2086
  aws_q ec2 describe-network-acls --region "$AWS_REGION" --filters $f \
    --query "NetworkAcls[].Entries[?RuleAction==\`deny\` && Egress==\`false\` && ($1)].CidrBlock" --output text
}

# 서비스 도메인이 점검 화면인가. maint_check <항목> <설명 접두>
# Azure 경유(App Gateway 사용자 지정 502 오류 페이지, Blob) = 502, AWS 경유(CloudFront 오류 응답, S3) = 503
maint_check() {
  local c b
  c="$(http_code "https://${SERVICE_DOMAIN:-x}/")"; b="$(http_body "https://${SERVICE_DOMAIN:-x}/")"
  case " ${MAINT_CODES:-502 503} " in *" $c "*)
    if printf '%s' "$b" | grep -q "${MAINT_MARKER:-점검}"; then result OK "$1" "$2 $c + 점검 문구"; return; fi ;; esac
  result FAIL "$1" "$c (점검 페이지가 아님)"
}

# AWS 스위치(aws-allowed.txt) 4단계 확인. switch_check <접두어> <DENY|ALLOW>
switch_check() {
  local p="$1" want="$2" c body ps pc
  c="$(http_code "${SWITCH_URL:-}")"
  if [ "$c" = "200" ]; then result OK "$p S0.스위치 파일 읽힘" "200"
  else result FAIL "$p S0.스위치 파일 읽힘" "$c (Route 53도 못 읽음)"; fi

  body="$(http_body "${SWITCH_URL:-}" | tr -d '[:space:]')"
  if [ "$body" = "$want" ]; then result OK "$p S1.스위치 값" "$body"
  else result FAIL "$p S1.스위치 값" "${body:-읽기 실패} (기대 $want)"; fi

  ps="$(hc_success_pct "${HC_AWS_SWITCH:-x}")"; pc="$(hc_metric_pct "${HC_AWS_CALC:-x}")"
  if [ "$ps" -lt 0 ]; then result PENDING "$p S2.스위치 HC" "조회 실패"
  elif { [ "$want" = "DENY" ] && [ "$ps" -le 18 ]; } || { [ "$want" = "ALLOW" ] && [ "$ps" -gt 18 ]; }; then
       result OK "$p S2.스위치 HC" "Success ${ps}% (기대 $want)"
  else result FAIL "$p S2.스위치 HC" "Success ${ps}% (기대 $want)"; fi

  if [ "$pc" -lt 0 ]; then result PENDING "$p S3.AWS 계산 HC" "조회 실패"
  elif { [ "$want" = "DENY" ] && [ "$pc" -le 18 ]; } || { [ "$want" = "ALLOW" ] && [ "$pc" -gt 18 ]; }; then
       result OK "$p S3.AWS 계산 HC" "Success ${pc}% (기대 $want)"
  else result FAIL "$p S3.AWS 계산 HC" "Success ${pc}% (기대 $want)"; fi
}

# 첫 번째 Running 진단 파드 이름 (AZ 구분 없이)
diag_pod() { kq "$1" -n "$DIAG_NS" get pods -l "$DIAG_LABEL" --field-selector=status.phase=Running -o jsonpath='{.items[0].metadata.name}'; }

# 전략에 없는 항목인지: skip_if <전략...>  (현재 STRATEGY가 목록에 있으면 0)
skip_if() { local s; for s in "$@"; do [ "${STRATEGY:-warm}" = "$s" ] && return 0; done; return 1; }

# 서비스 연결: Service 주소 수 = Ready 파드 수
endpoints_check() {
  local p="$1" ctx="$2" svc addr nready
  for svc in ${APP_SERVICES:-backend frontend}; do
    addr="$(kq "$ctx" -n "$APP_NS" get endpoints "$svc" -o jsonpath='{.subsets[*].addresses[*].ip}' | wc -w | tr -d ' ')"
    nready="$(kq "$ctx" -n "$APP_NS" get endpoints "$svc" -o jsonpath='{.subsets[*].notReadyAddresses[*].ip}' | wc -w | tr -d ' ')"
    if [ "${addr:-0}" -ge 1 ] && [ "${nready:-0}" -eq 0 ]; then result OK "$p $svc" "주소 $addr, NotReady 0"
    else result FAIL "$p $svc" "주소 ${addr:-0}, NotReady ${nready:-0}"; fi
  done
}

# 파드가 서로 다른 Zone에 퍼져 있나. zone_spread <접두어> <ctx> <라벨셀렉터>
zone_spread() {
  local p="$1" ctx="$2" sel="$3" nodes z zones=""
  nodes="$(kq "$ctx" -n "$APP_NS" get pods -l "$sel" --field-selector=status.phase=Running -o jsonpath='{range .items[*]}{.spec.nodeName}{"\n"}{end}')"
  for n in $nodes; do
    z="$(kq "$ctx" get node "$n" -o jsonpath='{.metadata.labels.topology\.kubernetes\.io/zone}')"
    case " $zones " in *" $z "*) ;; *) zones="$zones $z" ;; esac
  done
  local cnt; cnt="$(echo $zones | wc -w | tr -d ' ')"
  if [ "$cnt" -ge 2 ]; then result OK "$p $sel" "Zone:$zones"
  else result FAIL "$p $sel" "Zone ${cnt}곳:${zones:- 없음}"; fi
}

# 테스트 예매 흐름: smoke_flow <접두어> <기본주소> <db side> [추가 curl 인자...]
smoke_flow() {
  local p="$1" base="$2" side="$3"; shift 3
  local hdr=() body token c bid st url
  [ $# -gt 0 ] && hdr=("$@")
  c="$(http_code "$base$HEALTH_PATH" ${hdr[@]+"${hdr[@]}"})"
  body="$(http_body "$base$HEALTH_PATH" ${hdr[@]+"${hdr[@]}"})"
  if [ "$c" = "200" ] && { [ -z "${HEALTH_EXPECT:-}" ] || printf '%s' "$body" | grep -q "$HEALTH_EXPECT"; }; then result OK "$p 1.$HEALTH_PATH" "200"
  else result FAIL "$p 1.$HEALTH_PATH" "$c"; return; fi
  if [ -z "${LOGIN_PATH:-}" ]; then result PENDING "$p 2~6.예매 흐름" "앱 API 미정 (LOGIN_PATH 비어 있음)"; return; fi

  body="$(curl -s --max-time "$TIMEOUT" ${hdr[@]+"${hdr[@]}"} -H 'Content-Type: application/json' -X POST \
          -d "${LOGIN_BODY:-}" "$base${LOGIN_PATH:-/api/auth/login}")"
  token="$(json_get "$body" "${TOKEN_JSON_PATH:-accessToken}")"
  if [ -n "$token" ]; then result OK "$p 2.로그인" "토큰 받음"; else result FAIL "$p 2.로그인" "토큰 없음"; return; fi
  local auth=(-H "Authorization: Bearer $token")

  body="$(curl -s --max-time "$TIMEOUT" ${hdr[@]+"${hdr[@]}"} "${auth[@]}" "$base${LIST_PATH:-/api/performances}")"
  if [ -n "$body" ] && [ "$body" != "[]" ]; then result OK "$p 3.공연 조회" "목록 있음"
  else result FAIL "$p 3.공연 조회" "빈 목록 또는 오류"; return; fi

  body="$(curl -s -w '\n%{http_code}' --max-time "$TIMEOUT" ${hdr[@]+"${hdr[@]}"} "${auth[@]}" -H 'Content-Type: application/json' \
          -X POST -d "${BOOK_BODY:-}" "$base${BOOK_PATH:-/api/reservations}")"
  c="$(printf '%s' "$body" | tail -n1)"; body="$(printf '%s' "$body" | sed '$d')"
  bid="$(json_get "$body" "${BOOK_ID_JSON_PATH:-id}")"
  case "$c" in 200|201) [ -n "$bid" ] && result OK "$p 4.테스트 예매" "$c, 예매 ID $bid" || { result FAIL "$p 4.테스트 예매" "$c, 예매 ID 없음"; return; } ;;
    409) result FAIL "$p 4.테스트 예매" "409 (지난 테스트 예매 정리 후 재시도)"; return ;;
    *)   result FAIL "$p 4.테스트 예매" "$c"; return ;; esac

  st="$(db_q "$side" "${SQL_BOOKING_STATUS:-SELECT status FROM reservation WHERE id=}'$bid'")"
  if [ "$st" = "${STATUS_CONFIRMED:-CONFIRMED}" ]; then result OK "$p 5.DB 예매 확인" "$st"
  else result FAIL "$p 5.DB 예매 확인" "${st:-조회 실패}"; fi

  url="$base${CANCEL_PATH_PREFIX:-/api/reservations/}$bid${CANCEL_PATH_SUFFIX:-}"
  c="$(http_code "$url" ${hdr[@]+"${hdr[@]}"} "${auth[@]}" -X "${CANCEL_METHOD:-DELETE}")"
  st="$(db_q "$side" "${SQL_BOOKING_STATUS:-SELECT status FROM reservation WHERE id=}'$bid'")"
  if [ "${c#2}" != "$c" ] && [ "$st" = "${STATUS_CANCELED:-CANCELED}" ]; then result OK "$p 6.취소" "$c, DB $st"
  else result FAIL "$p 6.취소" "$c, DB ${st:-조회 실패}"; fi
}

# 응답 시간: p95_check <접두어> <URL> [curl 인자...]
p95_check() {
  local p="$1" url="$2"; shift 2
  local n="${P95_COUNT:-20}" i t c times="" err=0
  for i in $(seq 1 "$n"); do
    out="$(curl -s -o /dev/null -w '%{http_code} %{time_total}' --max-time "$TIMEOUT" "$@" "$url" 2>/dev/null)"
    c="${out%% *}"; t="${out##* }"
    case "$c" in 5*|000|"") err=$((err+1)) ;; esac
    times="$times $t"
  done
  local p95; p95="$(python3 -c "import sys;v=sorted(float(x) for x in sys.argv[1:] if x);print(v[max(0,int(len(v)*0.95)-1)] if v else -1)" $times)"
  if python3 -c "import sys;sys.exit(0 if 0<=float(sys.argv[1])<=float(sys.argv[2]) else 1)" "$p95" "${P95_LIMIT_SEC:-1.0}" && [ "$err" -eq 0 ]; then
    result OK "$p 응답 시간" "p95 ${p95}s, 5xx·연결실패 0 / ${n}회"
  else result FAIL "$p 응답 시간" "p95 ${p95}s (기준 ${P95_LIMIT_SEC:-1.0}s), 5xx·연결실패 ${err}회"; fi
}

# 최종 판정 출력
verdict() {
  local f pd; f="$(count_status FAIL)"; pd="$(count_status PENDING)"
  section "판정 ($1)"
  if [ "$f" -gt 0 ]; then echo "FAIL ${f}건 → $2 하지 않음"
    awk -F'\t' '$2=="FAIL"{printf "  - %s: %s\n",$3,$4}' "$RESULT_FILE"
  elif [ "$pd" -gt 0 ]; then echo "PENDING ${pd}건 → 사람이 확인한 뒤 $2 여부 결정"
    awk -F'\t' '$2=="PENDING"{printf "  - %s: %s\n",$3,$4}' "$RESULT_FILE"
  else echo "전부 OK → $2 가능 (승인 후 실행)"; fi
  echo "기록: $RESULT_FILE"
}

start_log() {
  mkdir -p "$V_DIR/verify-logs"
  local ts; ts="$(date -u +%Y%m%dT%H%M%SZ)"
  RESULT_FILE="$V_DIR/verify-logs/$1-$ts.tsv"; : > "$RESULT_FILE"; export RESULT_FILE
  LOG_FILE="$V_DIR/verify-logs/$1-$ts.log"; export LOG_FILE
}
