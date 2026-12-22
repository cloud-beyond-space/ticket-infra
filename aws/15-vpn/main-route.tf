# Azure VNet으로 가는 경로를 VGW로 보낸다.
# 10-network의 주석 "Azure 경로는 VPN 단계에서 추가"에 해당한다.
# public 라우팅 테이블에는 넣지 않는다 (ALB·NAT는 Azure와 직접 통신하지 않는다)

# app: Lambda(동기화), EKS 파드 → Azure Private Endpoint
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
