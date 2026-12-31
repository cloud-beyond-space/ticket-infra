#!/usr/bin/env bash
# DR 감시 작업(dr-monitor) 설치 · 확인. 무엇을 올리는지는 dr/monitor/dr-monitor.yaml 머리말에 있다
#
#   ./dr/monitor/monitor.sh setup      Azure MySQL 에 읽기 전용 계정 dr_monitor 를 만들고 EKS 에 dr-monitor 를 띄운다 (한 번)
#   ./dr/monitor/monitor.sh status     파드 상태, 로그 끝, CloudWatch 에 올라온 최근 값
#   ./dr/monitor/monitor.sh stop|start EKS dr-monitor 를 0 / 1 로
#   ./dr/monitor/monitor.sh remove     EKS 의 Deployment · Secret 을 지운다. DROP_ACCOUNT=1 이면 Azure 계정도 (Secrets Manager 비밀번호는 남긴다)
#
# AKS 판 (B안: AKS 에서 재서 us-east-1 에 올린다, dr/monitor/dr-monitor-aks.yaml)
#   MONITOR_TARGET=aks ./dr/monitor/monitor.sh setup    (IAM 역할은 aws/55-dr-control-plane monitor_enabled 로 먼저 만든다)
#   MONITOR_TARGET=aks ./dr/monitor/monitor.sh status|stop|start|remove
#   - 컨텍스트 dr-azure, 네임스페이스 dr-diag(매니페스트가 만든다), 지표 리전 us-east-1
#   - DB 접속은 Azure MySQL FQDN + ssl-mode=VERIFY_IDENTITY (AKS_SSL_MODE 로 바꿀 수 있다)
#   - Azure 계정 dr_monitor 와 비밀번호(Secrets Manager)는 EKS 판과 같이 쓴다. 옮기는 동안 둘 다 떠 있어도 된다
#   - 순서: AKS setup → us-east-1 지표 확인 → dr-check.env METRIC_REGION=us-east-1 → EKS 판 remove
#
# 계정: Azure MySQL 사용자 dr_monitor (REPLICATION CLIENT, dr_probe.* SELECT 만). 비밀번호는 Secrets Manager ticketing/dr/monitor
#       화면 · 인자에 남기지 않는다. Secrets Manager → 표준 입력 → (Azure SQL, 쿠버네티스 Secret)
# 전제
#   - aws/30-compute apply (ServiceAccount dr-monitor ↔ IAM 역할). 없으면 지표 올리기가 AccessDenied 로 실패한다
#   - dr/probe/probe.sh setup (dr_probe.heartbeat 가 Azure 까지 복제되고 있다)
#   - Azure SQL 경로: AKS mysql-toolbox 또는 EKS rds-toolbox (failback-rds.sh az-sql), Key Vault 허용 IP
#   - aws/15-vpn 의 앱 서브넷 → Azure 경로 (EKS 파드가 Azure MySQL 사설 IP 에 닿는다)
#
# 계정 DDL 과 복제
#   - Azure 에서 sql_log_bin=0 으로 만든다. Azure 의 binlog 에 남으면 복귀 때 역방향 복제로 RDS 까지 넘어간다
#   - 평소 Azure 는 read_only ON 이다. 관리자 계정도 계정을 만들 수 없다. 이때는 RO_TOGGLE=1 을 줘야 진행한다:
#     read_only OFF → 계정 DDL → read_only ON (몇 초). 그동안 Azure backend 가 쓸 수 있으므로 사용자가 AWS 에 있을 때만 한다
#     전환해서 Azure 가 주 DB 인 동안(read_only OFF)에는 그냥 된다
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
[ -f "$ROOT/dr/check/dr-check.env" ] && . "$ROOT/dr/check/dr-check.env"
KCTX_AWS=${KCTX_AWS:-dr-aws}; KCTX_AZURE=${KCTX_AZURE:-dr-azure}; NS=dr-diag; REGION=${AWS_REGION:-ap-northeast-2}
TARGET=${MONITOR_TARGET:-eks}
case "$TARGET" in eks|aks) ;; *) echo "MONITOR_TARGET 은 eks 또는 aks" >&2; exit 2 ;; esac
AZ_RG=${AZ_RG:-OverTheUniverse-TicketService-dev-rg-core}
AZ_SERVER=${AZ_SERVER:-otuticket-dev-uhyw-mysql}
SECRET_ID=${MONITOR_SECRET_ID:-ticketing/dr/monitor}
METRIC_NAMESPACE=${METRIC_NAMESPACE:-DR/Test}; METRIC_REGION=${METRIC_REGION:-ap-northeast-2}
if [ "$TARGET" = aks ]; then
  KCTX=$KCTX_AZURE; MANIFEST="$ROOT/dr/monitor/dr-monitor-aks.yaml"; METRIC_REGION=${MONITOR_METRIC_REGION:-us-east-1}
