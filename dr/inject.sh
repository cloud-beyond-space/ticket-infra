#!/usr/bin/env bash
# DR 시나리오 장애 주입 · 해제 (서울 리전 내부 DNS 장애 연출). 운영자가 직접 실행한다
#
#   ./dr/inject.sh status     지금 걸려 있는 주입 규칙과 AWS 원본 응답을 본다(바꾸지 않는다)
#   ./dr/inject.sh apply      주입: 인터넷 → ALB(80 · 443)와 앱 서브넷 → RDS(3306)를 동시에 막는다 = T0
#   ./dr/inject.sh release    해제: 이 스크립트가 넣은 규칙만 지운다
#
# 왜 이렇게 막나
#   - 보안 그룹은 규칙을 지워도 이미 열린 연결(커넥션 풀)이 끊기지 않는다. NACL은 바로 끊는다
#   - 서브넷 8개가 NACL 하나를 같이 쓰는 구성에서는 80 · 443 을 그냥 막으면 VPC 엔드포인트, 노드 → EKS API,
#     Azure → AWS(VPN) 통신까지 막힌다. 그래서 내부(10.0.0.0/16)와 Azure(172.16.0.0/16)를 먼저 허용하고 그 뒤에 막는다
#   - RDS → Azure 복제는 막지 않는다(Azure 172.16.20.0/28 → 3306 은 규칙에 걸리지 않는다). 남은 복제분이 Azure로 넘어간다
#
# 어디에 넣나 (dr/nacl-lib.sh)
#   ALB 규칙(80~91)은 public 서브넷에, DB 규칙(92)은 db 서브넷에 지금 연결된 NACL 에 넣는다
#   두 서브넷이 NACL 하나를 같이 쓰면 거기에 7개를 모두 넣는다(서브넷별로 나누기 전 구성)
#
# 넣는 규칙 (인바운드, 번호가 작을수록 먼저. 기본 규칙 100번 "전체 허용"보다 앞)
#   80 · 81  허용 tcp 80 · 443   10.0.0.0/16
#   82 · 83  허용 tcp 80 · 443   172.16.0.0/16
#   90 · 91  거부 tcp 80 · 443   0.0.0.0/0      → CloudFront · Route 53 상태 확인이 ALB에 못 닿는다
#   92       거부 tcp 3306       10.0.10.0/23   → 앱(EKS) → RDS 차단
#
# 입력(환경 변수)
#   SUBNET_PREFIX  NACL 을 찾을 서브넷 이름 앞부분. 기본 overtheuniverse-ticketservice-subnet
#   NACL_ID      넣을 곳을 정하는 데 쓰지 않는다(dr-watch 화면이 규칙 수를 셀 때만 쓴다). 찾은 NACL 과 다르면 경고한다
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

for c in aws curl; do command -v "$c" >/dev/null 2>&1 || die "$c 명령이 없다"; done

# shellcheck disable=SC1091
. "$ROOT/dr/nacl-lib.sh"
ACL_PUBLIC=$(nacl_of public) || die "ALB 쪽 NACL 을 정하지 못했다"
ACL_DB=$(nacl_of db) || die "DB 쪽 NACL 을 정하지 못했다"
ACLS=$ACL_PUBLIC; [ "$ACL_DB" = "$ACL_PUBLIC" ] || ACLS="$ACL_PUBLIC $ACL_DB"
if [ -n "${NACL_ID:-}" ]; then
  for id in $ACLS; do
    case " $(echo "$NACL_ID" | tr ',' ' ') " in *" $id "*) ;; *) echo "경고: 설정의 NACL_ID($NACL_ID)에 $id 가 없다. 스크립트는 찾은 NACL 을 쓰지만 dr-watch 화면의 규칙 수는 틀리게 나온다. NACL_ID=\"$ACLS\" 로 고친다" >&2 ;; esac
  done
fi

# 넣을 NACL  번호 규칙동작 포트 대역
RULES="$ACL_PUBLIC 80 allow 80 10.0.0.0/16
$ACL_PUBLIC 81 allow 443 10.0.0.0/16
$ACL_PUBLIC 82 allow 80 172.16.0.0/16
$ACL_PUBLIC 83 allow 443 172.16.0.0/16
$ACL_PUBLIC 90 deny 80 0.0.0.0/0
$ACL_PUBLIC 91 deny 443 0.0.0.0/0
$ACL_DB 92 deny 3306 $APP_CIDR"

# 지금 인바운드 규칙: NACL 번호 동작 프로토콜 대역 시작포트
current() {
  local id out
  for id in $ACLS; do
    out=$(aws ec2 describe-network-acls --region "$REGION" --network-acl-ids "$id" \
      --query 'NetworkAcls[0].Entries[?Egress==`false`].[RuleNumber,RuleAction,Protocol,CidrBlock,PortRange.From]' \
      --output text) || return 1
    echo "$out" | awk -v id="$id" 'NF{print id, $0}'
  done
}
# 규칙 자리에 지금 있는 줄 (없으면 빈 값). line_of <목록> <NACL> <번호>
line_of() { echo "$1" | awk -v id="$2" -v n="$3" '$1==id && $2==n'; }
# 그 줄이 이 스크립트가 넣는 내용과 같은가. same <줄> <동작> <포트> <대역>
same() { echo "$1" | awk -v a="$2" -v p="$3" -v c="$4" '{exit !($3==a && $4=="6" && $5==c && $6==p)}'; }

