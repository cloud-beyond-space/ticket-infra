#!/usr/bin/env bash
# DR 판단 스크립트 공통 함수. 운영자 PC(서울 밖)에서 실행한다. 읽기만 하고 아무것도 바꾸지 않는다.
# macOS 기본 bash 3.2에서도 동작하게 작성했다.
set -u

DR_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${DR_ENV_FILE:-$DR_DIR/dr-check.env}"
# shellcheck disable=SC1090
[ -f "$ENV_FILE" ] && . "$ENV_FILE"

: "${AWS_REGION:=ap-northeast-2}"
: "${TIMEOUT:=5}"
: "${KUBE_TIMEOUT:=10}"          # kubectl 제한 시간(초). 로그인 토큰을 받는 시간도 들어가서 TIMEOUT 보다 길게 둔다
: "${METRIC_NAMESPACE:=DR/Test}"
: "${METRIC_REGION:=ap-northeast-2}"   # dr-monitor 가 지표를 올리는 리전. EKS(dr-monitor.yaml)는 ap-northeast-2, AKS(dr-monitor-aks.yaml)는 us-east-1
: "${KCTX_AWS:=dr-aws}"
: "${KCTX_AZURE:=dr-azure}"
: "${STRATEGY:=warm}"            # warm | pilot | backup
case "$STRATEGY" in warm|pilot|backup) ;; *) echo "STRATEGY는 warm / pilot / backup 중 하나여야 함: $STRATEGY" >&2; exit 2 ;; esac
: "${RESULT_FILE:=$(mktemp -t drcheck.XXXXXX)}"
export RESULT_FILE

now_utc() { date -u +%Y-%m-%dT%H:%M:%SZ; }

# N분 전 UTC (macOS date / GNU date 모두 지원)
ago_utc() {
  date -u -v-"$1"M +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d "$1 minutes ago" +%Y-%m-%dT%H:%M:%SZ
}

# 결과 한 줄: result <OK|WARN|FAIL|INFO|SKIP> <항목> <설명>
result() {
  printf '%-5s %-34s %s\n' "$1" "$2" "$3"
  printf '%s\t%s\t%s\t%s\n' "$(now_utc)" "$1" "$2" "$3" >> "$RESULT_FILE"
}

section() { echo; echo "== $*"; }

# 이 스크립트에서 특정 접두어 항목 중 상태가 몇 개인지: count_status <접두어> <상태>
count_status() { awk -F'\t' -v p="$1" -v s="$2" 'index($3,p)==1 && $2==s {n++} END{print n+0}' "$RESULT_FILE"; }

aws_q() { aws --cli-connect-timeout "$TIMEOUT" --cli-read-timeout "$TIMEOUT" "$@" 2>/dev/null; }

kq() { local ctx="$1"; shift; kubectl --context "$ctx" --request-timeout="${KUBE_TIMEOUT}s" "$@" 2>/dev/null; }

# HTTP 상태 코드 (연결 실패는 000)
http_code() {
  local c
  c="$(curl -s -o /dev/null -w '%{http_code}' --max-time "$TIMEOUT" "$1" 2>/dev/null)"
  echo "${c:-000}"
}

# Azure 입구(App Gateway)는 기본 주소가 없다. 서비스 이름을 App Gateway IP로 직접 붙여 부른다
#   AZURE_RESOLVE="ticket.example.com:443:20.41.107.87" 이면 curl --resolve 로 접속
http_code_azure() {
  local c
  if [ -n "${AZURE_RESOLVE:-}" ]; then
    c="$(curl -s -o /dev/null -w '%{http_code}' --max-time "$TIMEOUT" --resolve "$AZURE_RESOLVE" "$1" 2>/dev/null)"
  else
    c="$(curl -s -o /dev/null -w '%{http_code}' --max-time "$TIMEOUT" "$1" 2>/dev/null)"
  fi
  echo "${c:-000}"
}

http_body() { curl -s --max-time "$TIMEOUT" "$1" 2>/dev/null; }

