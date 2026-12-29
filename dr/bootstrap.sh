#!/usr/bin/env bash
# DR 구성 점검 · 채우기: 인프라를 처음 세팅했거나 다시 만든 뒤, DR에 필요한 것이 다 있는지 보고 빠진 것을 채운다
#
#   ./dr/bootstrap.sh            (= status) 읽기만. 항목마다 OK · MISSING · WARN · INFO
#   ./dr/bootstrap.sh apply      빠진 것 중 스크립트로 채울 수 있는 것만 채운다. 여러 번 돌려도 안전하다
#
# 세 묶음
#   A 로컬 준비     설정 파일(dr-check.env · dr-verify.env), 실행 권한, 도구, kubectl 컨텍스트
#   B Terraform     스위치, Route 53 헬스 체크, 점검 페이지, App Gateway 오류 페이지, RDS 아웃바운드
#                   → 여기는 확인만 한다. MISSING 이면 알려 주는 스택을 apply 한다(공유 스택은 -target, 팀과 시간 맞춤)
#   C Terraform 밖  Key Vault 운영자 IP, Azure read_only, 정방향 복제, 진단 DaemonSet, heartbeat 기록기
#                   → apply 가 채운다(정방향 복제 시작은 팀 스크립트라 안내만)
#
# 처음 세팅 순서는 dr/README.md
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd); D="$ROOT/dr"
MODE=${1:-status}
case "$MODE" in status|apply) ;; *) sed -n 2,14p "$0"; exit 1 ;; esac
_strategy_env=${STRATEGY:-}   # STRATEGY=pilot bash dr/bootstrap.sh 처럼 앞에 준 값이 설정 파일보다 먼저
[ -f "$D/check/dr-check.env" ] && . "$D/check/dr-check.env"
[ -f "$D/verify/dr-verify.env" ] && . "$D/verify/dr-verify.env"
[ -n "$_strategy_env" ] && STRATEGY=$_strategy_env   # 두 설정 파일 모두 STRATEGY 를 적어 둔다
REGION=${AWS_REGION:-ap-northeast-2}; KCTX_AWS=${KCTX_AWS:-dr-aws}; KCTX_AZURE=${KCTX_AZURE:-dr-azure}
AZ_RG=${AZ_RG:-${AZURE_RG:-}}; AZ_SERVER=${AZURE_MYSQL_NAME:-}
KEY_VAULT=${KEY_VAULT:-kv-otuticket-dev-uhyw}
MISSING=0
r() { printf '%-8s %-34s %s\n' "$1" "$2" "$3"; [ "$1" = MISSING ] && MISSING=$((MISSING+1)); return 0; }
apply() { [ "$MODE" = apply ]; }
has() { command -v "$1" >/dev/null 2>&1; }
code() { curl -s -o /dev/null -w '%{http_code}' --max-time 8 "$@"; }
tf_out() { (cd "$ROOT/$1" && terraform output -raw "$2" 2>/dev/null) || true; }
azsql() { bash "$D/rds/failback-rds.sh" az-sql 2>/dev/null; }

echo "== A. 로컬 준비"
for f in check/dr-check.env verify/dr-verify.env; do
  if [ -f "$D/$f" ]; then r OK "설정 $f" "있음"
  elif apply; then cp "$D/$f.example" "$D/$f"; r MISSING "설정 $f" "예시에서 복사했다. 값을 채운다(git 제외 파일)"
  else r MISSING "설정 $f" "없음: cp dr/$f.example dr/$f 후 값 채우기"; fi
