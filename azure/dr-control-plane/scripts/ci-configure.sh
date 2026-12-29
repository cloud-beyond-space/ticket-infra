#!/usr/bin/env bash
# CI(dr.control-plane.deploy) 가 VM 에 Run Command 로 보내는 설정 스크립트. root 로 돈다
#   워크플로가 맨 앞에 값(export ...)을 붙여 보낸다. 직접 실행하지 않는다
#
#   1. cloud-init 끝날 때까지 기다림
#   2. ~drops/.dr-cp.env 채우기 (AWS 역할 ARN, 스위치 값 등. 비밀값 없음)
#   3. 저장소를 이번 커밋으로 맞추기 (토큰은 그 명령에만 쓰고 저장하지 않는다. 로그 등 git 밖 파일은 남는다)
#   4. dr-check.env · dr-verify.env 쓰기 (GitHub 변수, 비밀값 없음)
#   5. drops 계정으로 dr-cp-setup.sh --check (설정 · 접속 확인 · 사전 점검)
#
# 받는 값: DR_SHA, DR_REPO, GH_TOKEN, AZ_RG_V, AZ_AKS_V, AWS_ROLE_ARN_V(고정 ARN), SWITCH_ACCOUNT_V, SWITCH_URL_V, SWITCH_HC_ID_V(dr-check.env R53_HC_SWITCH),
#          DR_CHECK_ENV_B64, DR_VERIFY_ENV_B64
set -uo pipefail
U=drops; H=/home/$U; ENVF=$H/.dr-cp.env

echo "== 1. cloud-init"
for _ in $(seq 1 90); do [ -f /opt/dr-cp/READY ] && break; sleep 10; done
[ -f /opt/dr-cp/READY ] || { echo "cloud-init 이 15분 안에 안 끝났다 (/var/log/cloud-init-output.log)"; exit 1; }
echo "끝남: $(cat /opt/dr-cp/READY)"

echo "== 2. ~/.dr-cp.env"
[ -f "$ENVF" ] || install -o "$U" -g "$U" -m 600 /opt/dr-cp/dr-cp.env.example "$ENVF"
setkv() {  # 값이 비어 있으면 기존 값을 둔다
  [ -n "$2" ] || return 0
  if grep -q "^$1=" "$ENVF"; then sed -i "s|^$1=.*|$1=$2|" "$ENVF"; else echo "$1=$2" >> "$ENVF"; fi
}
setkv AZ_RG "${AZ_RG_V:-}"; setkv AZ_AKS "${AZ_AKS_V:-}"; setkv AWS_ROLE_ARN "${AWS_ROLE_ARN_V:-}"
setkv SWITCH_ACCOUNT "${SWITCH_ACCOUNT_V:-}"; setkv SWITCH_URL "${SWITCH_URL_V:-}"; setkv SWITCH_HC_ID "${SWITCH_HC_ID_V:-}"
REPO_DIR=$(sed -n 's/^REPO_DIR=\([^ #]*\).*/\1/p' "$ENVF"); REPO_DIR=${REPO_DIR:-/opt/dr-cp/work/ticket-infra}
echo "채움 (REPO_DIR=$REPO_DIR)"

echo "== 3. 저장소 → ${DR_SHA:0:7}"
AUTH="Authorization: basic $(printf 'x-access-token:%s' "$GH_TOKEN" | base64 -w0)"
mkdir -p "$(dirname "$REPO_DIR")"
if [ ! -d "$REPO_DIR/.git" ]; then
  git -c http.extraHeader="$AUTH" clone -q --no-checkout "https://github.com/$DR_REPO.git" "$REPO_DIR" || { echo "clone 실패"; exit 1; }
fi
git -C "$REPO_DIR" -c http.extraHeader="$AUTH" fetch -q --depth 50 origin "$DR_SHA" || { echo "fetch 실패"; exit 1; }
git -C "$REPO_DIR" checkout -q -f --detach "$DR_SHA" || { echo "checkout 실패"; exit 1; }
unset GH_TOKEN AUTH
echo "$(git -C "$REPO_DIR" log -1 --format='%h %s')"

echo "== 4. 설정 파일"
if [ -n "${DR_CHECK_ENV_B64:-}" ]; then echo "$DR_CHECK_ENV_B64" | base64 -d > "$REPO_DIR/dr/check/dr-check.env"; echo "dr-check.env"; else echo "DR_CHECK_ENV 변수 없음 (기존 파일 유지)"; fi
if [ -n "${DR_VERIFY_ENV_B64:-}" ]; then echo "$DR_VERIFY_ENV_B64" | base64 -d > "$REPO_DIR/dr/verify/dr-verify.env"; echo "dr-verify.env"; else echo "DR_VERIFY_ENV 변수 없음 (기존 파일 유지)"; fi
chown -R "$U:$U" /opt/dr-cp/work

echo "== 5. dr-cp-setup.sh --check (drops)"
# AWS 역할이 아직 없어도(AWS 담당 apply 전) 잡을 실패로 만들지 않는다. AWS 항목은 WARN 으로 남는다
sudo -u "$U" -H bash -lc 'DR_CP_AWS_OPTIONAL=1 /opt/dr-cp/dr-cp-setup.sh --check' 2>&1 | tail -c 3500
exit "${PIPESTATUS[0]}"
