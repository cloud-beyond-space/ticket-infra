#!/usr/bin/env bash
# 파일럿 라이트: 평소 Azure는 MySQL(복제 중) · VPN · 공인 IP만 두고, AKS 와 Application Gateway 는 지운다
#
#   ./dr/pilot/pilot.sh status   AKS · App Gateway · 공인 IP · Azure MySQL 조회 경로
#   ./dr/pilot/pilot.sh plan     재생성 plan 만 만들고 검사한다(바꾸는 것 없음). 지우기 전에 "변경 0건"을 확인하는 데도 쓴다
#   ./dr/pilot/pilot.sh up       재생성: azure/core plan → 검사 → apply → kubeconfig → Argo CD → 앱 · mysql-toolbox 대기
#   ./dr/pilot/pilot.sh down     평소 상태로: AKS 삭제 → App Gateway 삭제 (공인 IP 20.41.107.87 은 남긴다)
#
# 필요한 것 (값은 git 에 두지 않는다)
#   azure/core/terraform.tfvars · env.dev.tfvars 에 팀장이 준 실제 값(관리자 object ID, VPN 터널 IP t1 · t2)
#   TF_VAR_infra_vpn_shared_keys   VPN PSK. 팀장 묶음의 psk-env.sh 를 source 하면 Azure VPN 연결 리소스에서 읽어 넣는다
#                                  (서울과 무관. AKS 만 target 해도 platform → network depends_on 때문에 필요)
#   PILOT_APP_OVERLAY              AKS 대기 overlay 폴더. 기본 dr/pilot/aks-standby (웹 2 · WAS 1, 앱 저장소에 AKS overlay 가 없어 웜 AKS 에서 떠 둔 것)
#   PILOT_BACKEND_REPLICAS         overlay 의 backend 개수를 이 값으로 바꿔 넣는다. 비우면 overlay 그대로(1)
#                                  백업 전략은 0 을 준다(복원 전의 빈 DB 에 앱이 붙지 않게)
#   az login, kubelogin, terraform 1.17+, kubectl
#
# 팀장 확인 사항 (2026-12-20 dr-handoff)
#   - Key Vault 허용 IP 는 -var 로 목록 전체를 넘겨야 한다. 안 넘기면 빈 목록이 적용돼 허용 IP 가 전부 지워진다
#   - AKS 를 지우기 전에 ticketing 네임스페이스와 bootstrap-argocd(state)를 먼저 지운다 (PDB 로 노드 풀 삭제가 막힌 적 있음,
#     AKS 를 먼저 지우면 Argo CD state 에 옛 릴리스가 남는다)
#   - core apply 첫 시도가 Data Collection Rule 400 으로 실패할 수 있다. 다시 apply 하면 통과
#   - 재생성 예상 약 17분(App Gateway 10.5분, AKS 4분, 노드 풀 2분, 차례로) + Argo CD 1.5분
#
# 안전장치
#   - plan 의 변경이 허용 목록(AKS · 노드 풀 · AKS 관련 역할 할당 · 모니터 연결 · App Gateway · backend federated credential) 밖에 하나라도 있으면 apply 하지 않는다
#     특히 VPN · MySQL · Key Vault · 네트워크는 절대 바뀌면 안 된다
#   - down 은 Azure read_only ON(복제본)이고 Azure backend 가 1 이하(대기 상태)일 때만 한다
#
# 시각은 dr/dr-logs/pilot.log 에 남긴다. 실제 장애 때는 이 시간이 전부 RTO 에 들어간다
set -Eeuo pipefail   # -E: 함수 안 오류에도 ERR trap 메시지
trap 'echo "오류: ${BASH_SOURCE[0]##*/} ${LINENO}줄에서 멈췄다 (명령: $BASH_COMMAND)" >&2' ERR

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
[ -f "$ROOT/dr/check/dr-check.env" ] && . "$ROOT/dr/check/dr-check.env"
LOG_DIR="$ROOT/dr/dr-logs"; LOG="$LOG_DIR/pilot.log"; WORK="$LOG_DIR/pilot"
CORE="$ROOT/azure/core"; ARGO="$ROOT/azure/bootstrap-argocd"
AZ_RG=${AZ_RG:-OverTheUniverse-TicketService-dev-rg-core}
AZ_AKS=${AZ_AKS:-OverTheUniverse-TicketService-dev-aks-main}
AZ_SERVER=${AZ_SERVER:-otuticket-dev-uhyw-mysql}
AZ_PIP=${AZ_PIP:-}
KCTX_AZURE=${KCTX_AZURE:-dr-azure}; NS=${APP_NS:-ticketing}
KEY_VAULT=${KEY_VAULT:-kv-otuticket-dev-uhyw}
PILOT_APP_OVERLAY=${PILOT_APP_OVERLAY:-$ROOT/dr/pilot/aks-standby}
TF_ENV=${TF_ENV:-dev}
READY_TIMEOUT=${READY_TIMEOUT:-1200}

