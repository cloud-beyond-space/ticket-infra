#!/usr/bin/env bash
# dr-control-plane 첫 접속 뒤 설정 · 점검. 여러 번 돌려도 된다(이미 된 것은 확인만 한다)
#
#   /opt/dr-cp/dr-cp-setup.sh            설정 + 점검
#   /opt/dr-cp/dr-cp-setup.sh --check    설정 + 점검 + 사전 점검(dr-status.sh --precheck)까지
#
# 하는 일
#   0. 도구 확인 (cloud-init 설치 결과)
#   1. ~/.dr-cp.env 준비 (없으면 예시를 복사하고 멈춘다)
#   2. 로그인 셸에서 ~/.dr-cp.env 를 export (DR 스크립트도 같은 값을 보게)
#   3. Azure: VM 관리 ID 로 로그인
#   4. AWS: 관리 ID 토큰 → IAM 역할 (credential_process, 장기 키 없음)
#   5. kubeconfig: dr-azure(AKS, kubelogin msi), dr-aws(EKS)
#   6. 저장소 · 설정 파일(dr-check.env, dr-verify.env) 확인
# 비밀번호 · 키는 다루지 않는다. DR 계정 비밀번호는 스크립트가 실행할 때 Key Vault · Secrets Manager 에서 읽는다
set -uo pipefail

ENV="$HOME/.dr-cp.env"
ok()   { printf '  [OK]   %s\n' "$*"; }
warn() { printf '  [WARN] %s\n' "$*"; WARN=$((WARN+1)); }
fail() { printf '  [FAIL] %s\n' "$*"; FAIL=$((FAIL+1)); }
step() { printf '\n== %s\n' "$*"; }
WARN=0; FAIL=0; AWS_OK=""

case "${1:-}" in -h|--help) sed -n '2,16p' "$0"; exit 0 ;; esac

step "0. 도구"
[ -f /opt/dr-cp/READY ] && ok "cloud-init 끝남 ($(cat /opt/dr-cp/READY))" || warn "cloud-init 이 아직 안 끝났다 (tail -f /var/log/cloud-init-output.log)"
for c in az aws kubectl kubelogin terraform jq dig python3 git curl; do
  if command -v "$c" >/dev/null 2>&1; then ok "$c"; else fail "$c 없음"; fi
done
[ "${BASH_VERSINFO[0]}${BASH_VERSINFO[1]}" -ge 44 ] && ok "bash ${BASH_VERSION}" || fail "bash 4.4 이상 필요"

step "1. ~/.dr-cp.env"
if [ ! -f "$ENV" ]; then
  cp /opt/dr-cp/dr-cp.env.example "$ENV" && chmod 600 "$ENV"
  echo "  ~/.dr-cp.env 를 만들었다. 빈 값(AWS_ROLE_ARN, SWITCH_* 등)을 채운 뒤 다시 실행한다"
  exit 1
fi
set -a; . "$ENV"; set +a
ok "읽음"
[ -n "${AZURE_CLIENT_ID:-}" ] || fail "AZURE_CLIENT_ID 비어 있음 (terraform output identity.client_id)"

step "2. 로그인 셸에 export"
if grep -q 'dr-cp.env' "$HOME/.bashrc" 2>/dev/null; then ok "~/.bashrc 에 있음"
else printf '\n# dr-control-plane\n[ -f ~/.dr-cp.env ] && { set -a; . ~/.dr-cp.env; set +a; }\n' >> "$HOME/.bashrc"; ok "~/.bashrc 에 추가"; fi

step "3. Azure (관리 ID)"
if az account show >/dev/null 2>&1; then ok "이미 로그인: $(az account show --query user.name -o tsv)"
elif az login --identity --client-id "$AZURE_CLIENT_ID" >/dev/null 2>&1 || az login --identity --username "$AZURE_CLIENT_ID" >/dev/null 2>&1; then
  ok "로그인: $(az account show --query name -o tsv)"
else fail "az login --identity 실패 (관리 ID 가 VMSS 에 붙어 있는지, 역할이 하나라도 있는지)"; fi

step "4. AWS (관리 ID → IAM 역할)"
if [ -z "${AWS_ROLE_ARN:-}" ]; then
  warn "AWS_ROLE_ARN 비어 있음 → AWS 담당이 역할을 만든 뒤 채운다 (IAM OIDC 공급자: Entra ID, 신뢰 조건 sub = 관리 ID principal_id)"
else
  mkdir -p "$HOME/.aws"
  cat > "$HOME/.aws/config" <<EOF
