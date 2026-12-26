# Azure VNet으로 가는 경로를 VGW로 보낸다.
# 10-network의 주석 "Azure 경로는 VPN 단계에서 추가"에 해당한다.
# public 라우팅 테이블에는 넣지 않는다 (ALB·NAT는 Azure와 직접 통신하지 않는다)

# app: EKS 파드 ↔ AKS (교차 감시, DR 복귀 판단)
# 동기화(60-sync)를 없애면서 이 경로도 지웠으나(24857b9), 아래 두 가지가 이 경로를 쓴다.
#   1) 교차 감시: EKS의 ticket-warm-monitor가 AKS backend 내부 LB를 검사하고,
#      AKS의 감시 Pod가 EKS backend 내부 LB를 검사한다. 응답이 돌아가려면 app 서브넷에 Azure 경로가 있어야 한다.
#   2) DR 스크립트: EKS 안의 도구 Pod가 Azure MySQL 3306에 닿는지 본다 (failback-rds.sh check).
# 경로를 지운 뒤(2026-12-25 20:42) 양쪽 프로브가 실패했다.
resource "aws_route" "app_azure" {
  route_table_id         = local.rtb_app_id
  destination_cidr_block = local.azure.vnet_cidr
  gateway_id             = aws_vpn_gateway.this.id
}

# data: RDS → Azure MySQL (복제 응답, 페일백 때 역방향 복제)
resource "aws_route" "data_azure" {
  route_table_id         = local.rtb_data_id
  destination_cidr_block = local.azure.vnet_cidr
  gateway_id             = aws_vpn_gateway.this.id
}