# 연결이 안 되면 curl 이 000 을 찍고 실패로 끝난다. 여기서 또 000 을 붙이면 000000 이 된다
origin_code() { local c; c=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$ORIGIN_URL" 2>/dev/null) || true; echo "${c:-000}"; }

status() {
  local cur id n a p c mine=0
  cur=$(current) || die "NACL 규칙을 조회하지 못했다"
  if [ "$ACL_PUBLIC" = "$ACL_DB" ]; then echo "NACL: $ACL_PUBLIC (ALB · DB 같이)"; else echo "NACL: ALB $ACL_PUBLIC / DB $ACL_DB"; fi
  while read -r id n a p c; do
    [ -n "$(line_of "$cur" "$id" "$n")" ] || continue
    mine=$((mine+1)); echo "  규칙 $n 있음 ($a tcp $p $c) $id"
  done <<< "$RULES"
  echo "주입 규칙 수: $mine / 7"
  echo "AWS 원본 응답: $(origin_code)  ($ORIGIN_URL, 000 = 연결 안 됨)"
}

case "${1:-}" in
  status) status; exit 0 ;;
  apply|release) ;;
  *) die "사용법: $0 status | apply | release" ;;
esac

cur=$(current) || die "NACL 규칙을 조회하지 못했다"

if [ "$1" = "apply" ]; then
  # 같은 번호에 다른 규칙이 있으면 멈춘다(남의 규칙을 덮지 않는다)
  while read -r id n a p c; do
    line=$(line_of "$cur" "$id" "$n")
    [ -z "$line" ] || same "$line" "$a" "$p" "$c" || die "규칙 번호 $n 에 다른 규칙이 있다: $line"
  done <<< "$RULES"
  echo "--- 주입 전"; status
  if [ "${YES:-}" != "1" ]; then
    echo "주입하면 서비스 주소(ALB)와 앱 → DB 가 바로 막힌다. 팀 환경 전체에 영향이 있다."
    read -r -p "장애를 주입한다. 계속하려면 yes 입력: " ans; [ "$ans" = "yes" ] || die "취소했다"
  fi
  # 허용 규칙을 먼저 넣고 거부 규칙을 넣는다(중간 상태에서 내부 통신이 끊기지 않게)
  while read -r id n a p c; do
    [ -z "$(line_of "$cur" "$id" "$n")" ] || continue
    aws ec2 create-network-acl-entry --region "$REGION" --network-acl-id "$id" \
      --ingress --rule-number "$n" --protocol 6 --rule-action "$a" \
      --cidr-block "$c" --port-range From="$p",To="$p" < /dev/null
  done <<< "$RULES"
  log "T0 주입 완료 ($ACLS)"; bash "$ROOT/dr/phase.sh" 0
  sleep 3
  echo "--- 주입 후"; status
  # 규칙이 들어가도 실제로 막혔는지는 따로 본다. 바로 반영되지 않을 수 있어 몇 번 확인한다
  for i in 1 2 3; do
    code=$(origin_code); [ "$code" = 000 ] && break; sleep 5
  done
  [ "$code" = 000 ] && echo "ALB 차단 확인: 원본에 연결되지 않는다" \
    || echo "경고: 규칙은 넣었지만 AWS 원본이 아직 응답한다($code). 장애가 들어가지 않았을 수 있다. ./dr/inject.sh status 와 서브넷 · NACL 연결을 확인한다" >&2
else
  echo "--- 해제 전"; status
  if [ "${YES:-}" != "1" ]; then
    read -r -p "주입 규칙(80~83, 90~92)을 지운다. 계속하려면 yes 입력: " ans; [ "$ans" = "yes" ] || die "취소했다"
  fi
  # 거부 규칙을 먼저 지우고 허용 규칙을 지운다
  # 이 스크립트가 넣은 것과 내용이 같은 규칙만 지운다(같은 번호의 남의 규칙은 건드리지 않는다)
  while read -r id n a p c; do
    line=$(line_of "$cur" "$id" "$n")
    [ -n "$line" ] || continue
    same "$line" "$a" "$p" "$c" || { echo "규칙 번호 $n 은 이 스크립트가 넣은 것이 아니라 그대로 둔다: $line"; continue; }
    aws ec2 delete-network-acl-entry --region "$REGION" --network-acl-id "$id" --ingress --rule-number "$n" < /dev/null
  done <<< "$(echo "$RULES" | sort -k2,2nr)"
  log "해제 완료 ($ACLS)"
  sleep 3
  echo "--- 해제 후"; status
fi