else
  KCTX=$KCTX_AWS; MANIFEST="$ROOT/dr/monitor/dr-monitor.yaml"
fi
FB="$ROOT/dr/rds/failback-rds.sh"
k() { kubectl --context "$KCTX" -n "$NS" --request-timeout=15s "$@"; }
die() { echo "중단: $*" >&2; exit 1; }
azsql() { bash "$FB" az-sql; }
mask() { sed -E "s/(IDENTIFIED BY|near) .*/\\1 (가림)/"; }
pw() { aws secretsmanager get-secret-value --region "$REGION" --secret-id "$SECRET_ID" --query SecretString --output text | tr -d '\r\n'; }
ro_now() { az mysql flexible-server parameter show -g "$AZ_RG" -s "$AZ_SERVER" -n read_only --query value -o tsv 2>/dev/null | tr -d '\r'; }
ro_set() { az mysql flexible-server parameter set -g "$AZ_RG" -s "$AZ_SERVER" -n read_only --value "$1" -o none; }
az_ip() {
  [ -n "${AZ_MYSQL_IP:-}" ] && { echo "$AZ_MYSQL_IP"; return; }
  az network private-dns record-set a show -g "$AZ_RG" -z "$(echo "$AZ_SERVER" | sed 's/-mysql$//').private.mysql.database.azure.com" \
    -n "$AZ_SERVER" --query 'aRecords[0].ipv4Address' -o tsv 2>/dev/null | tr -d '\r'
}

# 계정 DDL. 비밀번호는 표준 입력으로 받아 SQL 에 넣는다
account_sql() {
  python3 -c '
import sys
p = sys.stdin.read().strip(); q = chr(39)
u = q + "dr_monitor" + q + "@" + q + "%" + q
sys.stdout.write("SET SESSION sql_log_bin = 0;\n"
  + "CREATE USER IF NOT EXISTS " + u + " IDENTIFIED BY " + q + p + q + " REQUIRE SSL;\n"
  + "ALTER USER " + u + " IDENTIFIED BY " + q + p + q + " REQUIRE SSL;\n"
  + "GRANT REPLICATION CLIENT ON *.* TO " + u + ";\n"
  + "GRANT SELECT ON dr_probe.* TO " + u + ";\n")'
}

