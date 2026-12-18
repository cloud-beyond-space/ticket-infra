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
  depends_on = [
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

# AWS 쪽에 넘길 값: Customer Gateway IP 2개 · Azure ASN · 터널 안쪽 대역
output "vpn" {
  value = local.vpn.enabled ? {
    public_ips = { for k, v in azurerm_public_ip.vpngw : k => v.ip_address }
    asn        = local.vpn.asn
    tunnels = {
      for k, t in local.vpn.tunnels : k => {
        azure_public_ip = azurerm_public_ip.vpngw[tostring(t.instance)].ip_address
        inside_cidr     = t.inside_cidr
        azure_bgp_ip    = cidrhost(t.inside_cidr, 2)
        aws_bgp_ip      = cidrhost(t.inside_cidr, 1)
        connected       = contains(keys(local.vpn_connection), k)
      }
    }
  } : null
}