# Route 53 헬스 체커 중 Success 비율(%). 조회 실패는 -1
hc_healthy_pct() {
  local out total ok
  out="$(aws_q route53 get-health-check-status --region us-east-1 --health-check-id "$1" \
          --query 'HealthCheckObservations[].StatusReport.Status' --output text | tr '\t' '\n' | grep .)"
  total="$(printf '%s\n' "$out" | grep -c .)"
  [ -z "$out" ] && { echo -1; return; }
  ok="$(printf '%s\n' "$out" | grep -c '^Success')"
  echo $(( ok * 100 / total ))
}

# DR/Test 사용자 지정 지표의 최근 값 (최근 N분, 기본 5분). 없으면 빈 문자열
cw_latest() {
  aws_q cloudwatch get-metric-statistics --region "$METRIC_REGION" --namespace "$METRIC_NAMESPACE" \
    --metric-name "$1" --start-time "$(ago_utc "${2:-5}")" --end-time "$(now_utc)" \
    --period 60 --statistics Maximum --output json |
  python3 -c 'import json,sys
try:
    d=sorted(json.load(sys.stdin)["Datapoints"], key=lambda x:x["Timestamp"])
    print(d[-1]["Maximum"] if d else "")
except Exception:
    print("")' 2>/dev/null
}

# 숫자 비교: le a b  (a <= b 이면 참)
le() { awk -v a="$1" -v b="$2" 'BEGIN{exit !(a+0<=b+0)}'; }

# 감시 작업 지표가 없을 때 Azure MySQL 복제 상태를 직접 본다 (AKS의 mysql-toolbox 파드 경유, 읽기만 함)
# 출력: Replica_IO_Running=Yes / Replica_SQL_Running=Yes / Seconds_Behind_Source=0 (복제 설정이 없거나 실패하면 빈 출력)
# 관리자 비밀번호는 파드에 마운트된 파일에서 읽어 이 PC를 거치지 않는다
azure_replica_direct() {
  local host="${AZURE_MYSQL_HOST:-}"
  [ -n "$host" ] || host="$(az mysql flexible-server show -g "${AZURE_RG:-}" -n "${AZURE_MYSQL_NAME:-}" \
    --query fullyQualifiedDomainName -o tsv 2>/dev/null)"
  [ -n "$host" ] || return 0
  kubectl --context "$KCTX_AZURE" --request-timeout=20s exec -i -n "${TOOLBOX_NS:-ticketing}" "${TOOLBOX_POD:-mysql-toolbox}" -- bash -c '
    set -eu; umask 077; f=$(mktemp); trap "rm -f $f" EXIT
    p=$(cat /mnt/secrets/mysql-admin-password); p=${p//\\/\\\\}; p=${p//\"/\\\"}
    printf "[client]\nhost=%s\nport=3306\nuser=%s\npassword=\"%s\"\nssl-mode=REQUIRED\nconnect-timeout=5\n" "$1" "$2" "$p" > "$f"
    mysql --defaults-extra-file="$f" -e "SHOW REPLICA STATUS\G"
  ' _ "$host" "${AZURE_MYSQL_ADMIN:-mysqladmin}" 2>/dev/null |
    awk -F': ' '/^ *(Replica_IO_Running|Replica_SQL_Running|Seconds_Behind_Source):/ {gsub(/^ +/,"",$1); print $1"="$2}'
  # AKS 가 없으면(파일럿 · 백업 평소) EKS rds-toolbox → VPN 경로로 같은 조회
  if ! kubectl --context "$KCTX_AZURE" --request-timeout=10s get pod -n "${TOOLBOX_NS:-ticketing}" "${TOOLBOX_POD:-mysql-toolbox}" >/dev/null 2>&1; then
    echo 'SHOW REPLICA STATUS\G' | AZ_SQL_RAW=1 bash "$(dirname "${BASH_SOURCE[0]}")/../rds/failback-rds.sh" az-sql 2>/dev/null |
      awk -F': ' '/^ *(Replica_IO_Running|Replica_SQL_Running|Seconds_Behind_Source):/ {gsub(/^ +/,"",$1); print $1"="$2}'
  fi
}