[default]
region = ${AWS_REGION:-ap-northeast-2}
credential_process = /opt/dr-cp/aws-web-identity.sh
EOF
  if id=$(aws sts get-caller-identity --region us-east-1 --query Arn --output text 2>/dev/null); then ok "$id"; AWS_OK=1
  elif [ "${DR_CP_AWS_OPTIONAL:-}" = 1 ]; then
    # CI 첫 실행처럼 AWS 역할(aws/55-dr-control-plane)이 아직 없을 수 있는 경우. AWS 담당이 apply 한 뒤 다시 돌리면 이어진다
    warn "역할을 맡지 못했다 → aws/55-dr-control-plane 을 아직 apply 안 했으면 정상. 했다면 /opt/dr-cp/aws-web-identity.sh 로 오류 확인"
  else fail "역할을 맡지 못했다 (/opt/dr-cp/aws-web-identity.sh 를 직접 돌려 오류 확인)"; fi
fi

step "5. kubeconfig"
if az account show >/dev/null 2>&1; then
  if az aks get-credentials -g "$AZ_RG" -n "$AZ_AKS" --context "${KCTX_AZURE:-dr-azure}" --overwrite-existing >/dev/null 2>&1 \
     && kubelogin convert-kubeconfig -l msi --client-id "$AZURE_CLIENT_ID" --context "${KCTX_AZURE:-dr-azure}" >/dev/null 2>&1; then
    if kubectl --context "${KCTX_AZURE:-dr-azure}" --request-timeout=15s get ns ticketing >/dev/null 2>&1; then ok "${KCTX_AZURE:-dr-azure}: ticketing 네임스페이스 보임"
    else fail "${KCTX_AZURE:-dr-azure}: 접속은 됐지만 조회 실패 (AKS RBAC 역할)"; fi
  else fail "AKS kubeconfig 실패 (Azure Kubernetes Service Cluster User Role)"; fi
else warn "Azure 로그인 전이라 AKS 건너뜀"; fi
if [ -n "${AWS_OK:-}" ]; then
  if aws eks update-kubeconfig --name "$EKS_CLUSTER" --region "${AWS_REGION:-ap-northeast-2}" --alias "${KCTX_AWS:-dr-aws}" >/dev/null 2>&1; then
    if kubectl --context "${KCTX_AWS:-dr-aws}" --request-timeout=15s get ns ticketing >/dev/null 2>&1; then ok "${KCTX_AWS:-dr-aws}: ticketing 네임스페이스 보임"
    else fail "${KCTX_AWS:-dr-aws}: 조회 실패 (EKS access entry · 쿠버네티스 Role)"; fi
  else fail "EKS kubeconfig 실패 (eks:DescribeCluster)"; fi
else warn "AWS 역할을 못 맡아 EKS 건너뜀"; fi

step "6. 저장소 · 설정 파일"
if [ -d "${REPO_DIR:-}/.git" ]; then
  ok "저장소 $REPO_DIR ($(git -C "$REPO_DIR" rev-parse --abbrev-ref HEAD) $(git -C "$REPO_DIR" log -1 --format=%h))"
  for f in dr/check/dr-check.env dr/verify/dr-verify.env; do
    [ -f "$REPO_DIR/$f" ] && ok "$f" || fail "$f 없음 (PC에서 복사. git 에 없는 파일)"
  done
  grep -q '^BASH44=' "$REPO_DIR/dr/check/dr-check.env" 2>/dev/null || warn "dr-check.env 에 BASH44=/bin/bash 가 없다 (~/.dr-cp.env 값이 export 되면 괜찮다)"
else
  warn "저장소 없음 → git clone https://github.com/cloud-beyond-space/ticket-infra.git $REPO_DIR (읽기 전용 토큰), 브랜치는 팀과 정한 것"
fi
for v in SWITCH_ACCOUNT SWITCH_URL SWITCH_HC_ID; do
  [ -n "${!v:-}" ] && ok "$v" || warn "$v 비어 있음 (switch.sh 가 terraform output 을 찾다가 멈춘다)"
done

if [ "${1:-}" = "--check" ] && [ "$FAIL" -eq 0 ] && [ -d "${REPO_DIR:-}/.git" ]; then
  step "7. 사전 점검 (dr-status.sh --precheck)"
  ( cd "$REPO_DIR" && bash dr/check/dr-status.sh --precheck )
fi

step "결과"
echo "  FAIL ${FAIL} · WARN ${WARN}"
[ "$FAIL" -eq 0 ] && echo "  다음: cd \$REPO_DIR && ./dr/bootstrap.sh → ./dr/check/dr-status.sh --precheck" || echo "  FAIL 항목을 고치고 다시 실행한다"
[ "$FAIL" -eq 0 ]