die() { echo "오류: $*" >&2; exit 1; }
now() { date -u +%Y-%m-%dT%H:%M:%SZ; }
kst() { TZ=Asia/Seoul date +%H:%M:%S; }
log() { mkdir -p "$LOG_DIR"; printf '%s\t%s KST\t[pilot]\t%s\n' "$(now)" "$(kst)" "$*" | tee -a "$LOG"; }
ask() { [ "${YES:-}" = 1 ] && return 0; printf '%s 계속할까? [yes/N] ' "$1"; read -r a; [ "$a" = yes ] || die "중단했다"; }
kz() { kubectl --context "$KCTX_AZURE" -n "$NS" --request-timeout=20s "$@"; }
need() { for c in "$@"; do command -v "$c" >/dev/null 2>&1 || die "$c 명령이 없다"; done; }

aks_state()   { az aks show -g "$AZ_RG" -n "$AZ_AKS" --query provisioningState -o tsv 2>/dev/null || true; }
agw_name()    { az network application-gateway list -g "$AZ_RG" --query '[0].name' -o tsv 2>/dev/null || true; }
pip_line()    { az network public-ip list -g "$AZ_RG" --query "[?contains(name,'pip-appgw')].[name,ipAddress]" -o tsv 2>/dev/null | head -1; }
ro_value()    { az mysql flexible-server parameter show -g "$AZ_RG" -s "$AZ_SERVER" -n read_only --query value -o tsv 2>/dev/null || true; }

status() {
  local a g
  a=$(aks_state); g=$(agw_name)
  echo "AKS $AZ_AKS: ${a:-없음}"
  if [ -n "$g" ]; then echo "App Gateway $g: $(az network application-gateway show -g "$AZ_RG" -n "$g" --query operationalState -o tsv 2>/dev/null)"; else echo "App Gateway: 없음"; fi
  echo "공인 IP: $(pip_line | tr '\t' ' ')"
  echo "Azure MySQL read_only: $(ro_value) (ON = 복제본)"
  echo "Azure MySQL 조회 경로: $(bash "$ROOT/dr/rds/failback-rds.sh" az-path 2>/dev/null || echo ?) (aks = mysql-toolbox, eks = rds-toolbox → VPN)"
  if [ -z "$a" ] && [ -z "$g" ]; then echo "결론: 파일럿 평소 상태"; elif [ -n "$a" ] && [ -n "$g" ]; then echo "결론: AKS · App Gateway 있음 (웜 또는 전환 중)"; else echo "결론: 한쪽만 있음. 확인 필요"; fi
}

tf_init() {  # $1 = 폴더
  [ -d "$1/.terraform" ] || terraform -chdir="$1" init -input=false -backend-config="env.$TF_ENV.backend.hcl" >/dev/null
}


