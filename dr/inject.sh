#!/usr/bin/env bash
# DR 시나리오 장애 주입 · 해제 (서울 리전 내부 DNS 장애 연출). 운영자가 직접 실행한다
#
#   ./dr/inject.sh status     지금 걸려 있는 주입 규칙과 AWS 원본 응답을 본다(바꾸지 않는다)
#   ./dr/inject.sh apply      주입: 인터넷 → ALB(80 · 443)와 앱 서브넷 → RDS(3306)를 동시에 막는다 = T0
#   ./dr/inject.sh release    해제: 이 스크립트가 넣은 규칙만 지운다
#
# 왜 이렇게 막나
#   - 보안 그룹은 규칙을 지워도 이미 열린 연결(커넥션 풀)이 끊기지 않는다. NACL은 바로 끊는다
#   - VPC의 서브넷 8개가 기본 NACL 하나를 같이 쓴다. 80 · 443 을 그냥 막으면 VPC 엔드포인트, 노드 → EKS API,
#     Azure → AWS(VPN) 통신까지 막힌다. 그래서 내부(10.0.0.0/16)와 Azure(172.16.0.0/16)를 먼저 허용하고 그 뒤에 막는다
#   - RDS → Azure 복제는 막지 않는다(Azure 172.16.20.0/28 → 3306 은 규칙에 걸리지 않는다). 남은 복제분이 Azure로 넘어간다
#
# 넣는 규칙 (인바운드, 번호가 작을수록 먼저. 기본 규칙 100번 "전체 허용"보다 앞)
#   80 · 81  허용 tcp 80 · 443   10.0.0.0/16
#   82 · 83  허용 tcp 80 · 443   172.16.0.0/16
#   90 · 91  거부 tcp 80 · 443   0.0.0.0/0      → CloudFront · Route 53 상태 확인이 ALB에 못 닿는다
#   92       거부 tcp 3306       10.0.10.0/23   → 앱(EKS) → RDS 차단
#
# 입력(환경 변수). 비우면 terraform output(aws/10-network)에서 읽는다
#   NACL_ID      막을 NACL. 기본은 VPC의 기본 NACL
#   APP_CIDR     앱 서브넷 대역. 기본 10.0.10.0/23 (10.0.10.0/24 + 10.0.11.0/24)
#   ORIGIN_URL   응답 확인 주소. 기본 https://aws-origin.nyannyanpunch.cloud/healthz
#   YES=1        확인 질문을 건너뛴다
#
# 저장소 루트에서 실행한다. 시각은 dr/dr-logs/inject.log 에 남는다(T0 · 복귀 1단계)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LOG_DIR="$ROOT/dr/dr-logs"; LOG="$LOG_DIR/inject.log"
REGION=ap-northeast-2
APP_CIDR=${APP_CIDR:-10.0.10.0/23}
ORIGIN_URL=${ORIGIN_URL:-https://aws-origin.nyannyanpunch.cloud/healthz}

die() { echo "오류: $*" >&2; exit 1; }
now() { date -u +%Y-%m-%dT%H:%M:%SZ; }
kst() { TZ=Asia/Seoul date +%H:%M:%S; }
log() { mkdir -p "$LOG_DIR"; printf '%s\t%s KST\t%s\n' "$(now)" "$(kst)" "$*" | tee -a "$LOG"; }

for c in aws curl terraform python3; do command -v "$c" >/dev/null 2>&1 || die "$c 명령이 없다"; done

if [ -z "${NACL_ID:-}" ]; then
  VPC_ID=$(terraform -chdir="$ROOT/aws/10-network" output -json vpc 2>/dev/null \
    | python3 -c 'import sys,json; print(json.load(sys.stdin)["main"]["id"])' 2>/dev/null || true)
  [ -n "$VPC_ID" ] || die "VPC ID를 알 수 없다(aws/10-network 에서 terraform init 했는지 확인). NACL_ID 를 직접 넣어도 된다"
  NACL_ID=$(aws ec2 describe-network-acls --region "$REGION" \
    --filters Name=vpc-id,Values="$VPC_ID" Name=default,Values=true \
    --query 'NetworkAcls[0].NetworkAclId' --output text)
fi
[ -n "$NACL_ID" ] && [ "$NACL_ID" != "None" ] || die "NACL을 찾지 못했다"

# 번호 규칙동작 포트 대역
RULES="80 allow 80 10.0.0.0/16
81 allow 443 10.0.0.0/16
82 allow 80 172.16.0.0/16
83 allow 443 172.16.0.0/16
90 deny 80 0.0.0.0/0
91 deny 443 0.0.0.0/0
92 deny 3306 $APP_CIDR"

# 지금 NACL의 인바운드 규칙: 번호 동작 프로토콜 대역 시작포트
current() {
  aws ec2 describe-network-acls --region "$REGION" --network-acl-ids "$NACL_ID" \
    --query 'NetworkAcls[0].Entries[?Egress==`false`].[RuleNumber,RuleAction,Protocol,CidrBlock,PortRange.From]' \
    --output text
}

origin_code() { curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$ORIGIN_URL" 2>/dev/null || echo 000; }

status() {
  local cur n mine=0
  cur=$(current)
  echo "NACL: $NACL_ID"
  echo "$RULES" | while read -r n a p c; do
    if echo "$cur" | awk -v n="$n" '$1==n{f=1} END{exit !f}'; then echo "  규칙 $n 있음 ($a tcp $p $c)"; fi
  done
  mine=$(echo "$cur" | awk '$1>=80 && $1<=92' | grep -c . || true)
  echo "주입 규칙 수: $mine / 7"
  echo "AWS 원본 응답: $(origin_code)  ($ORIGIN_URL, 000 = 연결 안 됨)"
}

case "${1:-}" in
  status) status; exit 0 ;;
  apply|release) ;;
  *) die "사용법: $0 status | apply | release" ;;
