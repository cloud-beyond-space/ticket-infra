#!/usr/bin/env bash
# 장애 주입 · 차단 규칙을 넣을 NACL 찾기. inject.sh · rpo-test/run-t2.sh · verify/verify-lib.sh 가 source 한다
#
# 서브넷에 "지금 연결된" NACL 을 이름 태그로 찾는다. 그래서 서브넷 8개가 기본 NACL 하나를 같이 쓰는 구성에서도,
# 서브넷 종류별로 NACL 을 나눈 구성(aws/10-network/main-nacl.tf)에서도 같은 스크립트로 된다.
# 규칙은 연결된 서브넷에만 듣는다. 연결된 서브넷이 없는 NACL 에 넣으면 오류 없이 아무것도 막지 않는다
#
# nacl_of <public|db>   NACL ID 를 출력한다. 못 찾으면 이유를 표준 오류로 쓰고 1
#   public  ALB 가 있는 서브넷 (…-subnet-public-a, -b)
#   db      RDS 가 있는 서브넷 (…-subnet-db-a, -b)
# 입력(환경 변수): SUBNET_PREFIX  서브넷 이름 앞부분. 기본 overtheuniverse-ticketservice-subnet
nacl_of() {
  local tier="$1" region="${AWS_REGION:-ap-northeast-2}" prefix="${SUBNET_PREFIX:-overtheuniverse-ticketservice-subnet}" subnets ids
  subnets=$(aws --cli-connect-timeout 10 --cli-read-timeout 10 ec2 describe-subnets --region "$region" \
    --filters "Name=tag:Name,Values=$prefix-$tier-*" --query 'Subnets[].SubnetId' --output text) || { echo "$tier 서브넷을 조회하지 못했다" >&2; return 1; }
  subnets=$(echo $subnets | tr ' ' ',')
  [ -n "$subnets" ] && [ "$subnets" != None ] || { echo "$prefix-$tier-* 이름의 서브넷이 없다" >&2; return 1; }
  ids=$(aws --cli-connect-timeout 10 --cli-read-timeout 10 ec2 describe-network-acls --region "$region" \
    --filters "Name=association.subnet-id,Values=$subnets" --query 'NetworkAcls[].NetworkAclId' --output text) || { echo "$tier 서브넷의 NACL 을 조회하지 못했다" >&2; return 1; }
  ids=$(echo $ids)
  case "$ids" in
    ""|None) echo "$tier 서브넷($subnets)에 연결된 NACL 을 찾지 못했다" >&2; return 1 ;;
    *" "*)   echo "$tier 서브넷이 서로 다른 NACL 을 쓴다($ids). 한쪽만 막히므로 멈춘다" >&2; return 1 ;;
  esac
  echo "$ids"
}