# plan 검사: 허용 목록 밖의 변경, 또는 지우기만 하는 변경이 있으면 실패
check_plan() {  # $1 = plan 파일
  terraform -chdir="$CORE" show -json "$1" > "$WORK/plan.json"
  python3 - "$WORK/plan.json" <<'PY'
import json, re, sys
p = json.load(open(sys.argv[1]))
allow = [
  r'^module\.platform\.',                                        # AKS, 노드 풀, AGIC · 관리 ID 역할 할당, Container Insights 연결
  r'^module\.edge\.azurerm_application_gateway\.this$',
  r'^module\.data\.azurerm_federated_identity_credential\.backend(\[.*\])?$',  # 새 AKS OIDC 발급자
]
keep = [r'azurerm_log_analytics_workspace', r'azurerm_user_assigned_identity']   # 있던 것은 지우면 안 된다
ok, bad = [], []
for rc in p.get('resource_changes', []):
    a = rc['change']['actions']
    if a in (['no-op'], ['read']): continue
    addr = rc['address']
    allowed = any(re.search(x, addr) for x in allow)
    # AKS 를 지우면 Azure 가 apiserver 서브넷의 위임(Microsoft.ContainerService/managedClusters)을 같이 푼다.
    # 다시 만들 때 Terraform 이 위임만 다시 거는 update 는 허용한다(주소 범위 등 다른 속성이 바뀌면 허용하지 않는다)
    if not allowed and addr == 'module.network.azurerm_subnet.this["apiserver"]' and a == ['update']:
        b, af = rc['change'].get('before') or {}, rc['change'].get('after') or {}
        diff = sorted(k for k in set(b) | set(af) if k != 'delegation' and b.get(k) != af.get(k) and k not in (rc['change'].get('after_unknown') or {}))
        dl = [d.get('service_delegation', [{}])[0].get('name') for d in (af.get('delegation') or [])]
        if not diff and dl == ['Microsoft.ContainerService/managedClusters']: allowed = True
    if allowed and 'delete' in a and any(re.search(k, addr) for k in keep): allowed = False
    (ok if allowed else bad).append(f"{'/'.join(a):16} {addr}")
print(f"허용 변경 {len(ok)}건")
for l in ok: print("  " + l)
if bad:
    print(f"허용 밖 변경 {len(bad)}건 → apply 하지 않는다")
    for l in bad: print("  " + l)
    sys.exit(1)
PY
}

plan() {
  need terraform az python3
  mkdir -p "$WORK"; tf_init "$CORE"
  [ -n "${TF_VAR_infra_vpn_shared_keys:-}" ] || die "TF_VAR_infra_vpn_shared_keys 가 없다(VPN PSK). 없으면 VPN 연결을 바꾸는 plan 이 나온다"
  for k in t1 t2; do
    grep -Eq "^[[:space:]]*${k}[[:space:]]*=[[:space:]]*\"([0-9]{1,3}\.){3}[0-9]{1,3}\"" "$CORE/env.$TF_ENV.tfvars" \
      || die "env.$TF_ENV.tfvars 에 VPN 터널 $k IP 가 없다(주석 · 자리표시자). 이대로면 VPN 연결을 지우는 plan 이 나온다"
  done
  ! grep -q '{MY_OBJECT_ID}' "$CORE/terraform.tfvars" || die "terraform.tfvars 관리자 object ID 가 자리표시자다(팀장 묶음 값)"
  # Key Vault 허용 IP: 현재 목록 + 이 PC. -var 는 목록을 통째로 덮어쓰므로 전체를 넘긴다
  local myip kvips ipsjson
  myip=$(curl -4 -s --max-time 15 https://ifconfig.me || true)
  printf '%s' "$myip" | grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}$' || die "공용 IPv4 를 알아내지 못했다"
  kvips=$(az keyvault show -n "$KEY_VAULT" --query "properties.networkAcls.ipRules[].value" -o tsv) || die "Key Vault 허용 IP 를 읽지 못했다"
  ipsjson=$(printf '%s\n%s\n' "$kvips" "$myip" | python3 -c 'import sys,json; f=lambda s: s[:-3] if s.endswith("/32") else s; print(json.dumps(sorted({f(l.strip()) for l in sys.stdin if l.strip()})))')
  echo "$ipsjson" > "$WORK/kv-ips.json"
  local vars=(-var-file="env.$TF_ENV.tfvars" -var "data_key_vault_allowed_ips=$ipsjson")
  terraform -chdir="$CORE" plan -input=false -lock-timeout=60s -out="$WORK/core.tfplan" "${vars[@]}" \
    -target=module.platform -target=module.edge.azurerm_application_gateway.this \
    -target=module.data.azurerm_federated_identity_credential.backend > "$WORK/core-plan.txt" \
    || { tail -30 "$WORK/core-plan.txt"; die "plan 실패 (전체: $WORK/core-plan.txt)"; }
  grep -E '^Plan:|No changes' "$WORK/core-plan.txt" || true
  check_plan "$WORK/core.tfplan" || { rm -f "$WORK/core.tfplan" "$WORK/plan.json"; return 1; }
  [ "${KEEP_PLAN:-}" = 1 ] || [ "${FOR_APPLY:-}" = 1 ] || rm -f "$WORK/core.tfplan" "$WORK/plan.json"
}

