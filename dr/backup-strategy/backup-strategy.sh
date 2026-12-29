#!/usr/bin/env bash
# 백업 전략(STRATEGY=backup): 평소 Azure에는 MySQL · AKS · App Gateway 가 없고, 15분마다 뜨는 RDS 덤프(Azure Blob)만 있다
# 전환 때 MySQL과 AKS · App Gateway 를 만들고 덤프를 복원한다. 복귀는 느린 길(Azure 덤프로 RDS 다시 채우기)이다
# failover.sh · failback.sh 의 [backup] 자리에서 부르고, 따로 실행해도 된다. 명령은 저장소 루트 어디서든 실행한다
#
# 평소 · 확인
#   status       지금 상태: Azure MySQL · AKS · App Gateway 유무, 최근 덤프와 나이
#   dump-age     마지막 덤프 성공부터 지난 분(숫자만). 판단 0번 · 5번이 CloudWatch 지표가 없을 때 쓴다(읽기만)
#   down         백업 평소 상태로: (AKS · App Gateway 있으면 pilot.sh down) → Azure MySQL 삭제. 카톡방 공지 뒤에 한다
# 전환 (failover.sh 4 · 5단계)
#   mysql-up     Azure MySQL 재생성: azure/core 를 MySQL 자원만 target 으로 plan → 검사 → apply (같은 이름 · 같은 비밀번호)
#   up           4단계: mysql-up → pilot.sh up (AKS · App Gateway · Argo CD · mysql-toolbox)
#   fetch        최신 덤프(또는 DUMP_NAME)를 받아 BACKUP_WORK 에 둔다. 검사: gzip · 끝 표시 · 덤프 시각
#   restore      5단계: 받은 덤프를 Azure MySQL에 복원 (빈 DB · 복제 설정 없음 · Azure backend 0 일 때만)
# 복귀 (failback.sh 1 · 3 · 4 · 9단계)
#   rds-snapshot RDS 스냅샷 (되돌아갈 지점. RDS에만 있던 거래 보존. 대조가 끝나기 전에는 지우지 않는다)
#   rds-extract  덤프 시각 뒤에 RDS에서 생기거나 취소된 예매를 뽑는다 (복귀하면 사라지는 예매, 대조용)
#   azure-dump   Azure 쓰기가 멈춘 뒤 Azure를 덤프한다 (세션 테이블 제외, 앞뒤 GTID 같아야 통과)
#   rds-refill   ⚠ RDS 앱 테이블을 Azure 덤프로 덮어쓴다. 평소 백업 CronJob 을 멈추고, 세션 테이블은 비운다(재로그인)
#   cleanup      복귀 뒤 정리: 평소 백업 다시 켬 → down (AKS · App Gateway · MySQL 삭제) → rds-toolbox down
# 복원 리허설 (측정 전 1회. 지금 복제 중인 MySQL 은 건드리지 않고 임시 서버에 한다)
#   rehearse        임시 서버 생성 → 최신 덤프 받기 → 임시 서버에 복원 → 행 수 확인 → (묻고) 임시 서버 삭제. 단계별 시간을 남긴다
#   rehearse-down   임시 서버 삭제 · 받은 덤프 삭제 (rehearse 가 중간에 멈췄을 때)
#
# 덤프 받는 길 (FETCH_VIA)
#   pc  (기본) 8단계 방침대로: 백업 스토리지 방화벽에 운영자 PC IP를 잠깐 넣고 → az 로 받고 → 바로 뺀다
#       Azure 쪽 설정만 쓰므로 서울 리전이 죽어도 된다. 평소에는 운영자 IP를 넣지 않는다(고객 데이터, 바뀌는 IP)
#   eks (예비) EKS dr-backup 의 rds-dump 서비스 계정으로 임시 Pod 를 띄워 받는다(EKS NAT IP 는 허용돼 있음). 서울이 살아 있을 때만
#
# 덤프 파일은 고객 데이터다: 저장소 밖(BACKUP_WORK, 기본 ~/dr-work/backup)에 두고 끝나면 지운다(cleanup 이 지운다)
# 시각은 dr/dr-logs/backup.log, 복원 기록은 dr/dr-logs/backup-restore.env (덤프 이름 · 덤프 시각 = RPO 기준)
#
# 입력(환경 변수). 나머지는 dr/check/dr-check.env 와 failover.sh 기본값과 같다
#   BACKUP_WORK     덤프를 둘 곳(저장소 밖). 기본 ~/dr-work/backup
#   DUMP_NAME       fetch 할 덤프 이름(예 15m/20261220/0930.sql.gz). 비우면 최신
#   FETCH_VIA       pc(기본) | eks
#   BACKUP_ACCOUNT  백업 스토리지 계정. 기본 stotudrbkdevdca8 (컨테이너 rds-dumps)
#   SESSION_TABLES  복귀 때 옮기지 않고 비우는 테이블. 기본 SPRING_SESSION SPRING_SESSION_ATTRIBUTES
#   MAX_DUMP_AGE    분. 이보다 오래된 덤프면 down · fetch 가 멈춘다. 기본 30 (dr-check.env 와 같은 값)
#   TF_VAR_infra_vpn_shared_keys  mysql-up · up 에 필요(pilot.sh 와 같다)
#   REH_SERVER      리허설 임시 서버 이름. 기본 <AZ_SERVER>-rh (임의)
#   YES=1           확인 질문을 건너뛴다(rds-refill 은 YES_REFILL=1 이 따로 필요)
#
# macOS 기본 bash(3.2)에서도 동작한다
set -Eeuo pipefail
trap 'echo "오류: ${BASH_SOURCE[0]##*/} ${LINENO}줄에서 멈췄다 (명령: $BASH_COMMAND)" >&2' ERR

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
source "$ROOT/azure/core/modules/data/scripts/keyvault-access-lib.sh"   # kv_secret: Key Vault 허용 IP 목록에 이 PC의 IP를 넣고 → 읽고 → 뺀다
[ -f "$ROOT/dr/check/dr-check.env" ] && . "$ROOT/dr/check/dr-check.env"
LOG_DIR="$ROOT/dr/dr-logs"; LOG="$LOG_DIR/backup.log"; REC=${BACKUP_REC:-$LOG_DIR/backup-restore.env}
WORK=${BACKUP_WORK:-$HOME/dr-work/backup}
CORE="$ROOT/azure/core"; TF_ENV=${TF_ENV:-dev}
AZ_RG=${AZ_RG:-OverTheUniverse-TicketService-dev-rg-core}
AZ_SERVER=${AZ_SERVER:-otuticket-dev-uhyw-mysql}
AZ_AKS=${AZ_AKS:-OverTheUniverse-TicketService-dev-aks-main}
KEY_VAULT=${KEY_VAULT:-kv-otuticket-dev-uhyw}
RDS_ID=${RDS_ID:-overtheuniverse-ticketservice-db-main}
KCTX_AWS=${KCTX_AWS:-dr-aws}; KCTX_AZURE=${KCTX_AZURE:-dr-azure}; NS=${APP_NS:-ticketing}
BK_NS=dr-backup; CRONJOB=rds-dump; FETCH_POD=dump-fetch
BACKUP_ACCOUNT=${BACKUP_ACCOUNT:-stotudrbkdevdca8}; BACKUP_CONTAINER=rds-dumps; FETCH_VIA=${FETCH_VIA:-pc}
DB_NAME=${DB_NAME:-ticketing}
SESSION_TABLES=${SESSION_TABLES:-SPRING_SESSION SPRING_SESSION_ATTRIBUTES}
MAX_DUMP_AGE=${MAX_DUMP_AGE:-30}
REH_SERVER=${REH_SERVER:-$AZ_SERVER-rh}
FB="$ROOT/dr/rds/failback-rds.sh"; PILOT="$ROOT/dr/pilot/pilot.sh"