done
nx=$(find "$D" -type f \( -name '*.sh' -o -name 'traffic.py' \) ! -perm -u+x 2>/dev/null)
if [ -z "$nx" ]; then r OK "실행 권한" "모든 스크립트"
elif apply; then echo "$nx" | xargs chmod +x; r OK "실행 권한" "붙였다 ($(echo "$nx" | wc -l | tr -d ' ')개)"
else r MISSING "실행 권한" "$(echo "$nx" | wc -l | tr -d ' ')개 없음 (apply 가 붙인다)"; fi
for t in aws az kubectl terraform python3 curl; do has "$t" && r OK "도구 $t" "있음" || r MISSING "도구 $t" "설치 필요"; done
b44=""; for b in /opt/homebrew/bin/bash /usr/local/bin/bash bash; do v=$("$b" -c 'echo ${BASH_VERSINFO[0]}${BASH_VERSINFO[1]}' 2>/dev/null) && [ "${v:-0}" -ge 44 ] && { b44=$b; break; }; done
[ -n "$b44" ] && r OK "bash 4.4 이상" "$b44 (팀 mysql-*.sh 용)" || r MISSING "bash 4.4 이상" "brew install bash (팀 mysql-*.sh 가 필요)"
STRATEGY=${STRATEGY:-warm}; echo "전략: $STRATEGY"
for c in "$KCTX_AWS" "$KCTX_AZURE"; do
  if [ "$STRATEGY" = pilot ] && [ "$c" = "$KCTX_AZURE" ]; then r INFO "kubectl 컨텍스트 $c" "파일럿: 평소 AKS 없음 (pilot.sh up 이 다시 받는다)"; continue; fi
  kubectl config get-contexts -o name 2>/dev/null | grep -qx "$c" && r OK "kubectl 컨텍스트 $c" "있음" \
    || r MISSING "kubectl 컨텍스트 $c" "aws eks update-kubeconfig --alias dr-aws / az aks get-credentials --context dr-azure"
done
if [ "$STRATEGY" = pilot ]; then
  has kubelogin && r OK "도구 kubelogin" "있음 (파일럿 재생성)" || r MISSING "도구 kubelogin" "brew install Azure/kubelogin/kubelogin (파일럿 재생성)"
  [ -n "${TF_VAR_infra_vpn_shared_keys:-}" ] && r OK "VPN PSK" "TF_VAR_infra_vpn_shared_keys 있음" || r INFO "VPN PSK" "없음 (파일럿 전환 · plan 전에 source <dr-handoff>/files/scripts/psk-env.sh)"
  if grep -q '{MY_OBJECT_ID}' "$ROOT/azure/core/terraform.tfvars" 2>/dev/null || ! grep -Eq '^[[:space:]]*t1[[:space:]]*=[[:space:]]*"[0-9]' "$ROOT/azure/core/env.dev.tfvars" 2>/dev/null
  then r MISSING "azure/core 실제 값" "관리자 object ID · VPN 터널 IP 가 비었다 (팀장 dr-handoff 묶음 값)"; else r OK "azure/core 실제 값" "관리자 object ID · VPN 터널 IP 있음"; fi
  ov=${PILOT_APP_OVERLAY:-$D/pilot/aks-standby}
  if [ -f "$ov/kustomization.yaml" ] && kubectl kustomize "$ov" >/dev/null 2>&1; then r OK "앱 대기 overlay" "${ov#$ROOT/} (웹 2 · WAS 1)"; else r MISSING "앱 대기 overlay" "$ov 없음 또는 kustomize 실패"; fi
  ps=$(bash "$D/pilot/pilot.sh" status 2>/dev/null | sed -n 's/^결론: //p')
  case "$ps" in 파일럿\ 평소*) r OK "파일럿 평소 상태" "$ps" ;; "") r WARN "파일럿 평소 상태" "조회 실패" ;; *) r WARN "파일럿 평소 상태" "$ps (평소로: pilot.sh down)" ;; esac
fi
[ -n "${SMOKE_PASSWORD:-}" ] && r OK "테스트 계정 비밀번호" "SMOKE_PASSWORD 있음" || r INFO "테스트 계정 비밀번호" "SMOKE_PASSWORD 없음 (스모크 · 트래픽 발생기 실행 때 export)"