esac

cur=$(current)

if [ "$1" = "apply" ]; then
  # 같은 번호에 다른 규칙이 있으면 멈춘다(남의 규칙을 덮지 않는다)
  echo "$RULES" | while read -r n a p c; do
    line=$(echo "$cur" | awk -v n="$n" '$1==n')
    [ -z "$line" ] && continue
    echo "$line" | awk -v a="$a" -v c="$c" -v p="$p" '$2==a && $3=="6" && $4==c && $5==p {exit 0} {exit 1}' \
      || die "규칙 번호 $n 에 다른 규칙이 있다: $line"
  done
  echo "--- 주입 전"; status
  if [ "${YES:-}" != "1" ]; then
    echo "주입하면 서비스 주소(ALB)와 앱 → DB 가 바로 막힌다. 팀 환경 전체에 영향이 있다."
    read -r -p "장애를 주입한다. 계속하려면 yes 입력: " ans; [ "$ans" = "yes" ] || die "취소했다"
  fi
  # 허용 규칙을 먼저 넣고 거부 규칙을 넣는다(중간 상태에서 내부 통신이 끊기지 않게)
  echo "$RULES" | while read -r n a p c; do
    echo "$cur" | awk -v n="$n" '$1==n{f=1} END{exit !f}' && continue
    aws ec2 create-network-acl-entry --region "$REGION" --network-acl-id "$NACL_ID" \
      --ingress --rule-number "$n" --protocol 6 --rule-action "$a" \
      --cidr-block "$c" --port-range From="$p",To="$p"
  done
  log "T0 주입 완료 ($NACL_ID)"; bash "$ROOT/dr/phase.sh" 0
  sleep 3
  echo "--- 주입 후"; status
else
  echo "--- 해제 전"; status
  if [ "${YES:-}" != "1" ]; then
    read -r -p "주입 규칙(80~83, 90~92)을 지운다. 계속하려면 yes 입력: " ans; [ "$ans" = "yes" ] || die "취소했다"
  fi
  # 거부 규칙을 먼저 지우고 허용 규칙을 지운다
  # 이 스크립트가 넣은 것과 내용이 같은 규칙만 지운다(같은 번호의 남의 규칙은 건드리지 않는다)
  for n in 92 91 90 83 82 81 80; do
    want=$(echo "$RULES" | awk -v n="$n" '$1==n')
    line=$(echo "$cur" | awk -v n="$n" '$1==n')
    [ -z "$line" ] && continue
    set -- $want
    echo "$line" | awk -v a="$2" -v p="$3" -v c="$4" '$2==a && $3=="6" && $4==c && $5==p {exit 0} {exit 1}' \
      || { echo "규칙 번호 $n 은 이 스크립트가 넣은 것이 아니라 그대로 둔다: $line"; continue; }
    aws ec2 delete-network-acl-entry --region "$REGION" --network-acl-id "$NACL_ID" --ingress --rule-number "$n"
  done
  log "해제 완료 ($NACL_ID)"
  sleep 3
  echo "--- 해제 후"; status
fi