die() { echo "오류: $*" >&2; exit 1; }
now() { date -u +%Y-%m-%dT%H:%M:%SZ; }
kst() { TZ=Asia/Seoul date +%H:%M:%S; }
log() { mkdir -p "$LOG_DIR"; printf '%s\t%s KST\t[backup]\t%s\n' "$(now)" "$(kst)" "$*" | tee -a "$LOG"; }
ask() { [ "${YES:-}" = 1 ] && return 0; printf '%s 계속할까? [yes/N] ' "$1"; read -r a; [ "$a" = yes ] || die "중단했다"; }
need() { for c in "$@"; do command -v "$c" >/dev/null 2>&1 || die "$c 명령이 없다"; done; }
ka() { kubectl --context "$KCTX_AWS" -n "$NS" --request-timeout=20s "$@"; }
kz() { kubectl --context "$KCTX_AZURE" -n "$NS" --request-timeout=20s "$@"; }
kb() { kubectl --context "$KCTX_AWS" -n "$BK_NS" --request-timeout=20s "$@"; }
azsql() { bash "$FB" az-sql; }
rdssql() { bash "$FB" rds-sql; }
mysql_state() { az mysql flexible-server show -g "$AZ_RG" -n "$AZ_SERVER" --query state -o tsv 2>/dev/null || true; }
aks_state() { az aks show -g "$AZ_RG" -n "$AZ_AKS" --query provisioningState -o tsv 2>/dev/null || true; }
agw_name() { az network application-gateway list -g "$AZ_RG" --query '[0].name' -o tsv 2>/dev/null || true; }
ro_value() { az mysql flexible-server parameter show -g "$AZ_RG" -s "$AZ_SERVER" -n read_only --query value -o tsv 2>/dev/null || true; }
or() { local v; v=$(cat); echo "${v:-$1}"; }   # 빈 값이면 $1 (sed 는 빈 입력에 아무것도 안 낸다)
rec_get() { [ -f "$REC" ] && sed -n "s/^$1=//p" "$REC" | tail -1 | tr -d "'" || true; }
rec_set() { mkdir -p "$LOG_DIR"; echo "$1='$2'" >> "$REC"; }
sha() { if command -v sha256sum >/dev/null; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi; }
# 덤프 정리: DEFINER 제거(관리형 DB 의 다른 계정), GTID · SQL_LOG_BIN 줄 제거(권한 없음)
sanitize() { sed -e 's/DEFINER=`[^`]*`@`[^`]*`//g' -e '/^SET @@GLOBAL\.GTID_PURGED/d' -e '/^SET @@SESSION\.SQL_LOG_BIN/d' -e '/^SET @MYSQLDUMP_TEMP_LOG_BIN/d'; }
# 덤프 검사: gzip 정상, 끝 표시(-- Dump completed) 있음, CREATE TABLE 있음
dump_ok() {
  gzip -t "$1" 2>/dev/null || { echo "gzip 손상"; return 1; }
  [ "$(gzip -dc "$1" | tail -n 3 | grep -c -- '-- Dump completed')" -gt 0 ] || { echo "끝 표시 없음(중간에 끊긴 덤프)"; return 1; }
  [ "$(gzip -dc "$1" | grep -c 'CREATE TABLE')" -gt 0 ] || { echo "CREATE TABLE 없음"; return 1; }
}
# 덤프 첫 줄의 덤프 시각: "-- dr-backup 2026-12-20T09:30:01Z RDS gtid_executed(...)" (rds-dump.yaml 이 남긴다)
dump_time() { { gzip -dc "$1" 2>/dev/null || true; } | head -n 1 | sed -n 's/^-- dr-backup \([0-9TZ:-]*\).*/\1/p'; }

# ---------- 평소 · 확인
dump_age() {  # 마지막 덤프 성공부터 지난 분. 모르면 빈 값
  local t; t=$(kb get cronjob "$CRONJOB" -o jsonpath='{.status.lastSuccessfulTime}' 2>/dev/null || true)
  [ -n "$t" ] || return 0
  python3 -c 'import sys,datetime as d; t=d.datetime.fromisoformat(sys.argv[1].replace("Z","+00:00")); print(int((d.datetime.now(d.timezone.utc)-t).total_seconds()//60))' "$t"
}
cmd_dump_age() { local a; a=$(dump_age); [ -n "$a" ] || exit 1; echo "$a"; }

cmd_status() {
  echo "전략: ${STRATEGY:-?}"
  echo "Azure MySQL $AZ_SERVER: $(mysql_state | or 없음) (read_only $(ro_value))"
  echo "AKS: $(aks_state | or 없음), App Gateway: $(agw_name | or 없음)"
  echo "평소 백업: 마지막 성공 $(dump_age | or '?')분 전 (기준 ${MAX_DUMP_AGE}분)"
  echo "최근 업로드: $(kb logs "$(kb get jobs --sort-by=.metadata.creationTimestamp -o name 2>/dev/null | tail -1)" -c upload 2>/dev/null | tail -1 || echo ?)"
  [ -f "$REC" ] && { echo "마지막 복원 기록:"; sed 's/^/  /' "$REC" | tail -6; }
  if [ -z "$(mysql_state)" ] && [ -z "$(aks_state)" ] && [ -z "$(agw_name)" ]; then echo "결론: 백업 평소 상태"
  elif [ -z "$(aks_state)" ] && [ -z "$(agw_name)" ]; then echo "결론: 파일럿 평소 상태(MySQL 있음). 백업 평소 상태로는 down"
  else echo "결론: 전환 중이거나 웜 상태"; fi
}