setup() {
  if [ "$TARGET" = aks ]; then
    kubectl --context "$KCTX" create namespace "$NS" --dry-run=client -o yaml | kubectl --context "$KCTX" apply -f - >/dev/null || die "AKS 접속 실패 ($KCTX)"
  else
    k get ns "$NS" >/dev/null 2>&1 || die "네임스페이스 $NS 가 없다: kubectl --context $KCTX_AWS apply -f dr/diag/dr-diag.yaml"
  fi
  echo 'SELECT 1' | azsql >/dev/null 2>&1 || die "Azure SQL 경로가 없다 (AKS mysql-toolbox 또는 ./dr/rds/rds-toolbox.sh up, Key Vault 허용 IP)"
  local ip ssl
  if [ "$TARGET" = aks ]; then
    # 같은 VNet 이라 FQDN 이 사설 IP 로 풀린다. 인증서 이름 검증까지 한다
    ip=$(az mysql flexible-server show -g "$AZ_RG" -n "$AZ_SERVER" --query fullyQualifiedDomainName -o tsv 2>/dev/null | tr -d '\r')
    [ -n "$ip" ] || die "Azure MySQL FQDN 을 찾지 못했다 ($AZ_RG / $AZ_SERVER)"
    ssl="ssl-mode=${AKS_SSL_MODE:-VERIFY_IDENTITY}\nssl-ca=${AKS_SSL_CA:-/etc/pki/tls/certs/ca-bundle.crt}"
  else
    ip=$(az_ip); [ -n "$ip" ] || die "Azure MySQL 사설 IP 를 찾지 못했다 (AZ_MYSQL_IP 지정)"
    ssl="ssl-mode=REQUIRED"
  fi

  echo "== 1. 비밀번호 (Secrets Manager $SECRET_ID)"
  if aws secretsmanager describe-secret --region "$REGION" --secret-id "$SECRET_ID" >/dev/null 2>&1; then echo "있음"
  else
    # 윈도우 aws 는 /dev/stdin 을 못 읽는다. 임시 파일을 거치고 바로 지운다
    local tmp; tmp=$(mktemp); trap 'rm -f "$tmp"' RETURN
    python3 -c 'import secrets,string;print(secrets.choice(string.ascii_letters)+"".join(secrets.choice(string.ascii_letters+string.digits) for _ in range(31)),end="")' > "$tmp"
    aws secretsmanager create-secret --region "$REGION" --name "$SECRET_ID" --description "DR 감시 작업(dr-monitor) Azure MySQL 계정" \
      --secret-string "file://$(cygpath -m "$tmp" 2>/dev/null || echo "$tmp")" --query Name --output text || die "비밀 생성 실패"
    rm -f "$tmp"
  fi

  echo "== 2. Azure 계정 dr_monitor"
  local ro toggled=""
  ro=$(ro_now); echo "Azure read_only: ${ro:-?}"
  if [ "$ro" = ON ]; then
    [ "${RO_TOGGLE:-}" = 1 ] || die "Azure 가 read_only ON 이라 계정을 만들 수 없다. 사용자가 AWS 에 있는 것을 확인하고 RO_TOGGLE=1 로 다시 실행한다(몇 초 동안 OFF)"
    echo "read_only OFF (계정 DDL 동안만)"; trap 'ro_set ON; echo "read_only ON 으로 되돌렸다"' EXIT
    ro_set OFF || die "read_only OFF 실패"; toggled=1
  fi
  pw | account_sql | azsql 2>&1 | mask; local rc=${PIPESTATUS[2]}
  if [ -n "$toggled" ]; then ro_set ON && echo "read_only ON" ; trap - EXIT; [ "$(ro_now)" = ON ] || die "read_only 가 ON 으로 돌아오지 않았다. 직접 확인한다"; fi
  [ "$rc" -eq 0 ] || die "계정 생성 실패"
  echo "SELECT CONCAT('계정 ', user, '@', host) FROM mysql.user WHERE user = 'dr_monitor'; SELECT CONCAT('복제 적용 스레드 ', SERVICE_STATE) FROM performance_schema.replication_applier_status;" | azsql 2>&1 | head -4

  echo "== 3. 쿠버네티스 Secret · 배포 ($TARGET $NS)"
  # kubectl --from-file=/dev/stdin 은 윈도우에서 안 된다. Secret 매니페스트를 만들어 표준 입력으로 넘긴다
  pw | python3 -c '
import sys, json, base64
p = sys.stdin.read().strip()
ssl = sys.argv[3].replace("\\n", "\n")
cnf = f"[client]\nhost={sys.argv[1]}\nport=3306\nuser=dr_monitor\npassword=\"{p}\"\n{ssl}\nconnect-timeout=5\n"
print(json.dumps({"apiVersion": "v1", "kind": "Secret", "metadata": {"name": "dr-monitor", "namespace": sys.argv[2]},
                  "data": {"my.cnf": base64.b64encode(cnf.encode()).decode()}}))' "$ip" "$NS" "$ssl" |
    k apply -f - >/dev/null || die "Secret 생성 실패"
  manifest | k apply -f - && k rollout restart deploy/dr-monitor >/dev/null && k rollout status deploy/dr-monitor --timeout=180s
  echo "지표가 올라올 때까지 90초 기다린다"; sleep 90; status
}