wait_for() {  # $1 = 설명, $2.. = 성공하면 0 인 명령
  local what=$1; shift; local end=$(( $(date +%s) + READY_TIMEOUT ))
  until "$@" >/dev/null 2>&1; do
    [ "$(date +%s)" -lt "$end" ] || die "$what: ${READY_TIMEOUT}초 안에 안 됨"
    sleep 10
  done
}
deploy_ready() { [ "$(kz get deploy "$1" -o jsonpath='{.status.availableReplicas}' 2>/dev/null)" -ge "${2:-1}" ]; }

up() {
  need terraform az kubectl kubelogin python3
  [ -z "$(aks_state)" ] || { echo "AKS 가 이미 있다($(aks_state)). 재생성은 건너뛰고 접속 · Argo CD · 도구만 맞춘다"; SKIP_TF=1; }
  log "재생성 시작"
  if [ -z "${SKIP_TF:-}" ]; then
    FOR_APPLY=1 plan
    ask "위 변경으로 AKS · App Gateway 를 만든다."
    if ! terraform -chdir="$CORE" apply -input=false -lock-timeout=60s "$WORK/core.tfplan" > "$WORK/core-apply.txt"; then
      tail -15 "$WORK/core-apply.txt"
      # 팀장 경험: 첫 apply 가 Data Collection Rule 400 으로 실패하고 다시 하면 통과. 다시 plan 검사부터 한 번만 더
      echo "apply 실패. plan 검사부터 한 번 더 한다"; log "core apply 1차 실패, 재시도"
      FOR_APPLY=1 plan
      terraform -chdir="$CORE" apply -input=false -lock-timeout=60s "$WORK/core.tfplan" > "$WORK/core-apply2.txt" \
        || { tail -30 "$WORK/core-apply2.txt"; die "apply 2차 실패 (전체: $WORK/core-apply2.txt)"; }
    fi
    rm -f "$WORK/core.tfplan" "$WORK/plan.json"   # plan 파일에는 PSK 등 비밀 값이 들어 있다
    log "AKS · App Gateway 생성 (terraform apply)"
  fi

  az aks get-credentials -g "$AZ_RG" -n "$AZ_AKS" --context "$KCTX_AZURE" --overwrite-existing -o none
  kubelogin convert-kubeconfig -l azurecli --context "$KCTX_AZURE" >/dev/null 2>&1 || kubelogin convert-kubeconfig -l azurecli >/dev/null
  wait_for "AKS 노드 Ready" bash -c "kubectl --context '$KCTX_AZURE' get nodes --no-headers | awk '\$2==\"Ready\"' | grep -q ."
  # dr-watch(시연 화면)는 자기 kube/aks.yaml 에 옛 AKS 주소 · 인증서를 들고 있어 재생성 뒤 "연결 안 됨"이 된다. 있으면 다시 만든다
  if [ -f "${DRWATCH_DIR:-$HOME/dr-watch}/run.py" ]; then
    (cd "${DRWATCH_DIR:-$HOME/dr-watch}" && python3 run.py setup-kube >/dev/null 2>&1) && echo "dr-watch 접속 파일 갱신" || echo "경고: dr-watch setup-kube 실패 (dr-watch 폴더에서 python3 run.py setup-kube)" >&2
  fi
  log "kubeconfig $KCTX_AZURE, 노드 Ready $(kubectl --context "$KCTX_AZURE" get nodes --no-headers | awk '$2=="Ready"' | wc -l | tr -d ' ')"

  terraform -chdir="$ARGO" init -input=false -reconfigure -backend-config="env.$TF_ENV.backend.hcl" >/dev/null
  terraform -chdir="$ARGO" plan -input=false -no-color -var "env=$TF_ENV" -out="$WORK/argo.tfplan" > "$WORK/argocd-plan.txt" \
    || { tail -20 "$WORK/argocd-plan.txt"; die "Argo CD plan 실패"; }
  if grep -q '^No changes' "$WORK/argocd-plan.txt"; then echo "Argo CD 이미 설치됨"
  else
    grep -q '^Plan: 2 to add, 0 to change, 0 to destroy' "$WORK/argocd-plan.txt" \
      || { grep -E '^Plan:' "$WORK/argocd-plan.txt"; die "Argo CD plan 이 '2 to add' 가 아니다(옛 릴리스가 state 에 남았을 수 있음). apply 하지 않고 팀장에게 알린다"; }
    terraform -chdir="$ARGO" apply -input=false "$WORK/argo.tfplan" > "$WORK/argocd-apply.txt" \
      || { tail -30 "$WORK/argocd-apply.txt"; die "Argo CD apply 실패 (전체: $WORK/argocd-apply.txt)"; }
  fi
  log "Argo CD 설치"

  # 앱: Argo CD root 가 보는 앱 저장소 main 에 AKS overlay 가 아직 없다. 대기 overlay 를 직접 넣는다 (backend 1, PILOT_BACKEND_REPLICAS 를 주면 그 값)
  if ! kz get deploy frontend >/dev/null 2>&1; then
    [ -n "${PILOT_APP_OVERLAY:-}" ] && [ -d "$PILOT_APP_OVERLAY" ] \
      || die "앱 대기 overlay 가 없다: $PILOT_APP_OVERLAY"
    if [ -n "${PILOT_BACKEND_REPLICAS:-}" ]; then
      # 넣기 전에 개수를 바꾼다. 넣고 나서 줄이면 그 사이에 backend 가 뜬다
      local t; t=$(mktemp -d)
      printf 'apiVersion: kustomize.config.k8s.io/v1beta1\nkind: Kustomization\nresources:\n- %s\nreplicas:\n- name: backend\n  count: %s\n' \
        "$(realpath --relative-to="$t" "$PILOT_APP_OVERLAY")" "$PILOT_BACKEND_REPLICAS" > "$t/kustomization.yaml"
      kubectl --context "$KCTX_AZURE" apply -k "$t" >/dev/null; rm -rf "$t"
    else
      kubectl --context "$KCTX_AZURE" apply -k "$PILOT_APP_OVERLAY" >/dev/null
    fi
    log "앱 대기 overlay 적용 ($PILOT_APP_OVERLAY)"
  fi
  wait_for "SecretProviderClass mysql-admin" kz get secretproviderclass mysql-admin
  wait_for "frontend Ready" deploy_ready frontend 1
  log "앱 동기화 (frontend Ready, backend 대기 ${PILOT_BACKEND_REPLICAS:-1})"

  kubectl --context "$KCTX_AZURE" apply -f "$CORE/modules/data/scripts/mysql-toolbox.yaml" >/dev/null
  wait_for "mysql-toolbox Ready" kz wait --for=condition=Ready pod/mysql-toolbox --timeout=10s
  echo 'SELECT 1' | bash "$ROOT/dr/rds/failback-rds.sh" az-sql >/dev/null || die "mysql-toolbox 에서 Azure MySQL 접속 실패"
  log "mysql-toolbox Ready, Azure MySQL 접속 OK"
  log "재생성 끝"
}