cmd_down() {
  need az kubectl python3
  local a ro
  [ "${STRATEGY:-}" = backup ] || die "dr-check.env 의 STRATEGY=backup 일 때만 지운다 (지금 ${STRATEGY:-없음})"
  if [ "${SKIP_DUMP_AGE:-}" != 1 ]; then
    a=$(dump_age); [ -n "$a" ] && [ "$a" -le "$MAX_DUMP_AGE" ] || die "평소 백업이 ${a:-?}분 전 성공이다(기준 ${MAX_DUMP_AGE}분). 덤프가 없으면 복원할 것이 없다"
  fi
  if [ -n "$(aks_state)$(agw_name)" ]; then
    echo "AKS · App Gateway 가 있다 → 먼저 pilot.sh down"
    bash "$PILOT" down
  fi
  [ -n "$(mysql_state)" ] || { echo "Azure MySQL 이 이미 없다 = 백업 평소 상태"; return 0; }
  ro=$(ro_value)
  [ "$ro" = ON ] || die "Azure read_only 가 $ro 다. 주 DB(전환 중)일 수 있어 지우지 않는다. 복귀부터"
  echo "지울 것: Azure MySQL $AZ_SERVER (지금 RDS의 복제본. 데이터 원본은 RDS)"
  echo "남길 것: VPN · Key Vault(관리자 비밀번호) · 사설 DNS 영역 · 공인 IP · 스위치 · 백업 스토리지"
  echo "지우면 정방향 복제가 끊긴다. 웜 · 파일럿으로 돌아가려면 복제를 처음부터 다시 건다(덤프 → 복원 → mysql-replication-start.sh)"
  ask "카톡방에 공지했다. Azure MySQL 을 지운다."
  log "백업 평소 상태로: Azure MySQL 삭제 시작"
  az mysql flexible-server delete -g "$AZ_RG" -n "$AZ_SERVER" --yes -o none
  log "Azure MySQL 삭제 (백업 평소 상태)"
  cmd_status
}

# ---------- 전환
tf_init() { [ -d "$1/.terraform" ] || terraform -chdir="$1" init -input=false -backend-config="env.$TF_ENV.backend.hcl" >/dev/null; }
check_plan() {  # 허용: MySQL 서버 · DB · GTID 스크립트 · 서버 파라미터 · (켜져 있으면) 복제 경보. 만들기 · 바꾸기만
  terraform -chdir="$CORE" show -json "$1" > "$WORK/mysql-plan.json"
  python3 - "$WORK/mysql-plan.json" <<'PY'
import json, re, sys
p = json.load(open(sys.argv[1]))
allow = [r'^module\.data\.azurerm_mysql_flexible_server\.this$', r'^module\.data\.azurerm_mysql_flexible_database\.ticketing$',
         r'^module\.data\.terraform_data\.mysql_gtid$', r'^module\.data\.azurerm_mysql_flexible_server_configuration\.this\[.*\]$']
ok, bad = [], []
pip = [rc['address'] for rc in p.get('resource_changes', [])
       if rc['type'] == 'azurerm_public_ip' and 'delete' in rc['change']['actions']]
if pip:  # 팀장 규칙: 공인 IP(20.41.107.87)가 지워지는 plan 이면 바로 멈춘다
    print("[멈춤] 공인 IP 가 지워지는 계획이다. apply 하지 않는다"); [print("  " + a) for a in pip]; sys.exit(1)
for rc in p.get('resource_changes', []):
    a = rc['change']['actions']
    if a in (['no-op'], ['read']): continue
    addr = rc['address']
    good = any(re.search(x, addr) for x in allow) and a != ['delete']
    # pilot.sh 와 같은 예외: AKS 를 지우면 Azure 가 apiserver 서브넷 위임을 푼다. MySQL 이 network 모듈 서브넷을 참조해 함께 계산된다.
    # 위임(Microsoft.ContainerService/managedClusters)만 다시 거는 update 는 허용한다(다른 속성이 바뀌면 허용하지 않는다)
    if not good and addr == 'module.network.azurerm_subnet.this["apiserver"]' and a == ['update']:
        b, af = rc['change'].get('before') or {}, rc['change'].get('after') or {}
        diff = sorted(k for k in set(b) | set(af) if k != 'delegation' and b.get(k) != af.get(k) and k not in (rc['change'].get('after_unknown') or {}))
        dl = [d.get('service_delegation', [{}])[0].get('name') for d in (af.get('delegation') or [])]
        if not diff and dl == ['Microsoft.ContainerService/managedClusters']: good = True
    (ok if good else bad).append(f"{'/'.join(a):16} {addr}")
print(f"허용 변경 {len(ok)}건"); [print("  " + l) for l in ok]
if bad:
    print(f"허용 밖 변경 {len(bad)}건 → apply 하지 않는다"); [print("  " + l) for l in bad]; sys.exit(1)
PY
}
# lower_case_table_names: 서버를 만들 때만 정해진다. RDS 와 복제 · 덤프 복원을 하려면 1(Azure 기본값)이어야 한다
lct_check() {
  local v; v=$(az mysql flexible-server parameter show -g "$AZ_RG" -s "$1" -n lower_case_table_names --query value -o tsv 2>/dev/null || true)
  [ "$v" = 1 ] || die "$1 의 lower_case_table_names 가 '${v:-?}' 다(1이어야 한다). 서버를 만든 뒤에는 바꿀 수 없다. 멈추고 팀에 알린다"
  log "$1 lower_case_table_names=1 확인"
}
cmd_mysql_up() {
  need terraform az python3 curl
  if [ "$(mysql_state)" = Ready ]; then echo "Azure MySQL 이 이미 있다(Ready). 재생성은 건너뛴다"; return 0; fi
  mkdir -p "$WORK"; chmod 700 "$WORK"; tf_init "$CORE"
  [ -n "${TF_VAR_infra_vpn_shared_keys:-}" ] || die "TF_VAR_infra_vpn_shared_keys 가 없다(VPN PSK). pilot.sh 와 같이 psk-env.sh 를 source 한다"
  # Key Vault 허용 IP: 목록 전체(현재 + 이 PC)를 넘긴다. 안 넘기면 허용 IP 가 전부 지워진다 (pilot.sh 와 같은 처리)
  local myip kvips ipsjson
  myip=$(curl -4 -s --max-time 15 https://ifconfig.me || true)
  grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}$' <<< "$myip" || die "공용 IPv4 를 알아내지 못했다"
  kvips=$(az keyvault show -n "$KEY_VAULT" --query "properties.networkAcls.ipRules[].value" -o tsv) || die "Key Vault 허용 IP 를 읽지 못했다"
  ipsjson=$(printf '%s\n%s\n' "$kvips" "$myip" | python3 -c 'import sys,json; f=lambda s: s[:-3] if s.endswith("/32") else s; print(json.dumps(sorted({f(l.strip()) for l in sys.stdin if l.strip()})))')
  log "MySQL 재생성 시작 (plan)"
  terraform -chdir="$CORE" plan -input=false -lock-timeout=60s -out="$WORK/mysql.tfplan" \
    -var-file="env.$TF_ENV.tfvars" -var "data_key_vault_allowed_ips=$ipsjson" \
    -target=module.data.azurerm_mysql_flexible_server.this -target=module.data.azurerm_mysql_flexible_database.ticketing \
    -target=module.data.terraform_data.mysql_gtid -target=module.data.azurerm_mysql_flexible_server_configuration.this \
    > "$WORK/mysql-plan.txt" || { tail -30 "$WORK/mysql-plan.txt"; die "plan 실패 (전체: $WORK/mysql-plan.txt)"; }
  grep -E '^Plan:|No changes' "$WORK/mysql-plan.txt" || true
  check_plan "$WORK/mysql.tfplan" || { rm -f "$WORK/mysql.tfplan" "$WORK/mysql-plan.json"; die "plan 검사 실패. 지우지도 만들지도 않았다"; }
  ask "위 변경으로 Azure MySQL 을 만든다."
  terraform -chdir="$CORE" apply -input=false -lock-timeout=60s "$WORK/mysql.tfplan" > "$WORK/mysql-apply.txt" \
    || { tail -30 "$WORK/mysql-apply.txt"; rm -f "$WORK/mysql.tfplan"; die "apply 실패 (전체: $WORK/mysql-apply.txt)"; }
  rm -f "$WORK/mysql.tfplan" "$WORK/mysql-plan.json"   # plan 파일에는 비밀 값이 들어 있다
  [ "$(mysql_state)" = Ready ] || die "apply 는 끝났는데 MySQL 상태가 $(mysql_state) 다"
  lct_check "$AZ_SERVER"
  log "MySQL 재생성 끝 (Ready, read_only $(ro_value))"
}
cmd_up() {
  log "4단계 [backup] 시작: MySQL → AKS · App Gateway"
  cmd_mysql_up
  # 복원 전의 빈 DB 에 앱이 붙지 않게 backend 0 으로 넣는다. failover.sh 가 복원 · 승격 뒤에 늘린다
  YES=1 PILOT_BACKEND_REPLICAS=0 bash "$PILOT" up
  log "4단계 [backup] 끝 (MySQL · AKS · App Gateway · Argo CD · mysql-toolbox)"
}