# 매니페스트. AKS 판은 역할 ARN 의 계정 번호 자리(__AWS_ACCOUNT_ID__)를 지금 로그인한 AWS 계정으로 채운다
#   다른 역할을 쓸 때만 DR_MONITOR_ROLE_ARN 으로 바꾼다
manifest() {
  if [ "$TARGET" != aks ]; then cat "$MANIFEST"; return; fi
  if [ -n "${DR_MONITOR_ROLE_ARN:-}" ]; then
    sed "s|value: \"arn:aws:iam::[^:]*:role/[^\"]*dr-monitor-aks\"|value: \"${DR_MONITOR_ROLE_ARN}\"|" "$MANIFEST"; return
  fi
  local acc; acc=$(aws sts get-caller-identity --query Account --output text 2>/dev/null | tr -d '\r')
  [[ "$acc" =~ ^[0-9]{12}$ ]] || die "AWS 계정 번호를 읽지 못했다 (aws 로그인 확인. 또는 DR_MONITOR_ROLE_ARN 지정)"
  sed "s/__AWS_ACCOUNT_ID__/$acc/" "$MANIFEST"
}

latest() {
  aws cloudwatch get-metric-statistics --region "$METRIC_REGION" --namespace "$METRIC_NAMESPACE" --metric-name "$1" \
    --start-time "$(date -u -d '-5 min' +%FT%TZ 2>/dev/null || date -u -v-5M +%FT%TZ)" --end-time "$(date -u +%FT%TZ)" \
    --period 60 --statistics Maximum --query 'sort_by(Datapoints,&Timestamp)[-1].Maximum' --output text 2>/dev/null | tr -d '\r'
}

status() {
  echo "== 파드 ($TARGET)"; k get pods -l app=dr-monitor -o wide 2>/dev/null || echo "($TARGET 응답 없음)"
  echo "== 로그 끝 (오류만 찍힌다. 비어 있으면 정상)"
  k logs deploy/dr-monitor -c collect --tail=3 2>/dev/null; k logs deploy/dr-monitor -c publish --tail=3 2>/dev/null
  echo "== CloudWatch 최근 5분 ($METRIC_NAMESPACE, $METRIC_REGION)"
  local m; for m in MonitorHeartbeat ReplicaRunning ReplicationLagSeconds HeartbeatAgeSeconds; do printf '%-24s %s\n' "$m" "$(latest "$m")"; done
}

remove() {
  k delete deploy dr-monitor --ignore-not-found; k delete secret dr-monitor --ignore-not-found; k delete sa dr-monitor --ignore-not-found
  # Azure 계정은 EKS · AKS 판이 같이 쓴다. 한쪽만 지울 때 계정을 지우면 다른 쪽이 멈춘다
  if [ "${DROP_ACCOUNT:-}" = 1 ]; then
    echo "Azure 계정은 read_only OFF 일 때만 지울 수 있다. 지금: $(ro_now)"
    printf "SET SESSION sql_log_bin = 0;\nDROP USER IF EXISTS 'dr_monitor'@'%%';\n" | azsql 2>&1 | head -2
  else
    echo "Azure 계정 dr_monitor 는 남겼다 (다른 판이 쓸 수 있다). 지우려면 DROP_ACCOUNT=1"
  fi
}

case "${1:-}" in
  setup) setup ;;
  status) status ;;
  stop) k scale deploy/dr-monitor --replicas=0 ;;
  start) k scale deploy/dr-monitor --replicas=1 ;;
  remove) remove ;;
  *) sed -n 2,8p "$0"; exit 1 ;;
esac