echo; echo "== B. Terraform (확인만)"
if [ -n "${SWITCH_URL:-}" ] && v=$(curl -s --max-time 8 "$SWITCH_URL") && [[ "$v" =~ ^(ALLOW|DENY) ]]; then r OK "스위치" "$v ($SWITCH_URL)"
else r MISSING "스위치" "읽기 실패 → azure/dr-switch apply, dr-check.env SWITCH_URL"; fi
for n in AWS SWITCH AZURE; do
  id=$(eval echo "\${R53_HC_$n:-}")
  if [ -n "$id" ] && aws route53 get-health-check --health-check-id "$id" >/dev/null 2>&1; then r OK "Route 53 헬스 체크 $n" "$id"
  else r MISSING "Route 53 헬스 체크 $n" "없음 → aws/50-edge apply, dr-check.env R53_HC_$n"; fi
done
host=${CERT_HOST:-${SERVICE_DOMAIN:-}}
if [ -n "$host" ] && curl -s --max-time 8 "https://$host/maintenance/index.html" | grep -q 점검; then r OK "점검 페이지 (CloudFront · S3)" "https://$host/maintenance/index.html"
else r MISSING "점검 페이지 (CloudFront · S3)" "→ aws/50-edge apply (dr_maintenance)"; fi
mu=$(tf_out azure/dr-switch maintenance_url)
if [ -n "$mu" ] && curl -s --max-time 8 "$mu" | grep -q 점검; then r OK "점검 페이지 (Blob)" "$mu"
else r MISSING "점검 페이지 (Blob)" "→ azure/dr-switch apply"; fi
if [ -n "$AZ_RG" ] && [ -n "${AZ_APPGW:-}" ]; then
  e=$(az network application-gateway show -g "$AZ_RG" -n "$AZ_APPGW" --query "customErrorConfigurations[?statusCode=='HttpStatus502'].customErrorPageUrl | [0]" -o tsv 2>/dev/null)
  if [ -n "$e" ]; then r OK "App Gateway 502 오류 페이지" "$e"
  elif [ "${STRATEGY:-warm}" = pilot ] && [ -z "$(az network application-gateway list -g "$AZ_RG" --query '[0].name' -o tsv 2>/dev/null)" ]; then
    # 파일럿 평소에는 App Gateway 가 없다. 재생성 때 Terraform 이 dr-switch 의 maintenance_url 로 다시 넣는다(tfvars 에 빈 값을 적으면 빠진다)
    [ -n "$mu" ] && ! grep -Eq '^[[:space:]]*dr_appgw_error_page_url[[:space:]]*=[[:space:]]*""' "$ROOT/azure/core/env.dev.tfvars" 2>/dev/null \
      && r OK "App Gateway 502 오류 페이지" "파일럿: App Gateway 없음, 재생성 때 dr-switch 값으로 들어감" \
      || r MISSING "App Gateway 502 오류 페이지" "azure/dr-switch 출력값을 못 읽거나 env.dev.tfvars 에 빈 값이 있다"
  else r MISSING "App Gateway 502 오류 페이지" "→ azure/core apply -target=module.edge (dr_appgw_error_page_url)"; fi
else r WARN "App Gateway 502 오류 페이지" "dr-verify.env AZ_RG · AZ_APPGW 를 채우면 확인한다"; fi
eg=$(aws ec2 describe-security-group-rules --region "$REGION" \
      --query "SecurityGroupRules[?IsEgress && FromPort==\`3306\` && starts_with(Description || '', 'DR failback')].CidrIpv4 | [0]" --output text 2>/dev/null | grep -v '^None$' | head -1)   # 페이지마다 결과가 나와 None 을 거른다
[ -n "$eg" ] && [ "$eg" != None ] && r OK "RDS → Azure 3306 아웃바운드" "$eg" || r MISSING "RDS → Azure 3306 아웃바운드" "→ aws/15-vpn apply -target=aws_vpc_security_group_egress_rule.db_to_azure_mysql"

