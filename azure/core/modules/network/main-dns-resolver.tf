# Azure DNS Private Resolver (인바운드 엔드포인트만). 설정은 locals.tf 의 dns_resolver 참고
# AWS(Lambda · RDS)가 VPN 너머로 Azure 사설 이름(Key Vault · Blob · MySQL)을 풀 때 쓴다
#   AWS Route 53 Resolver 아웃바운드 엔드포인트 → 전달 규칙(대상 = output dns_resolver.inbound_ip, 53번 포트)
#   → 인바운드 엔드포인트 → VNet에 연결된 사설 DNS 영역(main-dns.tf)
# 사설 DNS 영역은 이미 이 VNet에 연결돼 있어 링크를 더 만들지 않는다

# DNS Private Resolver 전용 서브넷. /28 ~ /24, 다른 리소스를 둘 수 없다
# 기능을 끄면 서브넷도 없어지도록 local.subnet 에 넣지 않고 따로 만든다(GatewaySubnet 과 같은 방식)
resource "azurerm_subnet" "dns_resolver" {
  count = local.dns_resolver.enabled ? 1 : 0

  name                 = "${local.namespace}-subnet-${local.dns_resolver.subnet.name}"
  resource_group_name  = local.resource_group_name
  virtual_network_name = azurerm_virtual_network.this.name

  address_prefixes = local.dns_resolver.subnet.address_prefixes

  # 인바운드 엔드포인트는 질의를 받기만 하므로 기본 아웃바운드(암시적 공용 IP)를 끈다
  default_outbound_access_enabled = false

  delegation {
    name = local.dns_resolver.subnet.delegation.name

    service_delegation {
      name    = local.dns_resolver.subnet.delegation.service
      actions = local.join_action
    }
  }
}

resource "azurerm_private_dns_resolver" "this" {
  count = local.dns_resolver.enabled ? 1 : 0

  name                = "${local.namespace}-dnspr-${local.dns_resolver.name}"
  resource_group_name = local.resource_group_name
  location            = local.location

  virtual_network_id = azurerm_virtual_network.this.id

  tags = merge(local.tags, {
    Name = "${local.namespace}-dnspr-${local.dns_resolver.name}"
  })
}

# AWS가 질의를 보내는 사설 IP. Static 으로 고정해 AWS 쪽 전달 규칙을 다시 고칠 일이 없게 한다
resource "azurerm_private_dns_resolver_inbound_endpoint" "this" {
  count = local.dns_resolver.enabled ? 1 : 0

  name                    = "${local.namespace}-dnspr-in-${local.dns_resolver.name}"
  private_dns_resolver_id = azurerm_private_dns_resolver.this[0].id
  location                = local.location

  ip_configurations {
    private_ip_allocation_method = local.dns_resolver.private_ip_allocation_method
    private_ip_address           = local.dns_resolver.private_ip_address
    subnet_id                    = azurerm_subnet.dns_resolver[0].id
  }

  tags = merge(local.tags, {
    Name = "${local.namespace}-dnspr-in-${local.dns_resolver.name}"
  })
}