down() {
  need az kubectl kubelogin terraform
  mkdir -p "$WORK"
  local a g ro b
  a=$(aks_state); g=$(agw_name); ro=$(ro_value)
  [ -n "$a$g" ] || { echo "이미 파일럿 평소 상태다"; status; return 0; }
  [ "$ro" = ON ] || die "Azure read_only 가 $ro 이다. 복제본(ON) 상태에서만 지운다 (승격 중이면 복귀부터)"
  if [ -n "$a" ]; then
    b=$(kz get deploy backend -o jsonpath='{.spec.replicas}' 2>/dev/null || echo 0)
    [ "${b:-0}" -le 1 ] || die "Azure backend 가 $b 개다. 1 이하(대기 상태)일 때만 지운다"
  fi
  echo "지울 것: AKS $AZ_AKS (${a:-없음}), App Gateway ${g:-없음}"
  echo "남길 것: 공인 IP $(pip_line | tr '\t' ' '), MySQL(복제 중), VPN, Key Vault"
  echo "팀 dev 의 Azure 앱 · Argo CD 가 같이 사라진다. 팀과 시간을 맞춘 뒤 진행한다"
  ask "AKS 와 App Gateway 를 지운다."
  log "평소 상태로 (삭제 시작)"
  if [ -n "$a" ]; then
    # 순서: ticketing 네임스페이스 → Argo CD(state 포함) → AKS. PDB 가 노드 풀 삭제를 막은 적이 있고,
    # AKS 를 먼저 지우면 bootstrap-argocd state 에 옛 릴리스가 남아 다음 설치가 꼬인다
    az aks get-credentials -g "$AZ_RG" -n "$AZ_AKS" --context "$KCTX_AZURE" --overwrite-existing -o none
    kubelogin convert-kubeconfig -l azurecli --context "$KCTX_AZURE" >/dev/null 2>&1 || kubelogin convert-kubeconfig -l azurecli >/dev/null
    kubectl --context "$KCTX_AZURE" delete ns "$NS" --ignore-not-found --timeout=10m >/dev/null
    log "ticketing 네임스페이스 삭제"
    terraform -chdir="$ARGO" init -input=false -reconfigure -backend-config="env.$TF_ENV.backend.hcl" >/dev/null
    terraform -chdir="$ARGO" destroy -input=false -auto-approve -var "env=$TF_ENV" > "$WORK/argocd-destroy.txt" \
      || { tail -20 "$WORK/argocd-destroy.txt"; die "Argo CD destroy 실패. AKS 는 지우지 않았다 (전체: $WORK/argocd-destroy.txt)"; }
    log "Argo CD 삭제 (bootstrap-argocd destroy)"
    az aks delete -g "$AZ_RG" -n "$AZ_AKS" --yes -o none; log "AKS 삭제"
  fi
  if [ -n "$g" ]; then az network application-gateway delete -g "$AZ_RG" -n "$g" -o none; log "App Gateway 삭제"; fi
  [ -n "$(pip_line)" ] || echo "경고: App Gateway 공인 IP 가 안 보인다. Route 53 보조 주소 확인" >&2
  log "평소 상태로 끝 (공인 IP $(pip_line | cut -f2))"
  status
}

case "${1:-}" in
  status) status ;;
  plan) plan ;;
  up) up ;;
  down) down ;;
  *) sed -n '2,8p' "$0"; exit 2 ;;
esac