echo; echo "== C. Terraform 밖"
ip=$(curl -s --max-time 5 https://checkip.amazonaws.com | tr -d '[:space:]')
if [ -n "$ip" ] && az keyvault network-rule list -n "$KEY_VAULT" --query 'ipRules[].value' -o tsv 2>/dev/null | grep -q "^$ip"; then r OK "Key Vault 운영자 IP" "$ip"
elif [ -n "$ip" ] && apply; then az keyvault network-rule add -n "$KEY_VAULT" --ip-address "$ip/32" -o none && r OK "Key Vault 운영자 IP" "$ip/32 추가 (테스트 기간, azure/core 전체 apply 때 지워질 수 있음)"
else r MISSING "Key Vault 운영자 IP" "${ip:-?} 없음 (apply 가 넣는다)"; fi

ok_tb=0
if [ "$STRATEGY" = pilot ]; then
  # AKS 가 없으니 EKS rds-toolbox → VPN 경로로 Azure MySQL 을 본다
  kubectl --context "$KCTX_AWS" -n "${TOOLBOX_NS:-ticketing}" get pod rds-toolbox >/dev/null 2>&1 && ok_tb=1
  [ $ok_tb = 1 ] && r OK "Azure MySQL 조회 경로" "EKS rds-toolbox → VPN (파일럿)" || r WARN "Azure MySQL 조회 경로" "rds-toolbox 없음 → ./dr/rds/rds-toolbox.sh up 뒤 다시 (복제 확인용)"
else
  kubectl --context "$KCTX_AZURE" -n "${TOOLBOX_NS:-ticketing}" get pod "${TOOLBOX_POD:-mysql-toolbox}" >/dev/null 2>&1 && ok_tb=1
  [ $ok_tb = 1 ] && r OK "AKS mysql-toolbox" "있음" || r MISSING "AKS mysql-toolbox" "kubectl --context $KCTX_AZURE apply -f azure/core/modules/data/scripts/mysql-toolbox.yaml"
fi

sw=$(curl -s --max-time 8 "${SWITCH_URL:-x}" 2>/dev/null | head -c 5)
ro=$(az mysql flexible-server parameter show -g "$AZ_RG" -s "$AZ_SERVER" -n read_only --query value -o tsv 2>/dev/null)
if [ "$ro" = ON ]; then r OK "Azure MySQL read_only" "ON (평소)"
elif [ -z "$ro" ]; then r WARN "Azure MySQL read_only" "조회 실패 (dr-check.env AZURE_RG · AZURE_MYSQL_NAME)"
elif [ "$sw" != ALLOW ]; then r WARN "Azure MySQL read_only" "OFF 이고 스위치가 ${sw:-?}: DR 진행 중일 수 있어 건드리지 않는다"
elif apply; then az mysql flexible-server parameter set -g "$AZ_RG" -s "$AZ_SERVER" -n read_only --value ON -o none && r OK "Azure MySQL read_only" "ON 으로 바꿨다"
else r MISSING "Azure MySQL read_only" "OFF (평소에는 ON. apply 가 바꾼다)"; fi

if [ $ok_tb = 1 ]; then
  rep=$(echo 'SELECT CONCAT(c.SERVICE_STATE, "/", a.SERVICE_STATE) FROM performance_schema.replication_connection_status c, performance_schema.replication_applier_status a' | azsql | head -1)
  case "$rep" in
    ON/ON) r OK "정방향 복제 RDS → Azure" "IO · SQL 모두 ON" ;;
    "") r MISSING "정방향 복제 RDS → Azure" "복제 설정 없음 → 팀 mysql-replication-start.sh (azure/core/modules/data/scripts)" ;;
    *) r MISSING "정방향 복제 RDS → Azure" "$rep → mysql-replication-status.sh 로 원인 확인" ;;
  esac
  hb=$(echo 'SELECT TIMESTAMPDIFF(SECOND, MAX(ts), UTC_TIMESTAMP()) FROM dr_probe.heartbeat' | azsql | head -1)
else r WARN "정방향 복제 RDS → Azure" "Azure MySQL 조회 경로가 없어 확인 못 함"; hb=""; fi

