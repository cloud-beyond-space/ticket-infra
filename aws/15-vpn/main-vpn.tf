#
# AWS 쪽 VPN 끝점 (구성도: AWS VPN Gateway (VGW))
#
resource "aws_vpn_gateway" "this" {
  vpc_id          = local.vpc_id
  amazon_side_asn = local.vgw.amazon_side_asn

  tags = {
    Name = "${local.namespace}-vgw-${local.vgw.name}"
  }
}

#
# Azure 쪽 VPN 끝점을 AWS에 등록한다 (구성도: Azure VPN Gateway)
#
resource "aws_customer_gateway" "azure" {
  bgp_asn    = local.cgw.bgp_asn
  ip_address = local.azure.vpn_gateway_ip
  type       = local.cgw.type

  tags = {
    Name = "${local.namespace}-cgw-${local.cgw.name}"
  }

  # 게이트웨이만 만들 때(-target=aws_vpn_gateway.this)는 값이 없어도 된다. 연결을 만들 때는 있어야 한다
  lifecycle {
    precondition {
      condition     = local.azure.vpn_gateway_ip != null
      error_message = "azure_vpn_gateway_ip 가 없다. Azure VPN Gateway의 공인 IP를 넣는다 (terraform.tfvars 또는 TF_VAR_azure_vpn_gateway_ip)."
    }
  }
}

#
# Site-to-Site VPN 연결. 사전 공유 키는 AWS가 만들고 상태 파일에만 남는다
#
resource "aws_vpn_connection" "azure" {
  vpn_gateway_id      = aws_vpn_gateway.this.id
  customer_gateway_id = aws_customer_gateway.azure.id
  type                = local.vpn.type
  static_routes_only  = local.vpn.static_routes_only

  tags = {
    Name = "${local.namespace}-vpn-${local.vpn.name}"
  }
}

# 터널 너머에 있는 대역 (Azure VNet)
resource "aws_vpn_connection_route" "azure_vnet" {
  vpn_connection_id      = aws_vpn_connection.azure.id
  destination_cidr_block = local.azure.vnet_cidr
}
