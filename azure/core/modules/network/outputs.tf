output "vnet" {
  value = {
    id   = azurerm_virtual_network.this.id
    name = azurerm_virtual_network.this.name
  }
}

output "subnet" {
  value = {
    for k, v in azurerm_subnet.this : k => {
      id               = v.id
      address_prefixes = v.address_prefixes
    }
  }

  # 서브넷이 NAT 게이트웨이에 연결된 뒤에 출력한다(AKS outbound_type = userAssignedNATGateway 의 전제 조건)
  # NSG도 먼저 붙인다. 서브넷을 쓰는 리소스가 NSG 없이 만들어지는 구간을 없앤다
  depends_on = [
    azurerm_subnet_network_security_group_association.this,
    azurerm_subnet_nat_gateway_association.this,
    azurerm_nat_gateway_public_ip_association.this,
  ]
}

# 사설 DNS 영역은 VNet에 연결된 뒤에 출력한다(MySQL은 연결된 영역이 있어야 만들어진다)
output "private_dns_zone_id" {
  value = { for k, v in azurerm_private_dns_zone.this : k => v.id }

  depends_on = [azurerm_private_dns_zone_virtual_network_link.this]
}

output "natgw" {
  value = {
    id        = azurerm_nat_gateway.this.id
    public_ip = azurerm_public_ip.natgw.ip_address
  }
}

# AWS 쪽에 넘길 값: Customer Gateway IP 1개 · 정적 경로에 넣을 VNet 대역
output "vpn" {
  value = local.vpn.enabled ? {
    public_ip   = azurerm_public_ip.vpngw[0].ip_address
    routing     = "static"
    ike_version = "IKEv2"
    azure_cidrs = azurerm_virtual_network.this.address_space
    aws_cidrs   = local.vpn.aws_cidrs
    tunnels     = { for k in local.vpn.tunnels : k => { connected = contains(keys(local.vpn_connection), k) } }

    # Point-to-Site 접속 대역. 이 대역에서 오는 요청만 받을 곳(예: dr-control-plane 의 dr-watch)의 NSG 출발지로 쓴다. 끄면 빈 목록
    p2s_cidrs = local.vpn.p2s.enabled ? local.vpn.p2s.address_space : []
  } : null
}

# AWS 쪽에 넘길 값: Route 53 Resolver 전달 규칙의 대상 IP(53번 포트). 끄면 null
# AWS가 이 IP로 전달해야 하는 영역
#   mysql.database.azure.com (MySQL Flexible Server)
output "dns_resolver" {
  value = local.dns_resolver.enabled ? {
    inbound_ip    = azurerm_private_dns_resolver_inbound_endpoint.this[0].ip_configurations[0].private_ip_address
    subnet_prefix = local.dns_resolver.subnet.address_prefixes[0]
    forward_zones = local.dns_resolver_forward_zones
  } : null
}