# 덤프 받는 길: EKS dr-backup 의 rds-dump 서비스 계정으로 임시 Pod (팀이 경로를 정하면 이 세 함수만 바꾼다)
fetch_pod_up() {
  kb delete pod "$FETCH_POD" --ignore-not-found --now >/dev/null 2>&1 || true
  kb apply -f - >/dev/null <<JSON
{"apiVersion":"v1","kind":"Pod","metadata":{"name":"$FETCH_POD","labels":{"app":"$FETCH_POD"}},
 "spec":{"serviceAccountName":"rds-dump","automountServiceAccountToken":false,"restartPolicy":"Never",
  "securityContext":{"runAsNonRoot":true,"runAsUser":100,"seccompProfile":{"type":"RuntimeDefault"}},
  "containers":[{"name":"fetch","image":"curlimages/curl:8.11.1","command":["sh","-c","sleep 900"],
   "envFrom":[{"configMapRef":{"name":"dr-backup"}}],
   "securityContext":{"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]}},
   "resources":{"requests":{"cpu":"20m","memory":"32Mi"},"limits":{"memory":"128Mi"}},
   "volumeMounts":[{"name":"azure-token","mountPath":"/var/run/secrets/azure/tokens","readOnly":true}]}],
  "volumes":[{"name":"azure-token","projected":{"sources":[{"serviceAccountToken":{"audience":"api://AzureADTokenExchange","expirationSeconds":3600,"path":"azure-identity-token"}}]}}]}}
JSON
  kb wait --for=condition=Ready "pod/$FETCH_POD" --timeout=120s >/dev/null || die "덤프 받기 Pod 가 뜨지 않았다 (EKS $BK_NS)"
}
fetch_pod_down() { kb delete pod "$FETCH_POD" --ignore-not-found --now >/dev/null 2>&1 || true; }
# Pod 안에서: Entra 토큰(업로드 작업과 같은 방법) → Blob REST. $1 = list | get <이름>
FETCH_SH='set -eu
sa=$(cat /var/run/secrets/azure/tokens/azure-identity-token)
tok=$(curl -sS --fail-with-body -X POST "https://login.microsoftonline.com/$TENANT_ID/oauth2/v2.0/token" \
  -d grant_type=client_credentials -d "client_id=$CLIENT_ID" --data-urlencode "scope=https://storage.azure.com/.default" \
  -d client_assertion_type=urn:ietf:params:oauth:client-assertion-type:jwt-bearer --data-urlencode "client_assertion=$sa" |
  sed -n "s/.*\"access_token\":\"\([^\"]*\)\".*/\1/p")
[ -n "$tok" ] || { echo "Entra 토큰을 받지 못했다" >&2; exit 1; }
base="${BLOB_ENDPOINT%/}/$CONTAINER"
if [ "$1" = list ]; then
  curl -sS --fail-with-body -H "Authorization: Bearer $tok" -H "x-ms-version: 2023-11-03" "$base?restype=container&comp=list&prefix=15m/&maxresults=5000" |
    grep -o "<Name>[^<]*</Name>" | sed "s/<[^>]*>//g" | sort
else
  curl -sS --fail-with-body -H "Authorization: Bearer $tok" -H "x-ms-version: 2023-11-03" "$base/$2"
fi'
dump_list() { kb exec "$FETCH_POD" -- sh -c "$FETCH_SH" _ list; }
dump_get() { kb exec "$FETCH_POD" -- sh -c "$FETCH_SH" _ get "$1"; }

# pc 길: 방화벽에 운영자 IP를 잠깐 넣는다(open) → az 로 목록 · 받기 → 뺀다(close). close 는 trap 으로 꼭 한다
PC_IP=""; BK_RG=""
pc_open() {
  need az curl
  PC_IP=$(curl -4 -s --max-time 15 https://ifconfig.me || true)
  grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}$' <<< "$PC_IP" || die "공용 IPv4 를 알아내지 못했다"
  BK_RG=$(az storage account show -n "$BACKUP_ACCOUNT" --query resourceGroup -o tsv) || die "백업 스토리지 $BACKUP_ACCOUNT 를 찾지 못했다"
  ask "백업 스토리지 $BACKUP_ACCOUNT 방화벽에 이 PC IP($PC_IP)를 잠깐 넣는다(받고 나면 바로 뺀다)."
  az storage account network-rule add -g "$BK_RG" --account-name "$BACKUP_ACCOUNT" --ip-address "$PC_IP" -o none
  log "백업 스토리지 방화벽에 운영자 IP 추가 ($PC_IP)"
  # 규칙이 반영되기까지 잠깐 걸린다. 목록이 읽힐 때까지 기다린다(최대 3분)
  local end=$(( $(date +%s) + 180 ))
  until pc_list >/dev/null 2>&1; do
    [ "$(date +%s)" -lt "$end" ] || die "3분 안에 백업 스토리지가 열리지 않았다(권한: Storage Blob Data Reader 확인)"
    echo "방화벽 반영 대기..."; sleep 10
  done
}
pc_close() {
  [ -n "$PC_IP" ] && [ -n "$BK_RG" ] || return 0
  az storage account network-rule remove -g "$BK_RG" --account-name "$BACKUP_ACCOUNT" --ip-address "$PC_IP" -o none 2>/dev/null \
    && log "백업 스토리지 방화벽에서 운영자 IP 뺌 ($PC_IP)" \
    || echo "경고: 방화벽에서 운영자 IP($PC_IP)를 빼지 못했다. 직접: az storage account network-rule remove -g $BK_RG --account-name $BACKUP_ACCOUNT --ip-address $PC_IP" >&2
  PC_IP=""
}
pc_list() { az storage blob list --auth-mode login --account-name "$BACKUP_ACCOUNT" -c "$BACKUP_CONTAINER" --prefix 15m/ --num-results 5000 --query "[].name" -o tsv --only-show-errors | sort; }
pc_get() { az storage blob download --auth-mode login --account-name "$BACKUP_ACCOUNT" -c "$BACKUP_CONTAINER" -n "$1" -f "$2" -o none --only-show-errors; }

cmd_fetch() {
  need gzip python3; [ "$FETCH_VIA" = eks ] && need kubectl
  mkdir -p "$WORK"; chmod 700 "$WORK"; umask 077
  local name f t age
  log "덤프 받기 시작 ($FETCH_VIA)"
  if [ "$FETCH_VIA" = eks ]; then
    fetch_pod_up; trap 'fetch_pod_down' EXIT
    name=${DUMP_NAME:-$(dump_list | tail -1)}
    [ -n "$name" ] || die "덤프 목록이 비어 있다"
    f="$WORK/$(echo "$name" | tr '/' '_')"
    dump_get "$name" > "$f" || { rm -f "$f"; die "덤프를 받지 못했다: $name"; }
    fetch_pod_down; trap - EXIT
  else
    pc_open; trap 'pc_close' EXIT
    name=${DUMP_NAME:-$(pc_list | tail -1)}
    [ -n "$name" ] || die "덤프 목록이 비어 있다"
    f="$WORK/$(echo "$name" | tr '/' '_')"
    pc_get "$name" "$f" || { rm -f "$f"; die "덤프를 받지 못했다: $name"; }
    pc_close; trap - EXIT
  fi
  why=$(dump_ok "$f") || { rm -f "$f"; die "덤프 이상: $why ($name)"; }
  t=$(dump_time "$f")
  [ -n "$t" ] || echo "경고: 덤프 첫 줄에 덤프 시각이 없다. 이름의 시각($name)을 RPO 기준으로 쓴다" >&2
  age=$(python3 -c 'import sys,datetime as d; t=d.datetime.fromisoformat(sys.argv[1].replace("Z","+00:00")); print(int((d.datetime.now(d.timezone.utc)-t).total_seconds()//60))' "${t:-1970-01-01T00:00:00Z}")
  echo "덤프: $name  크기 $(wc -c < "$f")B  sha256 $(sha "$f")"
  echo "덤프 시각(RPO 기준): ${t:-?} (${age}분 전)"
  [ -z "$t" ] || [ "$age" -le "$MAX_DUMP_AGE" ] || echo "경고: ${MAX_DUMP_AGE}분보다 오래된 덤프다(장애 중 덤프가 실패했을 수 있다). RPO가 그만큼 커진다" >&2
  rec_set DUMP_NAME "$name"; rec_set DUMP_FILE "$f"; rec_set DUMP_TIME "$t"; rec_set FETCHED_AT "$(now)"
  log "덤프 받음: $name (덤프 시각 ${t:-?})"
}

# 새 MySQL 에는 앱 계정이 없다(덤프는 ticketing DB 만 담고 mysql.user 는 없다). backend 가 붙으려면 복원 뒤 만들어야 한다
#   계정 · 권한은 deploy/aws/init-db-users.sh(RDS)와 같다. 비밀번호는 mysql-toolbox 에 마운트된 Key Vault 값(PC를 거치지 않음)
#   dr_probe.heartbeat: verify-failover B3(실제 쓰기)가 쓰는 테이블. 덤프에 없다(probe.sh 와 같은 스키마)
app_users() {
  kz get pod mysql-toolbox >/dev/null 2>&1 || { echo "mysql-toolbox 가 없어 앱 계정 만들기를 건너뛴다(AKS 없음: 리허설 등)"; return 0; }
  kz exec -i mysql-toolbox -- bash -s "$AZ_SERVER.mysql.database.azure.com" <<'SH'
set -eu; umask 077; f=$(mktemp); trap 'rm -f "$f"' EXIT
P=$(cat /mnt/secrets/mysql-admin-password); O=$(cat /mnt/secrets/db-owner-password); A=$(cat /mnt/secrets/db-app-password)
printf '[client]\nhost=%s\nuser=mysqladmin\npassword="%s"\nssl-mode=REQUIRED\n' "$1" "$P" > "$f"
mysql --defaults-extra-file="$f" -N -B -e "
CREATE USER IF NOT EXISTS 'ticketing'@'%' IDENTIFIED BY '$O';
GRANT ALL PRIVILEGES ON ticketing.* TO 'ticketing'@'%';
CREATE USER IF NOT EXISTS 'ticketing_app'@'%' IDENTIFIED BY '$A';
GRANT SELECT, INSERT, UPDATE ON ticketing.* TO 'ticketing_app'@'%';
CREATE DATABASE IF NOT EXISTS dr_probe;
CREATE TABLE IF NOT EXISTS dr_probe.heartbeat (id BIGINT AUTO_INCREMENT PRIMARY KEY, ts DATETIME(3) NOT NULL, site VARCHAR(20) NOT NULL, KEY idx_ts (ts)) ENGINE=InnoDB;
SELECT GROUP_CONCAT(user ORDER BY user) FROM mysql.user WHERE user LIKE 'ticketing%';"
SH
}
cmd_restore() {
  need kubectl az gzip
  local f n st be q
  f=$(rec_get DUMP_FILE); [ -n "$f" ] && [ -r "$f" ] || die "받은 덤프가 없다. 먼저 fetch"
  [ "$(mysql_state)" = Ready ] || die "Azure MySQL 이 Ready 가 아니다: $(mysql_state | or 없음)"
  n=$(echo 'SELECT COUNT(*) FROM performance_schema.replication_connection_configuration' | azsql)
  [ "${n:-0}" = 0 ] || die "Azure MySQL 에 복제 설정이 있다. 백업 전략의 새 서버가 아니다(웜 · 파일럿 상태?)"
  n=$(echo "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='$DB_NAME'" | azsql)
  [ "${n:-0}" = 0 ] || [ "${FORCE:-}" = 1 ] || die "$DB_NAME 에 테이블이 이미 ${n}개 있다. 앱 · migrate 가 먼저 돌았나? 덮으려면 FORCE=1"
  be=$(kz get deploy backend -o jsonpath='{.spec.replicas}' 2>/dev/null || echo 0)
  [ "${be:-0}" = 0 ] || die "Azure backend 가 $be 개다. 복원이 끝나기 전에는 0이어야 한다"
  ask "덤프 $(rec_get DUMP_NAME) 을 Azure MySQL $AZ_SERVER/$DB_NAME 에 복원한다."
  log "복원 시작 $(rec_get DUMP_NAME)"
  st=$(date +%s)
  gzip -dc "$f" | sanitize | azsql >/dev/null
  log "복원 끝 ($(( $(date +%s) - st ))초)"; rec_set RESTORE_SEC "$(( $(date +%s) - st ))"
  n=$(app_users); log "앱 DB 계정 · dr_probe 준비 (${n:-?})"
  echo "--- 테이블별 행 수 (Azure, COUNT(*) 정확한 값)"
  # information_schema.table_rows 는 추정값이라 막 부은 테이블은 0 으로 나온다(2026-12-20 리허설) → COUNT(*) 로 센다
  q=$(echo "SET SESSION group_concat_max_len=1000000; SELECT GROUP_CONCAT(CONCAT('SELECT ''', table_name, ''', COUNT(*) FROM \`', table_schema, '\`.\`', table_name, '\`') ORDER BY table_name SEPARATOR ' UNION ALL ') FROM information_schema.tables WHERE table_schema='$DB_NAME' AND table_type='BASE TABLE'" | azsql)
  [ -z "$q" ] || [ "$q" = NULL ] || { echo "$q" | azsql | awk -F'\t' '{printf "%-28s %s\n", $1, $2}' || true; }
  echo "최신 예매: $(echo "SELECT CONCAT_WS(' ', COUNT(*), MAX(id), MAX(created_at)) FROM $DB_NAME.reservations" | azsql 2>/dev/null || echo ?)"
  log "RPO 기준: 덤프 시각 $(rec_get DUMP_TIME) (RPO = T0 - 이 시각)"
}

# ---------- 복귀
cmd_rds_snapshot() {
  need aws
  local id; id="dr-backup-failback-$(date -u +%Y%m%d-%H%M%S)"
  ask "RDS $RDS_ID 스냅샷 $id 을 만든다."
  log "RDS 스냅샷 시작 $id"
  aws rds create-db-snapshot --db-instance-identifier "$RDS_ID" --db-snapshot-identifier "$id" --query DBSnapshot.Status --output text
  aws rds wait db-snapshot-available --db-snapshot-identifier "$id"
  rec_set RDS_SNAPSHOT "$id"; log "RDS 스냅샷 완료 $id (대조가 끝나기 전에는 지우지 않는다)"
}
cmd_rds_extract() {
  local t out c
  t=$(rec_get DUMP_TIME); [ -n "$t" ] || die "복원 기록에 덤프 시각(DUMP_TIME)이 없다"
  t=$(echo "$t" | sed 's/T/ /; s/Z$//')   # 앱 시각은 UTC (Ticket 마이그레이션 주석)
  mkdir -p "$WORK"; chmod 700 "$WORK"; umask 077
  out="$WORK/rds-only-reservations-$(date -u +%Y%m%dT%H%M%SZ).tsv"
  echo "SELECT * FROM $DB_NAME.reservations WHERE created_at > '$t' OR cancelled_at > '$t' ORDER BY id" | rdssql > "$out"
  c=$(grep -c . "$out" || true)
  echo "덤프 시각($t UTC) 뒤에 RDS에서 생기거나 취소된 예매: ${c}건 → $out"
  echo "복귀하면 이 변경은 사라진다. 트래픽 발생기의 확정 예매 ID와 대조해 '사라진 예매'로 기록한다"
  rec_set RDS_ONLY_FILE "$out"; rec_set RDS_ONLY_COUNT "$c"; log "RDS에만 있는 예매 · 취소 ${c}건 추출"
}
cmd_azure_dump() {
  local out ro be g1 g2 ign t
  ro=$(ro_value); be=$(kz get deploy backend -o jsonpath='{.spec.replicas}' 2>/dev/null || echo "?")
  [ "$ro" = ON ] || [ "$be" = 0 ] || die "Azure 쓰기가 멈추지 않았다 (read_only $ro, backend $be). failback.sh 2단계(T7a) 뒤에 한다"
  kz get pod mysql-toolbox >/dev/null 2>&1 || die "AKS mysql-toolbox 가 없다"
  mkdir -p "$WORK"; chmod 700 "$WORK"; umask 077
  out="$WORK/azure-failback-$(date -u +%Y%m%dT%H%M%SZ).sql.gz"
  ign=""; for t in $SESSION_TABLES; do ign="$ign --ignore-table=$DB_NAME.$t --ignore-table=$DB_NAME.$(echo "$t" | tr 'A-Z' 'a-z')"; done
  g1=$(echo 'SELECT REPLACE(@@GLOBAL.gtid_executed, "\n", "")' | azsql)
  log "Azure 덤프 시작"
  kz exec -i mysql-toolbox -- bash -c '
    set -eu; umask 077; f=$(mktemp); trap "rm -f $f" EXIT
    p=$(cat /mnt/secrets/mysql-admin-password); p=${p//\\/\\\\}; p=${p//\"/\\\"}
    printf "[client]\nhost=%s\nport=3306\nuser=mysqladmin\npassword=\"%s\"\nssl-mode=REQUIRED\n" "$1" "$p" > "$f"
    db=$2; shift 2
    mysqldump --defaults-extra-file="$f" --single-transaction --set-gtid-purged=OFF --triggers --routines --events \
      --hex-blob --no-tablespaces --default-character-set=utf8mb4 --add-drop-table "$@" --databases "$db"' \
    _ "$AZ_SERVER.mysql.database.azure.com" "$DB_NAME" $ign | gzip > "$out"
  g2=$(echo 'SELECT REPLACE(@@GLOBAL.gtid_executed, "\n", "")' | azsql)
  why=$(dump_ok "$out") || { rm -f "$out"; die "Azure 덤프 이상: $why"; }
  [ "$g1" = "$g2" ] || { rm -f "$out"; die "덤프하는 동안 Azure에 쓰기가 있었다. 쓰기 차단 확인 후 다시"; }
  echo "Azure 덤프: $out ($(wc -c < "$out")B, sha256 $(sha "$out"))"
  rec_set AZURE_DUMP_FILE "$out"; log "Azure 덤프 끝 ($(wc -c < "$out")B, gtid 그대로)"
}
cmd_rds_refill() {
  local f b s st t
  f=$(rec_get AZURE_DUMP_FILE); [ -n "$f" ] && [ -r "$f" ] || die "Azure 덤프가 없다. 먼저 azure-dump"
  b=$(ka get deploy backend -o jsonpath='{.spec.replicas}' 2>/dev/null || echo "?")
  [ "$b" = 0 ] || die "EKS backend 가 $b 개다. RDS를 덮는 동안 앱이 쓰면 안 된다"
  [ -n "$(rec_get RDS_SNAPSHOT)" ] || echo "경고: 이번 복귀의 RDS 스냅샷 기록이 없다 (rds-snapshot 을 건너뛰었나)" >&2
  s=$(kb get cronjob "$CRONJOB" -o jsonpath='{.spec.suspend}' 2>/dev/null || echo "?")
  if [ "$s" != true ]; then kb patch cronjob "$CRONJOB" -p '{"spec":{"suspend":true}}' >/dev/null && log "평소 백업 멈춤 (덮어쓰는 중의 RDS를 덤프하지 않게)"; fi
  echo "⚠ 되돌릴 수 없는 지점: RDS $DB_NAME 의 앱 테이블을 Azure 덤프로 덮어쓴다 (돌아갈 지점: 스냅샷 $(rec_get RDS_SNAPSHOT | or 없음))"
  [ "${YES_REFILL:-}" = 1 ] || { printf 'RDS 덮어쓰기를 진행할까? [yes/N] '; read -r a; [ "$a" = yes ] || die "중단했다 (RDS는 그대로다)"; }
  log "RDS 덮어쓰기 시작"
  st=$(date +%s)
  gzip -dc "$f" | sanitize | rdssql >/dev/null
  # 세션은 옮기지 않는다(RDS 대소문자 구분 0 / Azure 1). 복귀 뒤 재로그인 (2026-12-19 팀 결정과 같은 방향)
  for t in $SESSION_TABLES; do echo "TRUNCATE TABLE \`$DB_NAME\`.\`$t\`" | rdssql >/dev/null 2>&1 || true; done
  log "RDS 덮어쓰기 끝 ($(( $(date +%s) - st ))초), 세션 테이블 비움"
  echo "다음: verify-failback.sh --before-promote 의 B3 · B4(행 수 · 예매 내용)로 Azure와 같은지 본다"
}
cmd_cleanup() {
  local f
  kb patch cronjob "$CRONJOB" -p '{"spec":{"suspend":false}}' >/dev/null && log "평소 백업 다시 켬"
  # DR 기간에는 덤프가 실패했으므로(RDS 막힘) 새 덤프를 하나 떠서 평소 상태의 출발점으로 삼는다
  bash "$ROOT/dr/backup/backup.sh" run | tee "$WORK/backup-run.txt"
  grep -q '^완료' "$WORK/backup-run.txt" || die "새 덤프가 실패했다. ./dr/backup/backup.sh status 로 확인한 뒤 cleanup 을 다시 한다"
  log "새 덤프 완료 (복귀 뒤 평소 백업 출발점)"
  kz delete pod mysql-toolbox --ignore-not-found >/dev/null 2>&1 || true
  # 백업 평소 상태: MySQL 은 지우므로 read_only ON 으로 맞춘 뒤 down (pilot.sh down 이 read_only ON 을 요구한다)
  [ -z "$(mysql_state)" ] || az mysql flexible-server parameter set -g "$AZ_RG" -s "$AZ_SERVER" -n read_only --value ON -o none
  STRATEGY=backup SKIP_DUMP_AGE=1 cmd_down
  for f in "$(rec_get DUMP_FILE)" "$(rec_get AZURE_DUMP_FILE)"; do [ -n "$f" ] && rm -f "$f"; done
  echo "받은 덤프 · Azure 덤프 파일을 지웠다. RDS에만 있던 예매 파일($(rec_get RDS_ONLY_FILE))은 대조가 끝나면 지운다"
  bash "$ROOT/dr/rds/rds-toolbox.sh" down || true
  log "복귀 정리 끝 (백업 평소 상태)"
}

# ---- 복원 리허설: 임시 서버 (지금 복제 중인 MySQL 은 그대로 둔다) ----
# 임시 서버는 진짜 서버와 같은 서브넷 · 사설 DNS 영역 · SKU · 버전 · 관리자 비밀번호(Key Vault mysql-admin-password)로 만든다
#   → 복원은 실제 측정과 같은 길(EKS rds-toolbox → VPN → 사설 IP)로 한다. 새 비밀은 만들지 않는다
reh_state() { az mysql flexible-server show -g "$AZ_RG" -n "$REH_SERVER" --query state -o tsv 2>/dev/null || true; }
reh_ip() {
  local zid; zid=$(az mysql flexible-server show -g "$AZ_RG" -n "$REH_SERVER" --query "network.[privateDnsZoneResourceId, privateDnsZoneArmResourceId][?@] | [0]" -o tsv)
  az network private-dns record-set a show --ids "$zid/A/$REH_SERVER" --query 'aRecords[0].ipv4Address' -o tsv 2>/dev/null || true
}
cmd_rehearse_up() {
  need az
  [ "$REH_SERVER" != "$AZ_SERVER" ] || die "임시 서버 이름이 진짜 서버와 같다"
  if [ "$(reh_state)" = Ready ]; then echo "임시 서버 $REH_SERVER 가 이미 있다(Ready). 만들기는 건너뛴다"; return 0; fi
  local j sub zone sku tier ver zn size pw st
  j=$(az mysql flexible-server show -g "$AZ_RG" -n "$AZ_SERVER" -o json) || die "진짜 서버 $AZ_SERVER 를 읽지 못했다 (설정을 따라 만든다)"
  # 구분자 | (영역이 비어 있어도 칸이 밀리지 않게)
  IFS='|' read -r sub zone sku tier ver zn size < <(python3 -c 'import sys,json; s=json.load(sys.stdin); n=s["network"]; print("|".join(str(x) for x in (n["delegatedSubnetResourceId"], n.get("privateDnsZoneResourceId") or n.get("privateDnsZoneArmResourceId") or "", s["sku"]["name"], s["sku"]["tier"], s["version"], s.get("availabilityZone") or "", s["storage"]["storageSizeGb"])))' <<< "$j")
  [ -n "$sub" ] && [ -n "$zone" ] && [ -n "$size" ] || die "진짜 서버 설정을 읽지 못했다 (서브넷 · 사설 DNS · 크기)"
  pw=$(kv_secret show --vault-name "$KEY_VAULT" -n mysql-admin-password --query value -o tsv 2>/dev/null | tr -d '\r\n') \
    || die "Key Vault $KEY_VAULT 에서 관리자 비밀번호를 못 읽었다 (허용 IP 목록을 바꾸는 권한 · 비밀 역할 확인)"
  [ -n "$pw" ] || die "Key Vault 관리자 비밀번호가 비어 있다"
  echo "임시 서버: $REH_SERVER ($sku $tier, MySQL $ver, 영역 ${zn:-?}, ${size}GB)  서브넷 · 사설 DNS 는 $AZ_SERVER 와 같음"
  ask "임시 MySQL $REH_SERVER 를 만든다 (카톡방에 공지했다)."
  log "[리허설] 임시 서버 생성 시작 $REH_SERVER"; st=$(date +%s)
  # 비밀번호는 az 인자로만 넘긴다(파일 · 화면에 남기지 않는다)
  az mysql flexible-server create -g "$AZ_RG" -n "$REH_SERVER" -l koreacentral --tier "$tier" --sku-name "$sku" --version "$ver" \
    --storage-size "$size" ${zn:+--zone "$zn"} --high-availability Disabled --backup-retention 1 \
    --subnet "$sub" --private-dns-zone "$zone" --admin-user mysqladmin --admin-password "$pw" \
    --tags purpose=dr-backup-rehearsal --yes -o none --only-show-errors
  unset pw
  [ "$(reh_state)" = Ready ] || die "임시 서버 상태가 $(reh_state | or 없음) 다"
  log "[리허설] 임시 서버 생성 끝 ($(( $(date +%s) - st ))초)"
  # 진짜 서버와 같은 파라미터 (azure/core locals.tf: GIPK OFF)
  az mysql flexible-server parameter set -g "$AZ_RG" -s "$REH_SERVER" -n sql_generate_invisible_primary_key --value OFF -o none --only-show-errors
  lct_check "$REH_SERVER"
}
cmd_rehearse_down() {
  local f
  if [ -n "$(reh_state)" ]; then
    ask "임시 MySQL $REH_SERVER 를 지운다 (카톡방에 공지했다)."
    az mysql flexible-server delete -g "$AZ_RG" -n "$REH_SERVER" --yes -o none --only-show-errors
    log "[리허설] 임시 서버 삭제 $REH_SERVER"
  else echo "임시 서버 $REH_SERVER 없음"; fi
  f=$(rec_get DUMP_FILE); [ -n "$f" ] && rm -f "$f" && echo "받은 덤프를 지웠다: $f"
  echo "rds-toolbox 는 다른 작업에도 쓰므로 남겨 둔다. 다 끝났으면: bash dr/rds/rds-toolbox.sh down"
}
cmd_rehearse() {
  need az kubectl gzip python3
  local t0 ip; t0=$(date +%s)
  export BACKUP_REC="$LOG_DIR/backup-rehearsal.env"; REC=$BACKUP_REC
  log "[리허설] 시작 (임시 서버 $REH_SERVER, 진짜 서버 $AZ_SERVER 는 건드리지 않음)"
  cmd_rehearse_up
  ip=$(reh_ip); [ -n "$ip" ] || die "임시 서버 사설 IP 를 찾지 못했다 (사설 DNS 영역 A 레코드)"
  echo "임시 서버 사설 IP: $ip"
  ka get pod rds-toolbox >/dev/null 2>&1 || bash "$ROOT/dr/rds/rds-toolbox.sh" up
  cmd_fetch
  # 복원은 restore 와 같은 코드. 서버만 임시 서버로, AKS 는 없으므로 EKS 경로로
  AZ_SERVER=$REH_SERVER AZ_MYSQL_IP=$ip KCTX_AZURE=__none__ YES=1 bash "$0" restore
  log "[리허설] 끝까지 ($(( $(date +%s) - t0 ))초). 기록: $REC"
  echo "--- 리허설 기록"; cat "$REC"
  cmd_rehearse_down
}

case "${1:-}" in
  status) cmd_status ;;
  dump-age) cmd_dump_age ;;
  down) cmd_down ;;
  mysql-up) cmd_mysql_up ;;
  up) cmd_up ;;
  fetch) cmd_fetch ;;
  restore) cmd_restore ;;
  rds-snapshot) cmd_rds_snapshot ;;
  rds-extract) cmd_rds_extract ;;
  azure-dump) cmd_azure_dump ;;
  rds-refill) cmd_rds_refill ;;
  cleanup) cmd_cleanup ;;
  rehearse) cmd_rehearse ;;
  rehearse-up) cmd_rehearse_up ;;
  rehearse-down) REC=$LOG_DIR/backup-rehearsal.env; cmd_rehearse_down ;;
  *) sed -n '2,27p' "$0"; exit 2 ;;
esac