n=$(kubectl --context "$KCTX_AWS" get nodes --no-headers 2>/dev/null | wc -l | tr -d ' ')
d=$(kubectl --context "$KCTX_AWS" -n dr-diag get pods -l app=dr-diag --field-selector=status.phase=Running --no-headers 2>/dev/null | wc -l | tr -d ' ')
if [ "${n:-0}" -gt 0 ] && [ "$d" -ge "$n" ]; then r OK "진단 DaemonSet (EKS)" "$d/$n 노드"
elif apply; then kubectl --context "$KCTX_AWS" apply -f "$D/diag/dr-diag.yaml" >/dev/null && r OK "진단 DaemonSet (EKS)" "적용했다. 잠시 뒤 Running"
else r MISSING "진단 DaemonSet (EKS)" "$d/${n:-?} 노드 (apply 가 적용한다)"; fi

pr=$(kubectl --context "$KCTX_AWS" -n dr-diag get deploy dr-probe -o jsonpath='{.status.readyReplicas}' 2>/dev/null)
if [ "${pr:-0}" -ge 1 ] && [ -n "$hb" ] && [ "$hb" != NULL ] && [ "$hb" -le "${MAX_HEARTBEAT_AGE:-60}" ]; then r OK "heartbeat 기록기 dr-probe" "Azure 마지막 줄 ${hb}초 전"
elif [ "${pr:-0}" -ge 1 ] && [ -z "$hb" ]; then r WARN "heartbeat 기록기 dr-probe" "파드 Ready, Azure 쪽은 확인 못 함"
elif apply; then
  echo "   dr-probe 설치: rds-toolbox up → probe.sh setup → rds-toolbox down"
  bash "$D/rds/rds-toolbox.sh" up >/dev/null && bash "$D/probe/probe.sh" setup; bash "$D/rds/rds-toolbox.sh" down >/dev/null
  r OK "heartbeat 기록기 dr-probe" "setup 을 돌렸다 (위 결과 확인)"
else r MISSING "heartbeat 기록기 dr-probe" "파드 ${pr:-0}, Azure 마지막 줄 ${hb:-?}초 전 (apply 가 setup 한다)"; fi

# 평소 백업: RDS 덤프 → Azure Blob (15분마다). 설치는 Secrets Manager 계정이 필요해 setup 을 따로 돌린다
ls_ok=$(kubectl --context "$KCTX_AWS" -n dr-backup get cronjob rds-dump -o jsonpath='{.status.lastSuccessfulTime}' 2>/dev/null)
if [ -n "$ls_ok" ]; then
  age=$(python3 -c "import sys,datetime as d;print(int((d.datetime.now(d.timezone.utc)-d.datetime.fromisoformat(sys.argv[1].replace('Z','+00:00'))).total_seconds()//60))" "$ls_ok" 2>/dev/null)
  if [ "${age:-999}" -le "${MAX_BACKUP_AGE_MIN:-30}" ]; then r OK "평소 백업 rds-dump" "마지막 성공 ${age}분 전"
  else r WARN "평소 백업 rds-dump" "마지막 성공 ${age:-?}분 전 (기준 ${MAX_BACKUP_AGE_MIN:-30}분). backup.sh status 로 확인"; fi
elif kubectl --context "$KCTX_AWS" -n dr-backup get cronjob rds-dump >/dev/null 2>&1; then
  r WARN "평소 백업 rds-dump" "CronJob 있음, 성공 기록 없음. backup.sh run 으로 확인"
else r MISSING "평소 백업 rds-dump" "CronJob 없음: azure/dr-backup apply → backup.sh setup"; fi

echo
if [ "$MISSING" -eq 0 ]; then echo "결론: DR 구성 준비됨. 다음은 ./dr/check/dr-status.sh --precheck"
else echo "결론: MISSING $MISSING 개. B 묶음은 알려 준 Terraform 스택을 apply, 나머지는 ./dr/bootstrap.sh apply"; fi
