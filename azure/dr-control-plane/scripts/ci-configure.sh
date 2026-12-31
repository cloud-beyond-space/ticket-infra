#!/usr/bin/env bash
# CI(dr.control-plane.deploy) 가 VM 에 Run Command 로 보내는 설정 스크립트. root 로 돈다
#   워크플로가 맨 앞에 값(export ...)을 붙여 보낸다. 직접 실행하지 않는다
#
#   1. cloud-init 끝날 때까지 기다림
#   2. ~drops/.dr-cp.env 채우기 (AWS 역할 ARN, 스위치 값 등. 비밀값 없음)
#   3. 저장소를 이번 커밋으로 맞추기 (토큰은 그 명령에만 쓰고 저장하지 않는다. 로그 등 git 밖 파일은 남는다)
#   4. drops 계정으로 dr-cp-setup.sh (로그인 · kubeconfig) → dr/control-plane/gen-env.py 로 dr-check.env · dr-verify.env 자동 채우기
#      (Azure 값은 워크플로가 넘긴 AZ_OUT, AWS 값은 VM 이 S3 state · API 로 직접 읽음. 사람이 옮겨 적지 않는다)
#   5. drops 계정으로 dr-cp-setup.sh --check (설정 · 접속 확인 · 사전 점검)
#
# 받는 값: DR_SHA, DR_REPO, GH_TOKEN, AZ_RG_V, AZ_AKS_V, AWS_ROLE_ARN_V(고정 ARN), SWITCH_ACCOUNT_V, SWITCH_URL_V,
#          AWS_OPTIONAL_V(1 이면 AWS 로그인 실패를 WARN 으로), AZ_OUT_B64(Azure output JSON), DR_ENV_OVERRIDES_B64(선택, KEY=VALUE 줄들)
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
setkv SWITCH_ACCOUNT "${SWITCH_ACCOUNT_V:-}"; setkv SWITCH_URL "${SWITCH_URL_V:-}"   # SWITCH_HC_ID 는 4단계가 AWS state 에서 채운다
REPO_DIR=$(sed -n 's/^REPO_DIR=\([^ #]*\).*/\1/p' "$ENVF"); REPO_DIR=${REPO_DIR:-/opt/dr-cp/work/ticket-infra}
echo "채움 (REPO_DIR=$REPO_DIR)"

echo "== 3. 저장소 → ${DR_SHA:0:7}"
AUTH="Authorization: basic $(printf 'x-access-token:%s' "$GH_TOKEN" | base64 -w0)"
mkdir -p "$(dirname "$REPO_DIR")"
# 저장소 주인은 drops 다(4단계에서 바꾼다). root 로 git 을 돌리면 두 번째 실행부터 "dubious ownership" 으로 막힌다. git 도 drops 로 돌린다
chown -R "$U:$U" "$(dirname "$REPO_DIR")"
# sudo 는 명령 전체(토큰 포함)를 auth.log 에 남기므로 runuser 를 쓴다
ugit() { runuser -u "$U" -- env HOME="$H" git "$@"; }
if [ ! -d "$REPO_DIR/.git" ]; then
  ugit -c http.extraHeader="$AUTH" clone -q --no-checkout "https://github.com/$DR_REPO.git" "$REPO_DIR" || { echo "clone 실패"; exit 1; }
fi
ugit -C "$REPO_DIR" -c http.extraHeader="$AUTH" fetch -q --depth 50 origin "$DR_SHA" || { echo "fetch 실패"; exit 1; }
ugit -C "$REPO_DIR" checkout -q -f --detach "$DR_SHA" || { echo "checkout 실패"; exit 1; }
unset GH_TOKEN AUTH
echo "$(ugit -C "$REPO_DIR" log -1 --format='%h %s')"

echo "== 4. 설정 파일 자동 채우기 (gen-env.py)"
chown -R "$U:$U" /opt/dr-cp/work
# 로그인 · kubeconfig 먼저 (AWS 역할이 아직 없으면 AWS 는 건너뛴다)
sudo -u "$U" -H bash -lc 'DR_CP_AWS_OPTIONAL=1 /opt/dr-cp/dr-cp-setup.sh' >/dev/null 2>&1 || true
AZ_OUT=$(printf '%s' "${AZ_OUT_B64:-}" | base64 -d 2>/dev/null)
OVR=$(printf '%s' "${DR_ENV_OVERRIDES_B64:-}" | base64 -d 2>/dev/null)
sudo -u "$U" -H env AZ_OUT="$AZ_OUT" DR_ENV_OVERRIDES="$OVR" bash -lc "python3 '$REPO_DIR/dr/control-plane/gen-env.py' '$REPO_DIR' '$ENVF'" 2>&1 | tail -c 1500

echo "== 5. dr-cp-setup.sh --check (drops)"
# AWS 단계를 건너뛴 실행(AWS_OPTIONAL_V=1)에서만 AWS 로그인 실패를 WARN 으로 넘긴다. 그 밖에는 FAIL 이라 잡이 실패한다
sudo -u "$U" -H env DR_CP_AWS_OPTIONAL="${AWS_OPTIONAL_V:-1}" bash -lc '/opt/dr-cp/dr-cp-setup.sh --check' 2>&1 | tail -c 3500
exit "${PIPESTATUS[0]}"
